local LrApplication = import 'LrApplication'
local LrDate = import 'LrDate'
local LrExportSession = import 'LrExportSession'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'

local JSON = require 'JSON'
local KeywordTree = require 'KeywordTree'
local PhotoLookup = require 'PhotoLookup'
local PhotoSources = require 'PhotoSources'
local Log = require 'Log'
local ExportPresets = require 'ExportPresets'
local ExportSettings = require 'ExportSettings'
local ExportManifest = require 'ExportManifest'

local ExportHandler = {}

-- Lightroom's default collision handling is "ask", which opens a modal
-- ("The following files already exist") and blocks the export task until a
-- human clicks. Over the bridge that hangs the request until the server
-- timeout and queues every later request behind it, so re-exporting the same
-- photo to the same folder wedged the plugin. Never prompt.
local COLLISION_HANDLING = {
    rename = 'rename',
    overwrite = 'overwrite',
    skip = 'skip',
}
local DEFAULT_COLLISION_HANDLING = 'rename'
local DEFAULT_JPEG_QUALITY = 90
-- Lightroom's largest exported edge; leaves an edge nobody limited unconstrained.
local MAX_EXPORT_EDGE = 65000
-- Upper bound for photos_per_session; a group must finish well inside the
-- server timeout because a running session cannot be cancelled.
local MAX_PHOTOS_PER_SESSION = 50

local EXPORT_FORMATS = {
    jpeg = 'JPEG',
    png = 'PNG',
    tiff = 'TIFF',
    original = 'ORIGINAL',
}

-- Expands a leading ~/ and refuses a relative path: one resolves against
-- Lightroom's working directory ("/" on macOS), which fails with an unhelpful
-- "Read-only file system".
local function absolutePath(destination)
    if destination:match("^~[/\\]") then
        destination = LrPathUtils.child(LrPathUtils.getStandardFilePath("home"), destination:sub(3))
    end
    local absolute
    if WIN_ENV then
        absolute = destination:match("^%a:[/\\]") or destination:match("^\\\\")
    else
        absolute = destination:match("^/")
    end
    if not absolute then
        error("destination must be an absolute path")
    end
    return destination
end

local function requireFormat(requestedFormat)
    if requestedFormat ~= nil and type(requestedFormat) ~= "string" then
        error("format must be one of: jpeg, png, tiff, original")
    end
    local resolvedFormat = EXPORT_FORMATS[requestedFormat and requestedFormat:lower() or 'jpeg']
    if not resolvedFormat then
        error("format must be one of: jpeg, png, tiff, original")
    end
    return resolvedFormat
end

-- Lightroom's jpeg_quality is 0-1; the tool's quality is 0-100.
local function jpegQuality(quality)
    if type(quality) ~= "number" or quality ~= quality or quality < 0 or quality > 100 then
        error("quality must be a number between 0 and 100")
    end
    return quality / 100
end

-- Export settings when no preset is given: the tool's own defaults.
local function defaultSettings(args)
    local settings = {
        LR_jpeg_quality = jpegQuality(args.quality or DEFAULT_JPEG_QUALITY),
    }
    local format = requireFormat(args.format)
    settings.LR_format = format
    if format == 'JPEG' then
        settings.LR_export_colorSpace = 'sRGB'
    elseif format == 'TIFF' then
        settings.LR_tiff_compressionMethod = 'compressionMethod_LZW'
    end
    return settings
end

-- Export settings from a saved preset, with only the arguments the caller
-- passed layered on top: the preset's sharpening, renaming, metadata and
-- watermark settings survive a quality or size override.
local function presetSettings(preset, args)
    local settings = preset.settings
    if args.format ~= nil then
        settings.LR_format = requireFormat(args.format)
    end
    if args.quality ~= nil then
        settings.LR_jpeg_quality = jpegQuality(args.quality)
        -- Lightroom ignores the quality while a file size limit is on.
        settings.LR_jpeg_useLimitSize = false
    end
    -- Opening another application would leave it waiting for a user.
    settings.LR_export_postProcessing = 'doNothing'
    return settings
end

-- width and height limit each edge in pixels. 'wh' is the only resize type that
-- reads them that way: 'longEdge' ignores width and treats height as the long
-- edge. A preset's other edge survives only if it already means the same thing.
local function applySizeLimit(settings, args)
    if not args.width and not args.height then return end
    local keepsOtherEdge = settings.LR_size_doConstrain
        and settings.LR_size_resizeType == 'wh'
        and (settings.LR_size_units == nil or settings.LR_size_units == 'pixels')
    settings.LR_size_maxWidth = args.width or (keepsOtherEdge and settings.LR_size_maxWidth) or MAX_EXPORT_EDGE
    settings.LR_size_maxHeight = args.height or (keepsOtherEdge and settings.LR_size_maxHeight) or MAX_EXPORT_EDGE
    settings.LR_size_doConstrain = true
    settings.LR_size_resizeType = 'wh'
    settings.LR_size_units = 'pixels'
    settings.LR_size_doNotEnlarge = true
end

-- Lightroom's export session ignores size_percentage and truncates
-- size_megapixels to a whole number (0.5 writes no file), so these sizes are
-- turned into a long edge for each photo.
local function scaleForPhoto(settings, dimensions)
    if settings.LR_size_resizeType == 'percentage' then
        return settings.LR_size_percentage / 100
    end
    return math.sqrt(settings.LR_size_megapixels * 1000000 / (dimensions.width * dimensions.height))
end

local function needsProportionalSize(settings)
    if not settings.LR_size_doConstrain then return false end
    local megapixels = settings.LR_size_megapixels
    return settings.LR_size_resizeType == 'percentage'
        or (settings.LR_size_resizeType == 'megapixels' and megapixels ~= math.floor(megapixels))
end

-- Each photo gets its own session so a batch can be cancelled between photos,
-- so what Lightroom would count across one session is set for each photo here.
-- Returns nil and a reason when the photo's size cannot be worked out.
local function settingsForPhoto(baseSettings, photo, index, total)
    local settings = {}
    for key, value in pairs(baseSettings) do settings[key] = value end
    settings.LR_initialSequenceNumber = (settings.LR_initialSequenceNumber or 1) + index - 1
    if type(settings.LR_tokens) == "string" then
        settings.LR_tokens = settings.LR_tokens:gsub("{{naming_sequenceTotal_(%d)Digits?}}", function(digits)
            return string.format("%0" .. digits .. "d", total)
        end)
    end
    if needsProportionalSize(settings) then
        local dimensions = photo:getRawMetadata('croppedDimensions')
        if type(dimensions) ~= "table" or not dimensions.width or not dimensions.height then
            return nil, "Lightroom reported no dimensions for this photo"
        end
        local edge = math.max(dimensions.width, dimensions.height) * scaleForPhoto(settings, dimensions)
        edge = math.max(1, math.floor(edge + 0.5))
        settings.LR_size_resizeType = 'longEdge'
        settings.LR_size_units = 'pixels'
        settings.LR_size_maxWidth = edge
        settings.LR_size_maxHeight = edge
    end
    return settings
end

-- Parallel export sessions wrote no file at all (6 calls, empty folder, LrC 15.6).
local currentRun = nil
-- An export session can hang without an error and never return. Without a limit
-- that one call would refuse every later export until the plug-in reloads.
local STALE_PHOTO_SECONDS = 300
-- A group renders in one session that returns only when all of it is done, so
-- the lock waits longer for it: about 1 s a photo was measured for 2560 px
-- JPEGs from raw files, and this allows 30 s for each photo past the first.
local STALE_GROUP_PHOTO_SECONDS = 30

local function staleAfter(groupSize)
    return STALE_PHOTO_SECONDS + STALE_GROUP_PHOTO_SECONDS * (groupSize - 1)
end

local function exportRunning(now)
    return currentRun ~= nil
        and now - currentRun.lastPhotoAt < (currentRun.staleAfter or STALE_PHOTO_SECONDS)
end

-- Legacy aggregate reporting assigns unidentifiable renditions to an unused
-- slot. Never use that fallback to identify a proof.
local function countGroup(group, outcomes, skip, failed)
    local inGroup, rendered = {}, {}
    for _, photo in ipairs(group) do inGroup[tostring(photo.localIdentifier)] = true end
    for _, outcome in ipairs(outcomes) do
        local key = outcome.id
        if not inGroup[key] or rendered[key] then
            key = tostring(group[1].localIdentifier)
            for _, photo in ipairs(group) do
                local id = tostring(photo.localIdentifier)
                if not rendered[id] then key = id break end
            end
        end
        rendered[key] = true
        if outcome.reason then failed[#failed + 1] = { id = key, reason = outcome.reason } end
    end
    local skipped = 0
    for _, photo in ipairs(group) do
        local key = tostring(photo.localIdentifier)
        if not rendered[key] then
            if skip then
                skipped = skipped + 1
            else
                failed[#failed + 1] = { id = key, reason = "Lightroom rendered no file" }
            end
        end
    end
    return skipped
end

local function runExport(args, context, run)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end
    if args.include_manifest ~= nil and type(args.include_manifest) ~= "boolean" then
        error("include_manifest must be a boolean")
    end
    if args.include_manifest and #args.photo_ids > 100 then
        error("include_manifest accepts at most 100 photo_ids")
    end

    local preset
    if args.export_preset ~= nil then
        preset = ExportPresets.resolve(args.export_preset, args.export_preset_folder)
    elseif args.export_preset_folder ~= nil then
        error("export_preset_folder requires export_preset")
    end

    local destination
    if args.destination ~= nil then
        if type(args.destination) ~= "string" or args.destination:match("^%s*$") then
            error("destination is required")
        end
        if args.destination:find("[%z\1-\31]") then
            error("destination must not contain control characters")
        end
        destination = absolutePath(args.destination)
    elseif not preset then
        error("destination is required")
    else
        local destinationType = preset.settings.LR_export_destinationType
        if not ExportPresets.FIXED_DESTINATION_TYPES[destinationType]
            or (destinationType == 'specificFolder' and not preset.settings.LR_export_destinationPathPrefix) then
            error("Export preset '" .. preset.name .. "' has no fixed destination ("
                .. tostring(destinationType) .. "); pass destination")
        end
    end

    -- Every argument is checked before the folder is created, so a rejected
    -- call leaves nothing behind.
    local collisionHandling = args.on_existing or DEFAULT_COLLISION_HANDLING
    if not COLLISION_HANDLING[collisionHandling] then
        error("on_existing must be one of: rename, overwrite, skip")
    end

    local perSession = 1
    if args.photos_per_session ~= nil then
        local n = args.photos_per_session
        if type(n) ~= "number" or n ~= math.floor(n) or n < 1 or n > MAX_PHOTOS_PER_SESSION then
            error("photos_per_session must be a whole number from 1 to " .. MAX_PHOTOS_PER_SESSION)
        end
        perSession = n
    end

    ExportSettings.requireNoConflict(args)
    local extraSettings = ExportSettings.validate(args.settings)

    local exportSettings = preset and presetSettings(preset, args) or defaultSettings(args)
    if extraSettings then
        for key, value in pairs(extraSettings) do exportSettings[key] = value end
        -- Lightroom ignores the quality while a file size limit is on.
        if extraSettings.LR_jpeg_quality ~= nil and extraSettings.LR_jpeg_useLimitSize == nil then
            exportSettings.LR_jpeg_useLimitSize = false
        end
    end
    exportSettings.LR_collisionHandling = COLLISION_HANDLING[collisionHandling]

    applySizeLimit(exportSettings, args)
    -- settings can complete a preset's size or leave it incomplete (a
    -- percentage resize with no percentage), so the merged values get the
    -- preset check too.
    if extraSettings then
        local invalid = ExportPresets.invalidSetting(ExportSettings.unprefixed(exportSettings))
        if invalid then error("settings: " .. invalid, 0) end
    end

    local catalog = LrApplication.activeCatalog()

    -- Resolved without read access: the lookup runs catalog queries, which
    -- must not nest inside withReadAccessDo. Never hold read access across
    -- the export either: doExportOnCurrentTask() can run for minutes on a
    -- large batch, and holding it for that span blocks every other handler
    -- (list_collections, get_selected_photos, ...) and on macOS wedged the
    -- bridge until a manual restart (issue #128). LrExportSession acquires
    -- its own catalog access during rendering.
    local photosToExport = {}
    local missingIds = {}
    local entries = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)
    for _, entry in ipairs(entries) do
        if entry.photo then
            table.insert(photosToExport, entry.photo)
        else
            missingIds[#missingIds + 1] = tostring(entry.id)
        end
    end

    if #photosToExport == 0 then
        error("No photos found to export")
    end
    local manifest = args.include_manifest and ExportManifest.new(catalog, entries, photosToExport) or nil

    local presetFolder
    if not destination and exportSettings.LR_export_destinationType == 'specificFolder' then
        presetFolder = ExportPresets.specificFolderPath(exportSettings.LR_export_destinationPathPrefix,
            exportSettings.LR_export_useSubfolder, exportSettings.LR_export_destinationPathSuffix)
    end

    local exportFolder = destination or presetFolder
    if exportFolder then
        -- Lightroom refuses a missing folder with its own error, in the UI
        -- language; create it as export_photo_metadata and export_develop_preset do.
        local existing = LrFileUtils.exists(exportFolder)
        if existing == false then
            LrFileUtils.createAllDirectories(exportFolder)
            if LrFileUtils.exists(exportFolder) ~= "directory" then
                error("could not create destination folder: " .. exportFolder)
            end
        elseif existing ~= "directory" then
            error("destination is not a directory: " .. exportFolder)
        end
    end

    -- destinationType=specificFolder makes LR honour
    -- LR_export_destinationPathPrefix; sourceFolder ignores it and
    -- writes next to the original. Without a destination argument the
    -- preset's own destination (type, folder, subfolder) is kept.
    if destination then
        exportSettings.LR_export_destinationType = 'specificFolder'
        exportSettings.LR_export_destinationPathPrefix = destination
        exportSettings.LR_export_useSubfolder = false
    else
        destination = presetFolder or exportSettings.LR_export_destinationType
    end

    -- One session per photo by default, so a batch can be cancelled between
    -- photos. photos_per_session > 1 hands Lightroom several photos at once,
    -- which it renders in parallel; cancelling then waits for the running
    -- group. A size Lightroom cannot apply to a whole session (percentage,
    -- fractional megapixels) keeps one photo per session.
    if needsProportionalSize(exportSettings) then perSession = 1 end
    local renumber = preset ~= nil or extraSettings ~= nil

    local exportedCount = 0
    local skippedCount = 0
    local failed = {}
    local remainingIds = {}
    local lastName
    local index = 1
    while index <= #photosToExport do
        if context and context:isCanceled() then
            for nextIndex = index, #photosToExport do
                remainingIds[#remainingIds + 1] = tostring(photosToExport[nextIndex].localIdentifier)
            end
            break
        end
        local photo = photosToExport[index]
        local group = {}
        for i = index, math.min(index + perSession - 1, #photosToExport) do
            group[#group + 1] = photosToExport[i]
        end
        run.lastPhotoAt = LrDate.currentTime()
        run.staleAfter = staleAfter(#group)
        local name = photo:getFormattedMetadata("fileName") or tostring(photo.localIdentifier)
        if context then context:report(exportedCount, #photosToExport, name) end
        local groupSettings, settingsError = exportSettings, nil
        if renumber then
            groupSettings, settingsError = settingsForPhoto(exportSettings, photo, index, #photosToExport)
        end
        if groupSettings then
            local exportSession = LrExportSession {
                photosToExport = group,
                exportSettings = groupSettings,
            }
            exportSession:doExportOnCurrentTask()
            local outcomes = {}
            for _, rendition in exportSession:renditions() do
                -- Matched by id, not object identity: a skipped photo has no
                -- rendition, so the session's order does not name the photo.
                local key = rendition.photo and tostring(rendition.photo.localIdentifier)
                local ok, pathOrMessage = rendition:waitForRender()
                local exists = ok and type(pathOrMessage) == "string" and LrFileUtils.exists(pathOrMessage)
                local reason
                if exists and (not manifest or exists == "file") then
                    exportedCount = exportedCount + 1
                    if context and #group > 1 then context:report(exportedCount, #photosToExport, name) end
                else
                    reason = ok and "Lightroom wrote no file" or tostring(pathOrMessage)
                end
                outcomes[#outcomes + 1] = { id = key, path = pathOrMessage, reason = reason }
            end
            if manifest then
                skippedCount = skippedCount + ExportManifest.finishGroup(manifest, index, #group,
                    outcomes, collisionHandling == 'skip', failed, LrFileUtils)
            else
                skippedCount = skippedCount + countGroup(group, outcomes, collisionHandling == 'skip', failed)
            end
        else
            for i, groupPhoto in ipairs(group) do
                if manifest then manifest.targets[index + i - 1].status = "failed" end
                failed[#failed + 1] = { id = tostring(groupPhoto.localIdentifier), reason = settingsError }
            end
        end
        lastName = name
        index = index + #group
    end
    if context and lastName then context:report(exportedCount, #photosToExport, lastName) end

    Log.info(string.format("Exported %d photos to: %s (skipped %d, failed %d)",
        exportedCount, destination, skippedCount, #failed))

    return {
        success = #failed == 0,
        exported = exportedCount,
        catalog_id = manifest and manifest.catalogId,
        manifest = manifest and manifest.rows,
        unmatched_renditions = manifest and manifest.unmatched,
        skipped = skippedCount,
        failed = #failed > 0 and failed or nil,
        missing = missingIds,
        complete = #remainingIds == 0,
        remaining_ids = #remainingIds > 0 and remainingIds or nil,
        destination = destination,
        preset = preset and {
            name = preset.name, folder = preset.folder, scope = preset.scope, file = preset.file,
        } or nil,
    }
end

function ExportHandler.exportPhotos(args, context)
    local now = LrDate.currentTime()
    if exportRunning(now) then
        error("export_photos is already running; wait for it to finish, then call again")
    end
    local run = { lastPhotoAt = now }
    currentRun = run
    local ok, result = LrTasks.pcall(runExport, args, context, run)
    if currentRun == run then currentRun = nil end
    if not ok then error(result, 0) end
    return result
end

-- Renders one photo through an export session into a private temporary folder
-- and returns the JPEG bytes, longest edge `edge` pixels (never enlarged).
-- get_photo_preview falls back to it when Lightroom has no usable cached
-- preview: right after a Develop change requestJpegThumbnail can answer "error
-- loading thumb" for over 10 minutes or offer only a full-size preview, while
-- an export renders the current settings at once (live on LrC 16.0.1). Shares
-- export_photos' lock, since parallel export sessions write nothing.
function ExportHandler.renderJpeg(photo, edge, cleanup)
    local now = LrDate.currentTime()
    if exportRunning(now) then
        error("export_photos is running, so the photo cannot be rendered now", 0)
    end
    local run = { lastPhotoAt = now }
    currentRun = run
    local folder = LrPathUtils.child(LrPathUtils.getStandardFilePath("temp"),
        string.format("LightroomMCP-render-%d-%d", math.floor(now * 1000), math.random(1000000)))
    local written
    local ok, result = LrTasks.pcall(function()
        LrFileUtils.createAllDirectories(folder)
        local session = LrExportSession {
            photosToExport = { photo },
            exportSettings = {
                LR_format = 'JPEG',
                LR_jpeg_quality = 0.85,
                LR_export_colorSpace = 'sRGB',
                LR_size_doConstrain = true,
                LR_size_resizeType = 'wh',
                LR_size_units = 'pixels',
                LR_size_maxWidth = edge,
                LR_size_maxHeight = edge,
                LR_size_doNotEnlarge = true,
                LR_export_destinationType = 'specificFolder',
                LR_export_destinationPathPrefix = folder,
                LR_export_useSubfolder = false,
                LR_collisionHandling = 'overwrite',
                LR_export_postProcessing = 'doNothing',
            },
        }
        session:doExportOnCurrentTask()
        for _, rendition in session:renditions() do
            local rendered, pathOrMessage = rendition:waitForRender()
            if not rendered then error("Lightroom could not render the photo: " .. tostring(pathOrMessage), 0) end
            written = pathOrMessage
            local data = LrFileUtils.readFile(pathOrMessage)
            if type(data) ~= "string" or #data == 0 then error("Lightroom rendered an empty file", 0) end
            return data
        end
        error("Lightroom rendered no file", 0)
    end)
    if currentRun == run then currentRun = nil end
    if written then LrTasks.pcall(LrFileUtils.delete, written) end
    LrTasks.pcall(LrFileUtils.delete, folder)
    if cleanup then
        local checked, exists = LrTasks.pcall(LrFileUtils.exists, folder)
        if not checked or exists then cleanup.render_folder = folder end
    end
    if not ok then error(result, 0) end
    return result
end

-- Lists the export presets saved on disk, including ones that cannot run over
-- the bridge (other export services) with the reason, so a failed lookup in
-- export_photos can be explained.
function ExportHandler.listExportPresets(args)
    args = args or {}
    if args.folder ~= nil and (type(args.folder) ~= "string" or args.folder:match("^%s*$")) then
        error("folder must be a non-empty string")
    end
    if args.include_settings ~= nil and type(args.include_settings) ~= "boolean" then
        error("include_settings must be true or false")
    end
    local presets = ExportPresets.list(args.folder, args.include_settings == true)
    return {
        presets = presets,
        count = #presets,
    }
end

-- Same cap as an explicit photo_ids list. The selection has none of its own:
-- with nothing selected getTargetPhotos() is the whole filmstrip, which can
-- outlast the server timeout and hold the read gate throughout.
local MAX_METADATA_PHOTOS = 1000
local RECORD_RAW_KEYS = {
    'keywords', 'gps', 'gpsAltitude', 'uuid', 'path', 'fileFormat', 'isVirtualCopy',
    'dateTimeOriginalISO8601', 'dimensions', 'croppedDimensions', 'rating',
    'colorNameForLabel', 'pickStatus',
}
local RECORD_FORMATTED_KEYS = {
    'fileName', 'title', 'caption', 'location', 'city', 'stateProvince', 'country', 'isoCountryCode',
}

-- Only groups that carry a value are written, as get_photo_metadata does.
local function nonEmptyGroup(fields)
    for _, v in pairs(fields) do
        if v ~= nil and v ~= "" then return fields end
    end
    return nil
end

local function sizeOf(dimensions)
    if type(dimensions) ~= "table" then return nil end
    return { width = dimensions.width, height = dimensions.height }
end

-- Writes the catalog metadata of many photos to one JSON file.
--
-- get_photo_metadata answers for a single photo and carries its develop
-- settings, so reading a few hundred photos means a few hundred large replies.
-- This writes the organisational metadata (file, capture time, dimensions,
-- rating, title/caption, GPS, location, keywords and keyword paths) for the
-- given photos -- or the current selection / filmstrip when photo_ids is
-- omitted -- to disk, where a script can read it without it passing through
-- the client.
-- The absolute .json path of args.destination.
local function jsonDestination(args)
    local destination = args.destination
    if type(destination) ~= "string" or destination:match("^%s*$") then
        error("destination is required")
    end
    -- io.open stops at a NUL byte, so "/x/.zshrc\0.json" would pass the .json
    -- check and write to ".zshrc".
    if destination:find("[%z\1-\31]") then
        error("destination must not contain control characters")
    end
    if not destination:lower():match("%.json$") then
        error("destination must be a .json file path")
    end
    return absolutePath(destination)
end

-- Refuse to replace a file unless asked, like export_photos: the path can
-- come from text an attacker controls (a caption), and any .json the
-- Lightroom process can write would otherwise be clobbered.
local function destinationCheck(destination, overwrite)
    return function()
        local existing = LrFileUtils.exists(destination)
        if existing == "directory" then
            error("destination is a directory: " .. destination)
        end
        if existing and overwrite ~= true then
            error("destination already exists: " .. destination .. " (pass overwrite: true to replace it)")
        end
        return existing
    end
end

local function requireOverwrite(overwrite)
    if overwrite ~= nil and type(overwrite) ~= "boolean" then
        error("overwrite must be a boolean")
    end
end

-- Writes text, encoded before the file is opened so an encoding error leaves
-- nothing behind. The destination is checked again: a file may have appeared
-- while photos were read.
local function writeJsonFile(destination, text, checkDestination)
    local parent = LrPathUtils.parent(destination)
    if parent and not LrFileUtils.exists(parent) then
        LrFileUtils.createAllDirectories(parent)
    end
    local existedBefore = checkDestination()

    local file, openError = io.open(destination, "w")
    if not file then
        error("Could not write " .. destination .. ": " .. tostring(openError))
    end
    local written, writeError = file:write(text)
    local closed, closeError = file:close()
    if not written or not closed then
        -- A partial file this call created would make every retry fail with
        -- "already exists"; one it replaced was given up by overwrite: true.
        if not existedBefore then
            LrFileUtils.delete(destination)
        end
        error("Could not write " .. destination .. " (the file may be incomplete): "
            .. tostring(writeError or closeError))
    end
end

-- Resolves photo_ids outside any read gate (findPhotoByPath is a catalog
-- query), once each: the same photo can be named twice, by id and by path.
local function uniquePhotos(catalog, photoIds)
    local photos, missingIds, seen = {}, {}, {}
    for _, entry in ipairs(PhotoLookup.resolveMany(catalog, photoIds)) do
        if entry.photo then
            if not seen[entry.photo] then
                seen[entry.photo] = true
                table.insert(photos, entry.photo)
            end
        else
            table.insert(missingIds, tostring(entry.id))
        end
    end
    return photos, missingIds
end

function ExportHandler.exportPhotoMetadata(args)
    args = args or {}

    local destination = jsonDestination(args)
    if args.photo_ids ~= nil and (type(args.photo_ids) ~= "table" or #args.photo_ids == 0) then
        error("photo_ids must be a non-empty array when given")
    end
    requireOverwrite(args.overwrite)
    local checkDestination = destinationCheck(destination, args.overwrite)
    checkDestination()

    local catalog = LrApplication.activeCatalog()

    -- Both lookups run OUTSIDE the read gate: getTargetPhotos() yields to the
    -- UI thread and deadlocks inside it on Windows (#124/#134).
    local photos = {}
    local missingIds = {}
    local scope = "photo_ids"
    if args.photo_ids then
        photos, missingIds = uniquePhotos(catalog, args.photo_ids)
    else
        photos, scope = PhotoSources.targets(catalog)
        if #photos > MAX_METADATA_PHOTOS then
            error(string.format("%d photos are selected (or in the filmstrip); export at most %d "
                .. "at a time by selecting fewer or passing photo_ids", #photos, MAX_METADATA_PHOTOS))
        end
    end

    if #photos == 0 then
        if #missingIds > 0 then
            error("No photos found to export metadata for (not found: "
                .. table.concat(missingIds, ", ") .. ")")
        end
        error("No photos found to export metadata for")
    end

    local raw = catalog:batchGetRawMetadata(photos, RECORD_RAW_KEYS) or {}
    local formatted = catalog:batchGetFormattedMetadata(photos, RECORD_FORMATTED_KEYS) or {}
    local records = {}
    catalog:withReadAccessDo(function()
        local pathOfKeyword = {}
        for _, photo in ipairs(photos) do
            local r = raw[photo] or {}
            local f = formatted[photo] or {}
            local keywords = {}
            local keywordPaths = {}
            for _, kw in ipairs(r.keywords or {}) do
                local path = pathOfKeyword[kw]
                if not path then
                    path = KeywordTree.pathOf(kw)
                    pathOfKeyword[kw] = path
                end
                table.insert(keywords, kw:getName())
                table.insert(keywordPaths, path)
            end

            local gpsData = nil
            if r.gps then
                gpsData = nonEmptyGroup({
                    latitude = r.gps.latitude,
                    longitude = r.gps.longitude,
                    altitude = r.gpsAltitude,
                })
            end

            table.insert(records, {
                id = photo.localIdentifier,
                uuid = r.uuid,
                path = r.path,
                filename = f.fileName,
                fileFormat = r.fileFormat,
                isVirtualCopy = r.isVirtualCopy,
                captureTime = r.dateTimeOriginalISO8601,
                dimensions = sizeOf(r.dimensions),
                croppedDimensions = sizeOf(r.croppedDimensions),
                rating = r.rating,
                colorLabel = r.colorNameForLabel,
                pickStatus = r.pickStatus,
                title = f.title,
                caption = f.caption,
                gps = gpsData,
                location = nonEmptyGroup({
                    sublocation = f.location,
                    city = f.city,
                    stateProvince = f.stateProvince,
                    country = f.country,
                    isoCountryCode = f.isoCountryCode,
                }),
                keywords = keywords,
                keywordPaths = keywordPaths,
            })
        end
    end)

    writeJsonFile(destination, JSON:encode({ version = 1, count = #records, photos = records }),
        checkDestination)

    Log.info(string.format("Exported metadata for %d photos to: %s", #records, destination))

    return {
        success = true,
        exported = #records,
        scope = scope,
        destination = destination,
        missing = missingIds,
    }
end


local MAX_DEVELOP_EXPORT_PHOTOS = 3000
local MAX_DEVELOP_EXPORT_KEYS = 500

-- tostring gives nan/inf, which no JSON reader accepts.
local function jsonSafe(value)
    if type(value) == "number" then
        if value ~= value then return "NaN" end
        if value == math.huge then return "Infinity" end
        if value == -math.huge then return "-Infinity" end
        return value
    end
    if type(value) ~= "table" then return value end
    local copy = {}
    for k, v in pairs(value) do copy[k] = jsonSafe(v) end
    return copy
end

local function requireKeys(keys)
    if keys == nil then return nil end
    if type(keys) ~= "table" or #keys == 0 or #keys > MAX_DEVELOP_EXPORT_KEYS then
        error(string.format("keys must be an array of 1 to %d setting names", MAX_DEVELOP_EXPORT_KEYS))
    end
    for _, key in ipairs(keys) do
        if type(key) ~= "string" or key == "" then
            error("keys must hold non-empty setting names")
        end
    end
    return keys
end

-- Writes the develop settings of many photos to one JSON file, keyed as
-- photo:getDevelopSettings() returns them (the names set_develop_settings
-- takes), so a script reads hundreds of photos without them passing through
-- the client. keys keeps only the named settings; a key a photo lacks is left
-- out of that photo's settings.
function ExportHandler.exportDevelopSettings(args)
    args = args or {}

    local destination = jsonDestination(args)
    if type(args.photo_ids) ~= "table" or #args.photo_ids == 0
        or #args.photo_ids > MAX_DEVELOP_EXPORT_PHOTOS then
        error(string.format("photo_ids must be an array of 1 to %d photo IDs or paths", MAX_DEVELOP_EXPORT_PHOTOS))
    end
    local keys = requireKeys(args.keys)
    requireOverwrite(args.overwrite)
    local checkDestination = destinationCheck(destination, args.overwrite)
    checkDestination()

    local catalog = LrApplication.activeCatalog()
    local photos, missingIds = uniquePhotos(catalog, args.photo_ids)
    if #photos == 0 then
        error("No photos found to export develop settings for (not found: "
            .. table.concat(missingIds, ", ") .. ")")
    end

    local formatted = catalog:batchGetFormattedMetadata(photos, { 'fileName' }) or {}
    -- Each record is encoded on its own so empty settings still read as an
    -- object: JSON:encode writes an empty table as [].
    local records = {}
    catalog:withReadAccessDo(function()
        for _, photo in ipairs(photos) do
            local all = photo:getDevelopSettings() or {}
            local settings = all
            if keys then
                settings = {}
                for _, key in ipairs(keys) do settings[key] = all[key] end
            end
            local encoded = next(settings) == nil and "{}" or JSON:encode(jsonSafe(settings))
            table.insert(records, string.format('{"id":%s,"filename":%s,"settings":%s}',
                JSON:encode(photo.localIdentifier), JSON:encode((formatted[photo] or {}).fileName), encoded))
        end
    end)

    writeJsonFile(destination, string.format('{"version":1,"count":%d,"photos":[%s]}',
        #records, table.concat(records, ",")), checkDestination)

    Log.info(string.format("Exported develop settings for %d photos to: %s", #records, destination))

    return {
        success = true,
        exported = #records,
        destination = destination,
        missing = missingIds,
    }
end

return ExportHandler
