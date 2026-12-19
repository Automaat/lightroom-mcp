local LrApplication = import 'LrApplication'
local LrDate = import 'LrDate'
local LrStringUtils = import 'LrStringUtils'
local LrTasks = import 'LrTasks'

local MaskState = require 'MaskState'
local PhotoLookup = require 'PhotoLookup'
local PhotoSummary = require 'PhotoSummary'
local ImageFrame = require 'ImageFrame'
local Log = require 'Log'

local PreviewHandler = {}

-- Lightroom answers with the smallest preview it has cached that is at least
-- this big, so the image is usually larger than asked: 512 gave 855px and 1024
-- gave 1710px on a 6048px raw. 512 is enough to see what a photo shows.
local DEFAULT_SIZE = 512
local MIN_SIZE = 64
local MAX_SIZE = 2048
-- Under the server's 30s default, so a stuck render is reported as an error
-- here rather than as a bare server-side timeout.
local TIMEOUT_SECONDS = 20
local POLL_SECONDS = 0.05
-- Claude rejects images over 5 MB of base64 (3.75 MB raw). size is only a
-- minimum, so a high-resolution raw can come back bigger than that.
local MAX_BYTES = 3.5 * 1024 * 1024
-- Claude rejects images over 2000px once a request holds more than 20 images.
local MAX_EDGE = 2000
-- and any image over 8000px.
local MAX_RETURNED_EDGE = 8000
-- requestJpegThumbnail answers with a cached preview. Right after a Develop
-- change it can fail with "error loading thumb" for over 10 minutes, offer
-- only a full-size preview or a smaller interim one (live on LrC 16.0.1).
-- render = "export" renders the current settings through an export session
-- instead (about 2 s on a 61 MP raw). Lightroom records every export in the
-- photo's History, so this runs only when asked, never as a silent fallback.
local EXPORT_RENDER_HINT = '; call again with render "export" for a fresh render through an export'
    .. " (about 2 s; Lightroom lists it in the photo's History)"

-- Exporting a photo with outdated AI masks opens Lightroom's "AI Updates
-- Recommended" dialog, which blocks until dismissed.
local function hasAiMasks(catalog, photo)
    local settings
    catalog:withReadAccessDo(function() settings = photo:getDevelopSettings() end)
    return MaskState.summarize(settings).state ~= "none"
end

-- What to try when the cached preview cannot be used: an export render, unless
-- the photo has AI masks, which refuse one.
local function cachedPreviewHint(catalog, photo)
    local checked, aiMasks = LrTasks.pcall(hasAiMasks, catalog, photo)
    if checked and aiMasks then
        return '; render "export" is refused for photos with AI masks, so call again once Lightroom has'
            .. " rebuilt its standard preview"
    end
    return EXPORT_RENDER_HINT
end

-- Width and height from the first start-of-frame marker, or nil if the data
-- is not a JPEG this can read. Lightroom does not report the size it chose.
local function jpegDimensions(data)
    if data:byte(1) ~= 0xFF or data:byte(2) ~= 0xD8 then return nil end
    local pos = 3
    while pos + 8 <= #data do
        if data:byte(pos) ~= 0xFF then return nil end
        local marker = data:byte(pos + 1)
        -- SOF0-SOF15, except DHT (C4), JPG (C8) and DAC (CC).
        if marker >= 0xC0 and marker <= 0xCF and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
            local height = data:byte(pos + 5) * 256 + data:byte(pos + 6)
            local width = data:byte(pos + 7) * 256 + data:byte(pos + 8)
            return width, height
        end
        local length = data:byte(pos + 2) * 256 + data:byte(pos + 3)
        pos = pos + 2 + length
    end
    return nil
end

-- Returns a JPEG of the photo as Lightroom renders it (develop settings
-- applied, so raw files work), base64-encoded for the JSON response. The
-- server turns `image` into an MCP image block.
-- offerExport: only get_photo_preview takes render, so only its errors name it.
local function renderPreview(args, batchDeadline, byteLimit, strictDimensions, offerExport, board, indexed)
    if not args.photo_id then
        error("photo_id is required")
    end

    local size = args.size
    if size == nil then
        size = DEFAULT_SIZE
    elseif type(size) ~= "number" or size < MIN_SIZE or size > MAX_SIZE then
        error(string.format("size must be a number between %d and %d", MIN_SIZE, MAX_SIZE))
    end
    size = math.floor(size)
    if args.render ~= nil and args.render ~= "export" then
        error('render must be "export"')
    end

    local catalog = indexed and indexed.catalog or board and board.catalog or LrApplication.activeCatalog()
    local lookup = args.render == "export" and PhotoLookup.resolveOneForWrite or PhotoLookup.resolveOne
    local photo = indexed and indexed.photo or lookup(catalog, args.photo_id)
    if not photo then
        error("Photo not found: " .. tostring(args.photo_id))
    end

    -- Wall-clock deadline across every attempt: sleeps can overshoot and the
    -- request call itself takes time, so counting sleeps undercounts.
    local deadline = batchDeadline or (LrDate.currentTime() + TIMEOUT_SECONDS)
    byteLimit = byteLimit or MAX_BYTES
    local function render(edge)
        -- requestJpegThumbnail is asynchronous and may call back before it
        -- returns. The request object must stay referenced until the callback
        -- fires, or Lightroom can cancel it.
        local done, data, failure = false, nil, nil
        local request = photo:requestJpegThumbnail(edge, edge, function(jpegData, errorMessage)
            if done then return end
            done, data, failure = true, jpegData, errorMessage
        end)

        -- Reading `request` each pass is what keeps it alive while we wait.
        while request and not done and LrDate.currentTime() < deadline do
            LrTasks.sleep(POLL_SECONDS)
        end

        if not done then
            error(string.format("Preview not ready after %ds", TIMEOUT_SECONDS))
        end
        if not data then
            error("Preview failed: " .. tostring(failure or "no image data"))
        end
        return data
    end

    local function hint()
        return offerExport and cachedPreviewHint(catalog, photo) or ""
    end
    local function tooBig(data)
        if #data > byteLimit then return true end
        local w, h = jpegDimensions(data)
        return w ~= nil and math.max(w, h) > MAX_EDGE
    end

    local edge = size
    local jpeg
    if args.render == "export" then
        local format
        catalog:withReadAccessDo(function() format = photo:getRawMetadata('fileFormat') end)
        -- An export of a video would read the whole file into memory.
        if format == 'VIDEO' then error('render "export" is refused for videos', 0) end
        local checked, aiMasks = LrTasks.pcall(hasAiMasks, catalog, photo)
        if not checked then error("Could not read the photo's masks: " .. tostring(aiMasks), 0) end
        if aiMasks then
            error('render "export" is refused for photos with AI masks: exporting one with outdated AI'
                .. " settings opens Lightroom's AI Updates dialog, which blocks until dismissed", 0)
        end
        jpeg = require('HandlerExport').renderJpeg(photo, math.min(size, MAX_EDGE))
    else
        local rendered, data = LrTasks.pcall(render, edge)
        if not rendered then
            -- Only where an export is known to help; an offline original cannot be exported.
            local message = tostring(data)
            if message:find("error loading thumb", 1, true) then
                message = message .. hint()
            end
            error(message, 0)
        end
        jpeg = data
        -- A smaller request makes Lightroom fall back to a smaller cached preview,
        -- though not at every step: one cached size can answer several requests.
        while tooBig(jpeg) and edge > MIN_SIZE do
            edge = math.max(MIN_SIZE, math.floor(edge / 2))
            jpeg = render(edge)
        end
        -- Right after a Develop change Lightroom can offer only the full-size
        -- preview, 9504x6336 at 3.1 MB on a 61 MP raw (live on LrC 16.0.1):
        -- under the byte limit, but over the 8000 px Claude accepts at all.
        local width, height = jpegDimensions(jpeg)
        if width ~= nil and math.max(width, height) > MAX_RETURNED_EDGE then
            error(string.format("Lightroom has only a %dx%d preview of this photo right now, over %d px even at size %d",
                width, height, MAX_RETURNED_EDGE, MIN_SIZE) .. hint(), 0)
        end
    end
    if #jpeg > byteLimit then
        error(string.format("Preview is %d bytes, over the %d byte limit even at size %d",
            #jpeg, byteLimit, MIN_SIZE) .. (args.render == "export" and "" or hint()), 0)
    end

    local width, height = jpegDimensions(jpeg)
    if strictDimensions and (not width or not height or math.max(width, height) > MAX_EDGE) then
        error("Preview must be a JPEG with a longest edge at most 2000 pixels")
    end
    Log.info(string.format("Rendered preview for photo %s (%sx%s, %d bytes)",
        tostring(args.photo_id), tostring(width), tostring(height), #jpeg))

    local revision, status
    if board then
        catalog:withReadAccessDo(function()
            revision, status = PhotoSummary.flagRevision(board.id, photo)
        end)
    end
    return {
        photo_id = photo.localIdentifier,
        flag_revision = revision,
        pickStatus = status,
        suggested_keeper = board and board.keepers[photo.localIdentifier],
        -- The cache exposes no edit revision, even for a full-sized JPEG.
        rendered_by = args.render or "cache",
        freshness = args.render == "export" and "at_render" or "unknown",
        requested_size = size,
        undersized = width and math.max(width, height) < size,
        width = width,
        height = height,
        bytes = #jpeg,
        image = {
            mime_type = "image/jpeg",
            data = LrStringUtils.encodeBase64(jpeg),
        },
    }
end

function PreviewHandler.getPhotoPreview(args)
    return renderPreview(args, nil, nil, nil, true)
end

-- Resolve against the same catalog used to request the cached JPEG. A local
-- photo id from a previous call can already refer to a different catalog.
local function approvedPhoto(args, uuid)
    local catalog = LrApplication.activeCatalog()
    local id = PhotoSummary.catalogId(catalog)
    if id ~= args.catalog_id or args.allow_processing ~= true or type(uuid) ~= "string" or uuid == "" then
        error("Expected one approved UUID in the open catalog", 0)
    end
    local photo = catalog:findPhotoByUuid(uuid)
    if not photo or photo:getRawMetadata("uuid") ~= uuid then error("Missing photo", 0) end
    return catalog, photo
end

function PreviewHandler.indexPreview(args)
    if args.action ~= "refresh" or type(args.uuids) ~= "table" or #args.uuids ~= 1 then
        error("Expected one approved UUID in the open catalog", 0)
    end
    local catalog, photo = approvedPhoto(args, args.uuids[1])
    local result = renderPreview({ photo_id = photo.localIdentifier, size = 256 },
        nil, nil, nil, false, nil, { catalog = catalog, photo = photo })
    result.catalog_id, result.uuid = args.catalog_id, args.uuids[1]
    return result
end

-- Only an axis-aligned crop has a known inverse from preview to guide space.
local function guideFrame(photo, orientation)
    local settings = photo:getDevelopSettings()
    if not settings then return nil, "Develop settings unavailable" end
    if (settings.LensProfileEnable or 0) ~= 0 or (settings.LensManualDistortionAmount or 0) ~= 0
        or settings.LensProfileIsEmbedded == true or settings.LensProfileIsEmbedded == 1 then
        return nil, "Lens distortion cannot be inverted"
    end
    if (settings.CropAngle or 0) ~= 0 then return nil, "Rotated crop" end
    for _, key in ipairs({ "PerspectiveUpright", "PerspectiveVertical", "PerspectiveHorizontal",
        "PerspectiveRotate", "PerspectiveAspect", "PerspectiveScale", "PerspectiveX", "PerspectiveY" }) do
        if settings[key] ~= nil and settings[key] ~= (key == "PerspectiveScale" and 100 or 0) then
            return nil, "Transform is active"
        end
    end
    local ok, frame = pcall(ImageFrame.fromOrientation, orientation)
    if not ok then return nil, "Unknown orientation" end
    local l, t, r, b = frame.rectToDisplayed(settings.CropLeft or 0, settings.CropTop or 0,
        settings.CropRight or 1, settings.CropBottom or 1)
    if l < 0 or t < 0 or r > 1 or b > 1 or l >= r or t >= b then return nil, "Invalid crop" end
    return { left = l, top = t, right = r, bottom = b }
end

function PreviewHandler.correctionPreview(args)
    local catalog, photo = approvedPhoto(args, args.uuid)
    local before = photo:getRawMetadata("lastEditTime")
    local orientation = photo:getRawMetadata("orientation")
    local result = renderPreview({ photo_id = photo.localIdentifier, size = 1024 },
        nil, nil, true, false, nil, { catalog = catalog, photo = photo })
    catalog:withReadAccessDo(function()
        if before ~= photo:getRawMetadata("lastEditTime") or orientation ~= photo:getRawMetadata("orientation")
            or args.uuid ~= photo:getRawMetadata("uuid") then
            error("Photo changed during preview. Inspect again.", 0)
        end
        result.displayed_crop, result.mapping_error = guideFrame(photo, orientation)
        local dimensions = photo:getRawMetadata("croppedDimensions")
        if type(dimensions) == "table" then
            result.cropped_width, result.cropped_height = dimensions.width, dimensions.height
        end
    end)
    result.catalog_id, result.uuid, result.orientation = args.catalog_id, args.uuid, orientation
    result.lastEditTime = before
    return result
end

local function batchPreviews(args, board)
    if type(args.photo_ids) ~= "table" or #args.photo_ids < 1 or #args.photo_ids > 20 then
        error("photo_ids must contain between 1 and 20 photo IDs")
    end
    local deadline = LrDate.currentTime() + TIMEOUT_SECONDS
    local previews, remaining = {}, {}
    local bytes, budget = 0, 8 * 1024 * 1024
    for index, id in ipairs(args.photo_ids) do
        if LrDate.currentTime() >= deadline or bytes >= budget then
            for rest = index, #args.photo_ids do remaining[#remaining + 1] = args.photo_ids[rest] end
            break
        end
        local ok, result = LrTasks.pcall(function()
            return renderPreview({ photo_id = id, size = args.size or 256 }, deadline,
                math.min(MAX_BYTES, budget - bytes), true, false, board)
        end)
        -- A timed-out in-flight request is retried along with the untouched tail.
        if not ok and LrDate.currentTime() >= deadline then
            for rest = index, #args.photo_ids do remaining[#remaining + 1] = args.photo_ids[rest] end
            break
        end
        if ok then
            bytes = bytes + result.bytes
            result.requested_id = id
            previews[#previews + 1] = result
        else
            previews[#previews + 1] = { requested_id = id, error = tostring(result) }
        end
    end
    return { previews = previews, complete = #remaining == 0, remaining_ids = remaining, bytes = bytes }
end

function PreviewHandler.getPhotoPreviews(args)
    return batchPreviews(args)
end

function PreviewHandler.getCullingBoard(args)
    local catalog = LrApplication.activeCatalog()
    local keepers = {}
    for _, id in ipairs(args.suggested_keeper_ids or {}) do keepers[id] = true end
    return batchPreviews(args, { catalog = catalog, id = PhotoSummary.catalogId(catalog), keepers = keepers })
end

function PreviewHandler.getPhotoStats(args)
    if type(args.photo_ids) ~= "table" or #args.photo_ids ~= 1 then
        error("The server requests one statistics preview at a time")
    end
    return renderPreview({ photo_id = args.photo_ids[1], size = DEFAULT_SIZE })
end

function PreviewHandler.findDuplicateGroups(args)
    if type(args.photo_ids) ~= "table" or #args.photo_ids ~= 1 then
        error("The server requests one duplicate-group preview at a time")
    end
    local catalog = LrApplication.activeCatalog()
    local focus = args.local_focus
    if focus and (focus.allow_processing ~= true or focus.catalog_id ~= PhotoSummary.catalogId(catalog)) then
        error("Local focus requires approval for the open catalog", 0)
    end
    local photo = PhotoLookup.resolveOne(catalog, args.photo_ids[1])
    if not photo then error("Photo not found: " .. tostring(args.photo_ids[1])) end
    local captureTime
    catalog:withReadAccessDo(function()
        captureTime = photo:getRawMetadata("dateTimeOriginal")
    end)
    if type(captureTime) ~= "number" then error("No raw capture time") end
    local result = renderPreview({ photo_id = photo.localIdentifier, size = focus and 1024 or MIN_SIZE },
        nil, nil, nil, false, nil, { catalog = catalog, photo = photo })
    if focus then result.catalog_id = focus.catalog_id end
    result.capture_time = captureTime
    return result
end

return PreviewHandler
