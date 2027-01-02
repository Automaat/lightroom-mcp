local LrApplication = import 'LrApplication'
local LrDate = import 'LrDate'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'

local DevelopSession = require 'DevelopSession'
local PhotoExtensions = require 'PhotoExtensions'
local PhotoLookup = require 'PhotoLookup'

local HandlerXmp = {}

local MAX_PHOTOS = 100
local SAVE_TIMEOUT_SECONDS = 15
local TIME_BUDGET_SECONDS = 220
local MAX_DIFFERENCES = 12

-- Sliders whose absence from the sidecar counts as a difference when the
-- catalog value is not 0. Lightroom leaves other unused keys out.
local EXPECTED_KEYS = {
    "Exposure2012", "Contrast2012", "Highlights2012", "Shadows2012", "Whites2012", "Blacks2012",
    "Texture", "Clarity2012", "Dehaze", "Vibrance", "Saturation", "Temperature", "Tint",
    "Sharpness", "SharpenEdgeMasking", "LuminanceSmoothing", "ColorNoiseReduction",
    "LensProfileEnable", "AutoLateralCA", "PostCropVignetteAmount", "CropAngle",
}

-- What Lightroom applies to a raw photo without edits. It writes no settings then.
local UNEDITED = { Sharpness = 40, ColorNoiseReduction = 25, LensProfileEnable = 0 }

local STATUS_LABELS = {
    uptodate = "up_to_date", hasbeenchanged = "catalog_changed",
    changedondisk = "disk_changed", conflict = "conflict",
}

-- Lightroom may not report a status. The last Develop edit and the sidecar's
-- own date then tell which one is newer.
local function metadataStatus(photo, sidecar)
    local ok, status = LrTasks.pcall(photo.getRawMetadata, photo, "metadataStatus")
    status = ok and type(status) == "string" and STATUS_LABELS[status:lower()]
    if status then return status end
    local read, edited = LrTasks.pcall(photo.getRawMetadata, photo, "lastEditTime")
    local written = LrFileUtils.exists(sidecar) == "file" and (LrFileUtils.fileAttributes(sidecar) or {}).fileModificationDate
    if read and type(edited) == "number" and edited > 0 and type(written) == "number" and edited > written then
        return "catalog_newer"
    end
    return "unknown"
end

-- Only the first rdf:Description start tag holds the photo's own settings.
-- Masks, looks and saved snapshots repeat the same names further down.
function HandlerXmp.parse(text)
    local values = {}
    local tag = type(text) == "string" and text:match("<rdf:Description.->")
    if not tag then return values, nil end
    for key, value in tag:gmatch('crs:([%w_]+)%s*=%s*"([^"]*)"') do values[key] = value end
    return values, tonumber(tag:match('xmp:Rating%s*=%s*"([^"]*)"'))
end

-- The sidecar rounds, so allow half a unit of its last printed digit.
local function sameValue(wanted, written)
    if type(wanted) == "boolean" then return tostring(wanted) == written:lower() end
    if type(wanted) == "string" then
        if wanted == written then return true end
        local a, b = tonumber(wanted), tonumber(written)
        return a ~= nil and a == b
    end
    local number = tonumber((written:gsub("^%+", "")))
    if not number then return false end
    local decimals = #(written:match("%.(%d+)$") or "")
    return math.abs(number - wanted) <= 0.5 * 10 ^ -decimals + 1e-6
end

local function comparable(value)
    return type(value) == "number" or type(value) == "boolean" or type(value) == "string"
end

function HandlerXmp.compare(settings, rating, text)
    local written, writtenRating = HandlerXmp.parse(text)
    local compared, differences = 0, {}
    local empty = written.ProcessVersion == nil
    for key, value in pairs(settings) do
        -- Entities such as &amp; make text values ambiguous.
        -- Version names the build that wrote the file, not an edit.
        if key ~= "Version" and comparable(value) and written[key] and not written[key]:find("&", 1, true) then
            compared = compared + 1
            if not sameValue(value, written[key]) then
                differences[#differences + 1] = { key = key, catalog = tostring(value), xmp = written[key] }
            end
        end
    end
    for _, key in ipairs(EXPECTED_KEYS) do
        local asShot = settings.WhiteBalance == "As Shot" and (key == "Temperature" or key == "Tint")
        if type(settings[key]) == "number" and settings[key] ~= 0 and not written[key] and not asShot
            and not (empty and settings[key] == UNEDITED[key]) then
            differences[#differences + 1] = { key = key, catalog = tostring(settings[key]) }
        end
    end
    if (rating or 0) ~= (writtenRating or 0) then
        differences[#differences + 1] = { key = "Rating", catalog = tostring(rating or 0), xmp = tostring(writtenRating or 0) }
    end
    table.sort(differences, function(a, b) return a.key < b.key end)
    return compared, differences
end

local function inspect(catalog, photo, sidecar)
    local settings, rating
    catalog:withReadAccessDo(function()
        settings = photo:getDevelopSettings() or {}
        rating = photo:getRawMetadata("rating")
    end)
    local text = LrFileUtils.exists(sidecar) == "file" and LrFileUtils.readFile(sidecar) or nil
    if not text then return { text = nil, compared = 0, differences = {}, matches = false } end
    local compared, differences = HandlerXmp.compare(settings, rating, text)
    return { text = text, compared = compared, differences = differences,
        matches = #differences == 0 and (compared > 0 or text:find("<rdf:Description", 1, true) ~= nil) }
end

local function target(photo)
    if photo:getRawMetadata("isVirtualCopy") then return nil, "virtual copies have no sidecar" end
    local source = photo:getRawMetadata("path")
    local extension = type(source) == "string" and LrPathUtils.extension(source)
    if photo:getRawMetadata("fileFormat") ~= "RAW" or not extension
        or not PhotoExtensions.sidecarRaw[extension:lower()] then
        return nil, "only proprietary raw files use an XMP sidecar"
    end
    if LrFileUtils.exists(source) ~= "file" then return nil, "raw file is missing or offline" end
    return LrPathUtils.replaceExtension(source, "xmp")
end

local function report(status, state, sidecar, metadata)
    local differences = {}
    for index = 1, math.min(#state.differences, MAX_DIFFERENCES) do differences[index] = state.differences[index] end
    return {
        status = status, sidecar = sidecar, metadata_status = metadata, compared = state.compared,
        difference_count = #state.differences > 0 and #state.differences or nil,
        differences = #differences > 0 and differences or nil,
    }
end

local function checkPhoto(catalog, photo, sidecar)
    local state = inspect(catalog, photo, sidecar)
    local status = not state.text and "no_sidecar" or state.matches and "matches"
        or state.compared == 0 and #state.differences == 0 and "unreadable" or "differs"
    return report(status, state, sidecar, metadataStatus(photo, sidecar))
end

local function savePhoto(catalog, photo, sidecar, confirm, view)
    local before, status = inspect(catalog, photo, sidecar), metadataStatus(photo, sidecar)
    -- Without a status, equal values mean there is nothing to save unless asked to.
    if before.matches and (status == "up_to_date" or status == "unknown" and confirm ~= true) then
        return report("unchanged", before, sidecar, status)
    end
    if before.text and confirm ~= true and status ~= "up_to_date" and status ~= "catalog_changed"
        and status ~= "catalog_newer" then
        local result = report("needs_confirm", before, sidecar, status)
        result.reason = "The sidecar may be newer than the catalog. Check differences, then pass confirm:true to overwrite it"
        return result
    end
    if type(photo.saveMetadata) ~= "function" then return { status = "failed", reason = "saveMetadata is unavailable" } end
    if not DevelopSession.activate(catalog, photo, view) then
        return { status = "failed", reason = "could not select the photo" }
    end
    catalog:setSelectedPhotos(photo, { photo })
    local function alone()
        local selected = catalog:getTargetPhotos() or {}
        return #selected == 1 and selected[1] == photo
    end
    if not DevelopSession.waitFor(alone, 3) then return { status = "failed", reason = "selection changed" } end

    local attributes = before.text and LrFileUtils.fileAttributes(sidecar) or {}
    -- Undocumented, and since LrC 15 it returns before the file is written.
    local ok, err = LrTasks.pcall(photo.saveMetadata, photo)
    if not ok then return { status = "failed", reason = tostring(err) } end

    local after = before
    local written = false
    DevelopSession.waitFor(function()
        if LrFileUtils.exists(sidecar) ~= "file" then return false end
        local now = LrFileUtils.fileAttributes(sidecar) or {}
        written = written or not before.text or now.fileModificationDate ~= attributes.fileModificationDate
            or now.fileSize ~= attributes.fileSize
        if not written and metadataStatus(photo, sidecar) ~= "up_to_date" then return false end
        written = true
        after = inspect(catalog, photo, sidecar)
        return after.matches
    end, SAVE_TIMEOUT_SECONDS)
    local outcome = report(written and after.matches and "verified" or written and "differs" or "unverified",
        after, sidecar, metadataStatus(photo, sidecar))
    if not written then outcome.reason = "the sidecar did not change in time; check again later" end
    return outcome
end

function HandlerXmp.saveXmpMetadata(args, context)
    local ids = args.photo_ids
    if type(ids) ~= "table" or #ids == 0 or #ids > MAX_PHOTOS then
        error("photo_ids must contain 1 to " .. MAX_PHOTOS .. " photos", 0)
    end
    if args.mode ~= "check" and args.mode ~= "save" then error("mode must be check or save", 0) end
    local saving = args.mode == "save"
    local catalog = LrApplication.activeCatalog()
    local startedAt = LrDate.currentTime()
    local resolved = (saving and PhotoLookup.resolveManyForWrite or PhotoLookup.resolveMany)(catalog, ids)
    local results, counts, remaining = {}, {}, {}

    local function body(view)
        for index, entry in ipairs(resolved) do
            if (context and context:isCanceled()) or LrDate.currentTime() - startedAt >= TIME_BUDGET_SECONDS then
                remaining[#remaining + 1] = tostring(entry.id)
            else
                local result
                if not entry.photo then
                    result = { status = "skipped", reason = "photo not found" }
                else
                    local sidecar, reason = target(entry.photo)
                    if not sidecar then
                        result = { status = "skipped", reason = reason }
                    elseif saving then
                        result = savePhoto(catalog, entry.photo, sidecar, args.confirm, view)
                    else
                        result = checkPhoto(catalog, entry.photo, sidecar)
                    end
                end
                result.id = tostring(entry.photo and entry.photo.localIdentifier or entry.id)
                counts[result.status] = (counts[result.status] or 0) + 1
                results[#results + 1] = result
                if context then context:report(index, #resolved, result.id) end
            end
        end
    end
    if saving then
        local LrApplicationView = import 'LrApplicationView'
        DevelopSession.run("save_xmp_metadata", catalog, true, function(view)
            LrApplicationView.switchToModule("library")
            LrApplicationView.gridView()
            body(view)
        end)
    else
        body()
    end

    local good = (counts.verified or 0) + (counts.unchanged or 0) + (counts.matches or 0)
    return {
        success = #remaining == 0 and good == #results,
        complete = #remaining == 0, counts = counts, results = results,
        remaining_ids = #remaining > 0 and remaining or nil,
        scope = "Compares global sliders, crop, profiles and rating. Masks, curves, retouching and AI data are not compared.",
    }
end

return HandlerXmp
