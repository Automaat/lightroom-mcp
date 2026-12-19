local LrApplication = import 'LrApplication'
local PhotoLookup = require 'PhotoLookup'
local PhotoSummary = require 'PhotoSummary'
local KeywordTree = require 'KeywordTree'
local HandlerSearch = require 'HandlerSearch'

local Handler = {}
local FIELD_IDS = { 'aiScore', 'aiReason' }

local function validateIds(ids)
    if type(ids) ~= 'table' or #ids == 0 or #ids > 1000 then
        error('photo_ids must contain between 1 and 1000 photo IDs or paths')
    end
    for _, id in ipairs(ids) do
        if (type(id) ~= 'string' or id == '') and
            (type(id) ~= 'number' or id ~= math.floor(id) or id < 1 or id == math.huge) then
            error('photo_ids must contain photo IDs or paths')
        end
    end
end

function Handler.setAiMetadata(args)
    validateIds(args.photo_ids)
    local score, reason = args.score, args.reason
    if score == nil and reason == nil then error('give at least one of score or reason') end
    if score ~= nil and score ~= '' and
        (type(score) ~= 'number' or score ~= score or score < 0 or score > 100 or score ~= math.floor(score)) then
        error('score must be an integer between 0 and 100, or an empty string to clear')
    end
    if reason ~= nil then
        if type(reason) ~= 'string' then error('reason must be a string') end
        -- JSON supplies UTF-8; count characters rather than continuation bytes.
        local _, characters = reason:gsub('[^\128-\191]', '')
        if characters > 1024 then error('reason must contain at most 1024 characters') end
    end

    local catalog = LrApplication.activeCatalog()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)
    local updated, missing = 0, {}
    catalog:withWriteAccessDo('Set AI Metadata', function()
        for _, entry in ipairs(resolved) do
            if entry.photo then
                if score ~= nil then
                    local value
                    if score ~= '' then value = tostring(score) end
                    entry.photo:setPropertyForPlugin(_PLUGIN, 'aiScore', value)
                end
                if reason ~= nil then
                    local value
                    if reason ~= '' then value = reason end
                    entry.photo:setPropertyForPlugin(_PLUGIN, 'aiReason', value)
                end
                updated = updated + 1
            else
                missing[#missing + 1] = tostring(entry.id)
            end
        end
    end)
    return { success = true, updated = updated, missing = missing }
end

function Handler.getAiMetadata(args)
    validateIds(args.photo_ids)
    local catalog = LrApplication.activeCatalog()
    local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
    local photos, seen, missing = {}, {}, {}
    for _, entry in ipairs(resolved) do
        if entry.photo then
            if not seen[entry.photo] then
                seen[entry.photo] = true
                photos[#photos + 1] = entry.photo
            end
        else
            missing[#missing + 1] = tostring(entry.id)
        end
    end
    local values = {}
    if #photos > 0 then values = catalog:batchGetPropertyForPlugin(photos, _PLUGIN, FIELD_IDS) end
    local results = {}
    for _, entry in ipairs(resolved) do
        if entry.photo then
            local fields = values[entry.photo] or {}
            results[#results + 1] = {
                photo_id = tostring(entry.photo.localIdentifier),
                score = tonumber(fields.aiScore),
                reason = fields.aiReason,
            }
        end
    end
    return { photos = results, missing = missing }
end

local function checkedKeyword(catalog, path)
    local parent
    for _, name in ipairs(KeywordTree.split(path)) do
        local found
        for _, child in ipairs(KeywordTree.children(catalog, parent)) do
            if child:getName() == name then
                if found then error('Ambiguous keyword path', 0) end
                found = child
            end
        end
        if not found then error('Missing keyword path', 0) end
        parent = found
    end
    if KeywordTree.pathOf(parent) ~= path then error('Keyword path changed', 0) end
    return parent
end

function Handler.previewSuggestions(args)
    if args.allow_processing ~= true then error('Local processing requires permission', 0) end
    local page = HandlerSearch.resolvePhotoUuids(args)
    if args.species then
        local catalog = LrApplication.activeCatalog()
        if PhotoSummary.catalogId(catalog) ~= page.catalog_id then error('Catalog changed', 0) end
        for _, path in ipairs(args.species) do checkedKeyword(catalog, path) end
        page.paths_checked = true
    end
    return page
end

local function checkRevision(photo, row)
    if photo.localIdentifier ~= row.id or photo:getRawMetadata('uuid') ~= row.uuid or
        (row.lastEditTime == nil and row.editCount == nil) then error('Photo changed', 0) end
    -- Match the precision sent by JSON.lua, including fractional timestamps.
    for _, field in ipairs({ 'lastEditTime', 'editCount' }) do
        local value = photo:getRawMetadata(field)
        if value ~= nil then value = tonumber(tostring(value)) end
        if value ~= row[field] then error('Photo revision changed', 0) end
    end
end

function Handler.applySuggestions(args)
    local rows = args.selections
    if args.approve ~= true or type(rows) ~= 'table' or #rows < 1 or #rows > 16 then
        error('Approve 1 to 16 selected suggestions', 0)
    end
    local catalog = LrApplication.activeCatalog()
    if PhotoSummary.catalogId(catalog) ~= args.catalog_id then error('Catalog changed', 0) end
    local photos, seen = {}, {}
    for i, row in ipairs(rows) do
        local score = row.score
        if type(row.uuid) ~= 'string' or seen[row.uuid] or (score == nil and row.keyword == nil)
            or (row.keyword ~= nil and type(row.keyword) ~= 'string')
            or (score ~= nil and (type(score) ~= 'number' or score < 0 or score > 100 or score ~= math.floor(score))) then
            error('Invalid selection', 0)
        end
        seen[row.uuid] = true
        photos[i] = catalog:findPhotoByUuid(row.uuid)
        if not photos[i] then error('Photo missing', 0) end
    end

    catalog:withWriteAccessDo('Apply photo suggestions', function()
        if PhotoSummary.catalogId(catalog) ~= args.catalog_id then error('Catalog changed', 0) end
        local keywords = {}
        -- Validate the entire selection under the write lock before changing any photo.
        for i, row in ipairs(rows) do
            local photo = photos[i]
            checkRevision(photo, row)
            if row.keyword then keywords[i] = checkedKeyword(catalog, row.keyword) end
            if row.score ~= nil and (photo:getPropertyForPlugin(_PLUGIN, 'aiScore') ~= nil
                or photo:getPropertyForPlugin(_PLUGIN, 'aiReason') ~= nil) then
                error('Private AI metadata already set', 0)
            end
        end
        for i, row in ipairs(rows) do
            if keywords[i] then photos[i]:addKeyword(keywords[i]) end
            if row.score ~= nil then photos[i]:setPropertyForPlugin(_PLUGIN, 'aiScore', tostring(row.score)) end
        end
    end)
    return { catalog_id = args.catalog_id, applied = rows }
end

return Handler
