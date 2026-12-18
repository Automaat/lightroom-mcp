local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local PhotoLookup = require 'PhotoLookup'
local Log = require 'Log'
local PhotoSummary = require 'PhotoSummary'
local PhotoSources = require 'PhotoSources'

local SelectionHandler = {}

local function activeSources(catalog, includePath)
    local sources = {}
    for i, source in ipairs(catalog:getActiveSources() or {}) do
        if type(source) == "string" then
            sources[i] = { type = "catalog", name = source }
        else
            local item = { type = source:type(), name = source:getName() }
            if item.type == "LrFolder" then
                if includePath then item.path = source:getPath() end
            else
                item.id = source.localIdentifier
            end
            sources[i] = item
        end
    end
    return sources
end

-- Only copy documented values. SDK extensions can contain opaque objects.
local function viewFilter(catalog)
    local ok, filter, preset = LrTasks.pcall(function() return catalog:getCurrentViewFilter() end)
    if not ok or type(filter) ~= "table" then return { available = false } end

    local result = { available = true }
    if type(preset) == "string" then result.preset = preset end
    for _, key in ipairs({
        "columnBrowserActive", "filtersActive", "searchStringActive",
        "label1", "label2", "label3", "label4", "label5", "customLabel", "nolabel",
    }) do
        if type(filter[key]) == "boolean" then result[key] = filter[key] end
    end
    for _, key in ipairs({ "ratingOp", "pick", "edit", "whichCopies", "searchOp", "searchString", "searchTarget" }) do
        if type(filter[key]) == "string" then result[key] = filter[key] end
    end
    local rating = filter.minRating
    if type(rating) == "number" and rating >= 0 and rating <= 5 then result.minRating = rating end
    if type(filter.columnBrowserDesc) == "table" then
        local columns = {}
        for _, column in ipairs(filter.columnBrowserDesc) do
            if type(column) == "table" and type(column.criteria) == "string" then
                columns[#columns + 1] = { criteria = column.criteria }
            end
        end
        result.columnBrowserDesc = columns
    end
    return result
end

function SelectionHandler.getSelectedPhotos(args)
    args = args or {}
    local catalog = LrApplication.activeCatalog()

    -- floor: the tool schema permits any number, and a fractional offset would
    -- make the page loop index matches[i] with a non-integer key (always nil)
    -- and crash the row builder.
    local limit = math.floor(tonumber(args.limit) or 100)
    if limit < 0 then limit = 0 end
    local offset = math.floor(tonumber(args.offset) or 0)
    if offset < 0 then offset = 0 end

    -- Acquire the target set OUTSIDE withReadAccessDo. getTargetPhotos() reads
    -- the live view selection, which yields to the UI thread; called from
    -- inside the read gate on Windows it deadlocks -- the task never returns
    -- and never releases the gate, so the whole bridge wedges until the 30s
    -- server timeout (issues #134, #124).
    Log.info("getSelectedPhotos: requesting target photos")
    local matches, scope, activeId = PhotoSources.targets(catalog)
    local sources, filter
    if args.include_view == true then
        sources = activeSources(catalog, args.include_path == true)
        filter = viewFilter(catalog)
    end
    local total = #matches
    Log.info(string.format("getSelectedPhotos: getTargetPhotos returned %d", total))

    local last = math.min(offset + limit, total)
    local results = PhotoSummary.page(catalog, matches, offset + 1, last,
        args.include_path == true, args.include_revision == true)

    Log.info(string.format("getSelectedPhotos: returning %d (offset=%d, limit=%d)",
        #results, offset, limit))

    return {
        count = total,
        scope = scope,
        active_photo_id = activeId,
        active_sources = sources,
        view_filter = filter,
        photos = results,
        catalog_id = args.include_revision == true and PhotoSummary.catalogId(catalog) or nil,
        has_more = (offset + #results) < total,
    }
end

-- Test-only: kept out of server/src/tool-contracts.ts so it is reachable from
-- the raw TCP probe but never from an MCP client, which must not be able to
-- reorder the user's filmstrip. Lets the e2e playbook stage the selection that
-- get_selected_photos reads back, instead of a human clicking in Lightroom.
function SelectionHandler.setSelection(args)
    args = args or {}
    local ids = args.photo_ids
    if type(ids) ~= "table" or ids[1] == nil then
        error("photo_ids is required")
    end

    local catalog = LrApplication.activeCatalog()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, ids)

    local photos = {}
    local missing = {}
    local seen = {}
    local selectedCount = 0
    local missingCount = 0
    for _, entry in ipairs(resolved) do
        if entry.photo then
            if not seen[entry.photo] then
                seen[entry.photo] = true
                selectedCount = selectedCount + 1
                photos[selectedCount] = entry.photo
            end
        else
            missingCount = missingCount + 1
            missing[missingCount] = tostring(entry.id)
        end
    end

    if selectedCount == 0 then
        error("No photos matched photo_ids")
    end

    -- Yields to the UI thread, so it must stay OUTSIDE withReadAccessDo for the
    -- same reason getTargetPhotos does (#134/#124). First arg becomes active.
    Log.info(string.format("setSelection: selecting %d (missing %d)", selectedCount, missingCount))
    catalog:setSelectedPhotos(photos[1], photos)

    -- Lightroom ignores photos outside the current view source and leaves the
    -- old selection in place, reporting nothing. Read the selection back so a
    -- caller is never told a selection happened that did not.
    local requested = {}
    for _, photo in ipairs(photos) do
        requested[photo] = true
    end
    local actualCount = 0
    for _, photo in ipairs(catalog:getTargetPhotos() or {}) do
        if requested[photo] then
            actualCount = actualCount + 1
        end
    end

    local result = {
        selected = actualCount,
        requested = selectedCount,
        active = photos[1].localIdentifier,
        missing = missing,
    }
    if actualCount < selectedCount then
        result.warning = string.format(
            "Lightroom selected %d of %d photos: the rest are not in the current view source. "
            .. "Switch Lightroom to a source that contains them, such as All Photographs.",
            actualCount, selectedCount)
    end
    return result
end

return SelectionHandler
