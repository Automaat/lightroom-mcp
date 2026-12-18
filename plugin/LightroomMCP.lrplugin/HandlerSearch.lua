local LrApplication = import 'LrApplication'

local Log = require 'Log'
local PhotoSummary = require 'PhotoSummary'

local SearchHandler = {}
local FLAGS = { pick = 1, reject = -1, none = 0 }
local LABELS = { red = 1, yellow = 2, green = 3, blue = 4, purple = 5, none = "none" }
local FILE_TYPES = { DNG = true, RAW = true, JPG = true, TIFF = true, PNG = true,
    PSD = true, VIDEO = true, PSB = true, AVIF = true, JXL = true }

local function enumValue(value, values, name)
    if type(value) ~= "string" or values[value] == nil then
        error(name .. " has an unsupported value", 0)
    end
    return values[value]
end

local function parseDate(value, name)
    if type(value) ~= "string" then
        error(name .. " must be a string in YYYY-MM-DD format", 0)
    end

    local year, month, day = value:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not year then
        error(name .. " must use YYYY-MM-DD format", 0)
    end

    year = tonumber(year)
    month = tonumber(month)
    day = tonumber(day)

    if month < 1 or month > 12 then
        error(name .. " must use a valid calendar date", 0)
    end

    local timestamp = os.time({ year = year, month = month, day = day, hour = 12 })
    local normalized = os.date("*t", timestamp)
    if normalized.year ~= year or normalized.month ~= month or normalized.day ~= day then
        error(name .. " must use a valid calendar date", 0)
    end

    return value, timestamp
end

local function addDays(timestamp, days)
    return os.date("%Y-%m-%d", timestamp + (days * 86400))
end

local function buildSearchDesc(args)
    local desc = { combine = "intersect" }

    if args.filename then
        table.insert(desc, { criteria = "filename", operation = "any", value = args.filename })
    end

    if args.rating then
        table.insert(desc, { criteria = "rating", operation = "==", value = args.rating })
    end

    if args.keywords and #args.keywords > 0 then
        for _, kw in ipairs(args.keywords) do
            table.insert(desc, { criteria = "keywords", operation = "all", value = kw })
        end
    end

    if args.start_date and args.end_date then
        local startDate, startTimestamp = parseDate(args.start_date, "start_date")
        local endDate, endTimestamp = parseDate(args.end_date, "end_date")
        if startTimestamp > endTimestamp then
            error("start_date must be on or before end_date", 0)
        end
        table.insert(desc, {
            criteria = "captureTime",
            operation = "in",
            value = startDate,
            value2 = endDate,
        })
    elseif args.start_date then
        local _, startTimestamp = parseDate(args.start_date, "start_date")
        table.insert(desc, { criteria = "captureTime", operation = ">", value = addDays(startTimestamp, -1) })
    elseif args.end_date then
        local _, endTimestamp = parseDate(args.end_date, "end_date")
        table.insert(desc, { criteria = "captureTime", operation = "<", value = addDays(endTimestamp, 1) })
    end

    for _, field in ipairs({ "camera", "lens", "folder" }) do
        if args[field] ~= nil then
            if type(args[field]) ~= "string" or not args[field]:find("%S") then
                error(field .. " must be a non-empty string", 0)
            end
            table.insert(desc, { criteria = field, operation = field == "folder" and "all" or "==", value = args[field] })
        end
    end
    if args.iso ~= nil then
        if type(args.iso) ~= "number" or args.iso ~= args.iso or args.iso <= 0 or args.iso == math.huge then
            error("iso must be a positive finite number", 0)
        end
        table.insert(desc, { criteria = "isoSpeedRating", operation = "==", value = args.iso })
    end
    if args.focal_length ~= nil then
        if type(args.focal_length) ~= "number" or args.focal_length ~= args.focal_length
            or args.focal_length <= 0 or args.focal_length == math.huge then
            error("focal_length must be a positive finite number", 0)
        end
        table.insert(desc, { criteria = "focalLength", operation = "==", value = args.focal_length })
    end
    if args.flag ~= nil then
        table.insert(desc, { criteria = "pick", operation = "==", value = enumValue(args.flag, FLAGS, "flag") })
    end
    if args.color_label ~= nil then
        table.insert(desc, { criteria = "labelColor", operation = "==", value = enumValue(args.color_label, LABELS, "color_label") })
    end
    if args.edited ~= nil then
        if type(args.edited) ~= "boolean" then error("edited must be a boolean", 0) end
        table.insert(desc, { criteria = "hasAdjustments", operation = args.edited and "isTrue" or "isFalse", value = args.edited })
    end
    if args.file_type ~= nil then
        enumValue(args.file_type, FILE_TYPES, "file_type")
        table.insert(desc, { criteria = "fileFormat", operation = "==", value = args.file_type })
    end

    return desc
end

SearchHandler.buildSearchDesc = buildSearchDesc

local filterNames = {
    filename = "filename", rating = "rating", camera = "camera", lens = "lens", folder = "folder",
    isoSpeedRating = "iso", focalLength = "focal_length", hasAdjustments = "edited", fileFormat = "file_type",
}

local function enumKey(values, value)
    for key, candidate in pairs(values) do
        if candidate == value then return key end
    end
end

local function ruleFilters(rule)
    local field, value = rule.criteria, rule.value
    if (field == "filename" or field == "keywords") and (type(value) ~= "string" or not value:find("%S")) then return end
    if field == "keywords" then return { keywords = { value } } end
    if field == "pick" then return { flag = enumKey(FLAGS, value) } end
    if field == "labelColor" then return { color_label = enumKey(LABELS, value) } end
    if field == "captureTime" then
        if rule.operation == "in" then return { start_date = value, end_date = rule.value2 } end
        local _, timestamp = parseDate(value, field)
        if rule.operation == ">" then return { start_date = addDays(timestamp, 1) } end
        if rule.operation == "<" then return { end_date = addDays(timestamp, -1) } end
    end
    if field == "rating" and (type(value) ~= "number" or value < 0 or value > 5 or value % 1 ~= 0) then return end
    if filterNames[field] then return { [filterNames[field]] = value } end
end

local function sameFields(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for k, v in pairs(a) do if not sameFields(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end

-- Rebuild each term independently: intersection order is immaterial, but
-- another operator, an extra SDK field or a second scalar cannot be discarded.
local function decodeFilters(desc)
    if desc.combine ~= "intersect" or #desc == 0 then return end
    for key in pairs(desc) do
        if key ~= "combine" and (type(key) ~= "number" or key < 1 or key > #desc or key % 1 ~= 0) then return end
    end
    local filters = {}
    for i = 1, #desc do
        local rule = desc[i]
        local term = ruleFilters(rule)
        if not term then return end
        local rebuilt = buildSearchDesc(term)[1]
        if not rebuilt or not sameFields(rule, rebuilt) then return end
        if rule.criteria == "captureTime" and (filters.start_date or filters.end_date) then return end
        for key, value in pairs(term) do
            if key == "keywords" then
                filters.keywords = filters.keywords or {}
                table.insert(filters.keywords, value[1])
            elseif filters[key] ~= nil then
                return
            else
                filters[key] = value
            end
        end
    end
    return filters
end

-- A Lightroom-authored value outside the builder's domain stays readable.
function SearchHandler.savedFilters(desc)
    local ok, filters = pcall(decodeFilters, desc)
    if ok then return filters end
end

function SearchHandler.replacementDescription(filters)
    if type(filters) ~= "table" then error("filters are required") end
    local desc = buildSearchDesc(filters)
    local decoded = SearchHandler.savedFilters(desc)
    if not decoded or not sameFields(filters, decoded) then
        error("Provide at least one valid search filter")
    end
    return desc
end

function SearchHandler.searchPhotos(args)
    local catalog = LrApplication.activeCatalog()
    local searchDesc = buildSearchDesc(args)
    local hasFilters = #searchDesc > 0

    -- floor: the tool schema permits any number, and a fractional offset would
    -- make the page loop index matches[i] with a non-integer key (always nil)
    -- and crash the row builder.
    local limit = math.floor(tonumber(args.limit) or 100)
    if limit < 0 then limit = 0 end
    local offset = math.floor(tonumber(args.offset) or 0)
    if offset < 0 then offset = 0 end

    -- Run the catalog query OUTSIDE withReadAccessDo. findPhotos() runs an
    -- async catalog search that yields; called from inside the read gate on
    -- Windows it deadlocks -- the task never returns and never releases the
    -- gate, wedging the whole bridge until the 30s server timeout (issue #124,
    -- same root cause as #134's getTargetPhotos).
    Log.info(string.format("searchPhotos: querying (hasFilters=%s)", tostring(hasFilters)))
    -- Unrated photos have nil rating; rating>=0 excludes them, so getAllPhotos()
    -- must be used when no filters are specified.
    local matches = (hasFilters
        and catalog:findPhotos{ searchDesc = searchDesc }
        or catalog:getAllPhotos()) or {}

    local total = #matches
    Log.info(string.format("searchPhotos: query returned %d", total))

    local last = math.min(offset + limit, total)
    local results = PhotoSummary.page(catalog, matches, offset + 1, last,
        args.include_path == true, args.include_revision == true)

    Log.info(string.format("Search matched %d photos, returning %d (offset=%d, limit=%d)",
        total, #results, offset, limit))

    local response = {
        count = total,
        photos = results,
        catalog_id = args.include_revision == true and PhotoSummary.catalogId(catalog) or nil,
        has_more = (offset + #results) < total,
    }

    if not hasFilters then
        response.warning = "No filters applied — scanned full catalog. Provide filename, keywords, rating, or date filters to narrow results and improve performance."
    end

    return response
end

function SearchHandler.resolvePhotoUuids(args)
    local uuids = args.uuids
    if type(uuids) ~= "table" or #uuids < 1 or #uuids > 100 then
        error("Supply 1 to 100 photo UUIDs", 0)
    end
    for _, uuid in ipairs(uuids) do
        if type(uuid) ~= "string" or #uuid > 128 or not uuid:match("^[%w%-]+$") then
            error("Invalid photo UUID", 0)
        end
    end

    local catalog = LrApplication.activeCatalog()
    local catalogId = PhotoSummary.catalogId(catalog)
    if type(args.catalog_id) ~= "string" or args.catalog_id:lower() ~= catalogId:lower() then
        error("Saved catalog_id does not match the open catalog", 0)
    end

    -- Query once per UUID outside the read gate. Check the returned identity
    -- before exposing an id, even if a photo disappeared during the batch.
    local byUuid, found = {}, {}
    for _, uuid in ipairs(uuids) do
        if byUuid[uuid] == nil then
            local photo = catalog:findPhotoByUuid(uuid)
            byUuid[uuid] = photo or false
            if photo then found[#found + 1] = photo end
        end
    end
    local keys = PhotoSummary.revisionKeys({ 'isVirtualCopy' })
    local raw = #found > 0 and catalog:batchGetRawMetadata(found, keys) or {}
    local rows = {}
    for i, uuid in ipairs(uuids) do
        local photo = byUuid[uuid]
        local values = raw[photo]
        if values and values.uuid == uuid then
            rows[i] = { id = photo.localIdentifier, isVirtualCopy = values.isVirtualCopy == true }
            PhotoSummary.addRevision(rows[i], values)
        else
            rows[i] = { uuid = uuid, missing = true }
        end
    end
    return { catalog_id = catalogId, photos = rows }
end

return SearchHandler
