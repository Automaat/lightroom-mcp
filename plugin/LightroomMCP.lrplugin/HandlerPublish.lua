local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local HandlerPublish = {}

-- SDK errors can include provider details. Never return them or an SDK object.
local function read(expected, fn)
    local ok, value = LrTasks.pcall(fn)
    if ok and type(value) == expected then return value end
    return nil
end

local function page(args, key, items, describe)
    if not items then return { status = "unavailable" } end
    local offset, limit = args.offset or 0, args.limit or 100
    local rows = {}
    for i = offset + 1, math.min(#items, offset + limit) do
        local item = items[i]
        if describe then item = describe(item) end
        rows[#rows + 1] = item
    end
    return { [key] = rows, count = #items, has_more = offset + #rows < #items }
end

local function localId(object)
    local ok, id = pcall(function() return object.localIdentifier end)
    if ok and type(id) == "number" and id > 0 and id % 1 == 0 then return id end
    return nil
end

local function describeService(service)
    local row = {
        service_id = localId(service),
        name = read("string", function() return service:getName() end),
    }
    if not row.service_id or not row.name then row.status = "unavailable" end
    return row
end

local function listCollections(service)
    local rows = {}
    local function visit(parent, prefix)
        local collections = read("table", function() return parent:getChildCollections() end)
        local sets = read("table", function() return parent:getChildCollectionSets() end)
        if not collections or not sets then
            if parent == service and not collections and not sets then
                return false
            end
            rows[#rows + 1] = { status = "unavailable", path = prefix }
        end
        for _, collection in ipairs(collections or {}) do
            local row = { collection_id = localId(collection) }
            local name = read("string", function() return collection:getName() end)
            if name then row.path = prefix .. name end
            if not row.collection_id or not row.path then row.status = "unavailable" end
            rows[#rows + 1] = row
        end
        for _, set in ipairs(sets or {}) do
            local name = read("string", function() return set:getName() end)
            if name then
                visit(set, prefix .. name .. " / ")
            else
                rows[#rows + 1] = { status = "unavailable", path = prefix }
            end
        end
        return true
    end
    if not visit(service, "") then return nil end
    return rows
end

-- The three LrPublishedPhoto getters are synchronous. Isolate failures per
-- field without starting a Lightroom task for each photo.
function HandlerPublish.describePhoto(member)
    local row = { status = "unavailable" }
    local gotPhoto, photo = pcall(function() return member:getPhoto() end)
    if gotPhoto then row.photo_id = localId(photo) end
    local gotCount, count = pcall(function() return member:getPublishCount() end)
    local gotFlag, edited = pcall(function() return member:getEditedFlag() end)
    if gotFlag and type(edited) == "boolean" then row.edited = edited end
    if gotCount and type(count) == "number" and count >= 0 and count % 1 == 0 then
        row.publish_count = count
    end
    if row.photo_id and row.publish_count then
        if count == 0 then
            row.status = "never_published"
        elseif row.edited ~= nil then
            row.status = row.edited and "edited" or "unchanged"
        end
    end
    return row
end

function HandlerPublish.getPublishStatus(args)
    args = args or {}
    local catalog = LrApplication.activeCatalog()
    if args.collection_id then
        if not args.service_id then error("collection_id requires service_id") end
        local members = read("table", function()
            local collection = catalog:getPublishedCollectionByLocalIdentifier(args.collection_id)
            if localId(collection:getService()) == args.service_id then
                return collection:getPublishedPhotos()
            end
        end)
        return page(args, "photos", members, HandlerPublish.describePhoto)
    end
    local services = read("table", function() return catalog:getPublishServices() end)
    if not args.service_id then return page(args, "services", services, describeService) end
    if not services then return { status = "unavailable" } end
    for _, service in ipairs(services) do
        if localId(service) == args.service_id then
            return page(args, "collections", listCollections(service))
        end
    end
    return { status = "unavailable" }
end

return HandlerPublish
