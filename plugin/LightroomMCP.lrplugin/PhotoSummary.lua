local LrDigest = import 'LrDigest'

local PhotoSummary = {}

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

PhotoSummary.jsonSafe = jsonSafe

local RAW_KEYS = { 'path', 'rating', 'pickStatus', 'colorNameForLabel' }

function PhotoSummary.revisionKeys(keys)
    local result = {}
    for i, key in ipairs(keys) do result[i] = key end
    for _, key in ipairs({ 'uuid', 'lastEditTime', 'editCount' }) do
        result[#result + 1] = key
    end
    return result
end

function PhotoSummary.addRevision(row, raw)
    row.uuid = raw.uuid
    row.lastEditTime = raw.lastEditTime
    row.editCount = raw.editCount
end

function PhotoSummary.catalogId(catalog)
    local path = catalog:getPath()
    if type(path) ~= "string" or path == "" then error("Cannot identify the open catalog", 0) end
    local hex = LrDigest.SHA256.digest(path)
    if type(hex) ~= 'string' or #hex ~= 64 then error('Cannot identify the open catalog', 0) end
    return hex
end

function PhotoSummary.flagRevision(catalogId, photo)
    local uuid = photo:getRawMetadata("uuid")
    local status = photo:getRawMetadata("pickStatus") or 0
    if not uuid or uuid == "" then error("Missing photo UUID", 0) end
    return table.concat({ catalogId, photo.localIdentifier, uuid, status }, ":"), status
end

local REVISION_KEYS = PhotoSummary.revisionKeys(RAW_KEYS)
local FORMATTED_KEYS = { 'fileName', 'dateTimeOriginal' }
-- Lightroom Classic 16.0.1 reports an unlabeled photo as "gray" (the photos
-- search_photos finds with color_label "none").
local NO_LABEL = { [""] = true, none = true, gray = true }

function PhotoSummary.rows(catalog, photos, includePath, includeRevision)
    local rows = {}
    if #photos == 0 then return rows end
    local raw = catalog:batchGetRawMetadata(photos, includeRevision and REVISION_KEYS or RAW_KEYS) or {}
    local formatted = catalog:batchGetFormattedMetadata(photos, FORMATTED_KEYS) or {}
    for i, photo in ipairs(photos) do
        local r = raw[photo] or {}
        local f = formatted[photo] or {}
        rows[i] = {
            id = photo.localIdentifier,
            filename = f.fileName,
            rating = r.rating,
            dateTimeOriginal = f.dateTimeOriginal,
        }
        -- Flag and label only when set, so a row answers "which are picked or
        -- blue?" without a get_photo_metadata call per photo.
        if r.pickStatus ~= nil and r.pickStatus ~= 0 then rows[i].pickStatus = r.pickStatus end
        if r.colorNameForLabel ~= nil and not NO_LABEL[r.colorNameForLabel] then
            rows[i].colorLabel = r.colorNameForLabel
        end
        if includeRevision then PhotoSummary.addRevision(rows[i], r) end
        if includePath then rows[i].path = r.path end
    end
    return rows
end

function PhotoSummary.page(catalog, photos, first, last, includePath, includeRevision)
    local slice = {}
    for i = first, last do slice[#slice + 1] = photos[i] end
    return PhotoSummary.rows(catalog, slice, includePath, includeRevision)
end

return PhotoSummary
