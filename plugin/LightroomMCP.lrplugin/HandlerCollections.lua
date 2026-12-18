local LrApplication = import 'LrApplication'

local PhotoLookup = require 'PhotoLookup'
local Log = require 'Log'
local PhotoSummary = require 'PhotoSummary'
local SearchHandler = require 'HandlerSearch'

local CollectionsHandler = {}

function CollectionsHandler.listCollections(args)
    args = args or {}
    local catalog = LrApplication.activeCatalog()
    local all = {}

    local limit = math.max(0, math.floor(tonumber(args.limit) or 100))
    local offset = math.max(0, math.floor(tonumber(args.offset) or 0))

    catalog:withReadAccessDo(function()
        for _, collection in ipairs(catalog:getChildCollections()) do
            table.insert(all, {
                collection = collection,
                name = collection:getName(),
                type = collection:type(),
                isSmartCollection = collection:isSmartCollection(),
            })
        end

        local function addCollectionsFromSet(collSet, prefix)
            for _, coll in ipairs(collSet:getChildCollections()) do
                table.insert(all, {
                    collection = coll,
                    name = prefix .. coll:getName(),
                    type = coll:type(),
                    isSmartCollection = coll:isSmartCollection(),
                })
            end
            for _, childSet in ipairs(collSet:getChildCollectionSets()) do
                addCollectionsFromSet(childSet, prefix .. childSet:getName() .. " / ")
            end
        end

        for _, set in ipairs(catalog:getChildCollectionSets()) do
            addCollectionsFromSet(set, set:getName() .. " / ")
        end
    end)

    local total = #all
    local last = math.min(offset + limit, total)
    local slice = {}
    for i = offset + 1, last do
        local entry = all[i]
        entry.photoCount = #(entry.collection:getPhotos() or {})
        entry.collection = nil
        table.insert(slice, entry)
    end

    Log.info(string.format("Found %d collections, returning %d (offset=%d, limit=%d)",
        total, #slice, offset, limit))

    return {
        count = total,
        collections = slice,
        has_more = (offset + #slice) < total,
    }
end

-- Splits a collection set path on the " / " separator listCollections uses.
-- `field` names the argument in errors (default "parent").
local function splitSetPath(path, field)
    field = field or "parent"
    local names = {}
    local rest = path
    while true do
        local first, last = rest:find(" / ", 1, true)
        local name = first and rest:sub(1, first - 1) or rest
        if name:match("^%s*$") then
            error(field .. " contains an empty collection set name: " .. path)
        end
        -- Edge spaces or slashes come from a malformed separator ("A /",
        -- "A / /B"); the set would exist but its path could not be read back.
        if name:match("^[%s/]") or name:match("[%s/]$") then
            error(string.format(
                "%s has a malformed collection set name '%s'; separate sets with ' / ': %s",
                field, name, path))
        end
        table.insert(names, name)
        if not first then
            return names
        end
        rest = rest:sub(last + 1)
    end
end

-- Lightroom compares sibling names ignoring case, and collections and
-- collection sets under one parent share those names.
local function findNamed(items, name)
    local wanted = name:lower()
    for _, item in ipairs(items) do
        if item:getName():lower() == wanted then
            return item
        end
    end
    return nil
end

local function createCollection(args, searchDesc)
    if type(args.name) ~= "string" or args.name:match("^%s*$") then
        error("name is required")
    end
    if args.parent ~= nil and type(args.parent) ~= "string" then
        error("parent must be a collection set path")
    end

    local catalog = LrApplication.activeCatalog()
    local collectionName = args.name
    local setNames = args.parent and splitSetPath(args.parent) or {}
    local parentSet = nil
    local existingLevels = 0

    -- Existing sets are reused under their stored names: asking Lightroom to
    -- create "trips" beside "Trips" fails with "name is not unique".
    if setNames[1] then
        catalog:withReadAccessDo(function()
            local sets = catalog:getChildCollectionSets()
            local collections = catalog:getChildCollections()
            for i, setName in ipairs(setNames) do
                local found = findNamed(sets, setName)
                if not found then
                    if findNamed(collections, setName) then
                        error(string.format("parent '%s' names a collection, not a collection set",
                            setName))
                    end
                    break
                end
                setNames[i] = found:getName()
                parentSet = found
                existingLevels = i
                sets = found:getChildCollectionSets()
                collections = found:getChildCollections()
            end
        end)
    end

    local parentPath = table.concat(setNames, " / ")
    local path = setNames[1] and (parentPath .. " / " .. collectionName) or collectionName

    -- Lightroom refuses to read a collection set in the withWriteAccessDo that
    -- created it ("Can't get collection information after creating collection
    -- inside the same withWriteAccessDo function"), so the collection goes in
    -- a second gate, where the new set can be read.
    if existingLevels < #setNames then
        catalog:withWriteAccessDo("Create Collection Sets", function()
            for i = existingLevels + 1, #setNames do
                local set = catalog:createCollectionSet(setNames[i], parentSet, true)
                -- A name clash returns nil instead of raising; the failed gate
                -- rolls back the sets created before it.
                if not set then
                    error("Lightroom did not create collection set: " .. setNames[i])
                end
                parentSet = set
            end
        end)
    end

    catalog:withWriteAccessDo("Create Collection", function()
        -- Checked inside the gate that creates, so a concurrent create cannot
        -- slip in between. A same-named collection would also make
        -- add_to_collection's bare-name lookup ambiguous.
        local collections = parentSet and parentSet:getChildCollections() or catalog:getChildCollections()
        local sets = parentSet and parentSet:getChildCollectionSets() or catalog:getChildCollectionSets()
        if findNamed(collections, collectionName) then
            error("Collection already exists: " .. path)
        end
        local clash = findNamed(sets, collectionName)
        if clash then
            error(string.format("A collection set named '%s' already exists %s",
                clash:getName(), parentSet and ("in " .. parentPath) or "at the top level"))
        end

        local created
        if searchDesc then
            created = catalog:createSmartCollection(collectionName, searchDesc, parentSet, false)
        else
            created = catalog:createCollection(collectionName, parentSet, false)
        end
        if not created then
            error("Lightroom did not create collection: " .. path)
        end
        Log.info("Created collection: " .. path)
    end)

    return {
        success = true,
        path = path,
    }
end

function CollectionsHandler.createCollection(args)
    return createCollection(args)
end

function CollectionsHandler.createSmartCollection(args)
    local searchDesc = SearchHandler.buildSearchDesc(args)
    if #searchDesc == 0 then
        error("At least one search filter is required")
    end
    return createCollection(args, searchDesc)
end

-- Match the paths returned by listCollections, then bare names of nested
-- collections. A listed path wins: a top-level "City" beside "Trips / City"
-- has no other name to be addressed by.
local function findAllCollections(catalog, name, pathOnly)
    local byPath = {}
    local byName = {}
    for _, collection in ipairs(catalog:getChildCollections()) do
        if collection:getName() == name then
            table.insert(byPath, collection)
        end
    end

    local function findInSet(collSet, prefix)
        for _, coll in ipairs(collSet:getChildCollections()) do
            if prefix .. coll:getName() == name then
                table.insert(byPath, coll)
            elseif coll:getName() == name then
                table.insert(byName, coll)
            end
        end
        for _, childSet in ipairs(collSet:getChildCollectionSets()) do
            findInSet(childSet, prefix .. childSet:getName() .. " / ")
        end
    end

    for _, set in ipairs(catalog:getChildCollectionSets()) do
        findInSet(set, set:getName() .. " / ")
    end

    if pathOnly or byPath[1] then
        return byPath
    end
    return byName
end

-- Resolves a bare name or listed path to exactly one collection. A bare name
-- shared by several collections is rejected rather than resolved to whichever
-- enumerates first.
local function findOneCollection(catalog, name)
    local matches = findAllCollections(catalog, name)
    if #matches == 0 then
        error("Collection not found: " .. name)
    end
    if #matches > 1 then
        error(string.format("%d collections are named '%s'; use a collection path", #matches, name))
    end
    return matches[1]
end

CollectionsHandler.findOneCollection = findOneCollection

local function smartCollection(catalog, name)
    if type(name) ~= "string" or not name:find("%S") then error("collection_name is required") end
    local collection = findOneCollection(catalog, name)
    if not collection:isSmartCollection() then error("Not a smart collection: " .. name) end
    return collection
end

-- JSON.lua treats mixed tables as arrays and drops combine, including
-- inside nested groups. Keep each group's children separate from its fields.
local function describe(value)
    if type(value) ~= "table" then return value end
    local fields, items = {}, {}
    for i, child in ipairs(value) do
        items[i] = describe(child)
    end
    for key, child in pairs(value) do
        if items[key] == nil then
            fields[tostring(key)] = describe(child)
        end
    end
    if not next(fields) then return items end
    if #items > 0 and fields.combine and fields.rules == nil then
        fields.rules = items
    else
        for i, child in ipairs(items) do fields[tostring(i)] = child end
    end
    return fields
end

function CollectionsHandler.getSmartCollectionRules(args)
    local catalog = LrApplication.activeCatalog()
    local desc = smartCollection(catalog, args.collection_name):getSearchDescription()
    local filters = SearchHandler.savedFilters(desc)
    return { description = describe(desc), editable = filters ~= nil, filters = filters }
end

function CollectionsHandler.setSmartCollectionRules(args)
    local replacement = SearchHandler.replacementDescription(args.filters)
    local catalog = LrApplication.activeCatalog()
    catalog:withWriteAccessDo("Set Smart Collection Rules", function()
        local collection = smartCollection(catalog, args.collection_name)
        if not SearchHandler.savedFilters(collection:getSearchDescription()) then
            error("Cannot replace unsupported smart collection rules without losing information")
        end
        collection:setSearchDescription(replacement)
    end)
    return { success = true }
end

function CollectionsHandler.addToCollection(args)
    if not args.collection_name then
        error("collection_name is required")
    end

    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local catalog = LrApplication.activeCatalog()
    local addedCount = 0
    local missingIds = {}
    local missingCount = 0

    -- Reject an unknown collection BEFORE resolving ids. Resolution scans the
    -- whole catalog and costs tens of seconds on a large library; spending that
    -- only to discover a typo'd name pushed the request past the server's
    -- timeout, so the caller got no answer at all instead of "Collection not
    -- found".
    catalog:withReadAccessDo(function()
        findOneCollection(catalog, args.collection_name)
    end)

    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)

    catalog:withWriteAccessDo("Add Photos to Collection", function()
        -- Looked up again rather than carried across gates: the check above
        -- only proved the name resolved then, and the write gate is what makes
        -- the result safe to act on.
        local targetCollection = findOneCollection(catalog, args.collection_name)

        -- Find and add photos
        local photosToAdd = {}
        for _, entry in ipairs(resolved) do
            if entry.photo then
                table.insert(photosToAdd, entry.photo)
            else
                missingCount = missingCount + 1
                missingIds[missingCount] = tostring(entry.id)
            end
        end

        if #photosToAdd > 0 then
            targetCollection:addPhotos(photosToAdd)
            addedCount = #photosToAdd
        end
    end)

    Log.info(string.format("Added %d photos to collection: %s", addedCount, args.collection_name))

    -- Unresolvable ids used to vanish into a "success" with added=0, leaving the
    -- caller no way to tell a typo'd id from an empty add.
    return {
        success = true,
        added = addedCount,
        missing = missingIds,
    }
end

-- Removes photos from a collection only; they stay in the catalog.
function CollectionsHandler.removeFromCollection(args)
    if not args.collection_name then
        error("collection_name is required")
    end

    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local catalog = LrApplication.activeCatalog()
    local removedCount = 0
    local notInCollection = 0
    local missingIds = {}
    local missingCount = 0

    -- Checked before resolving ids, as add_to_collection does: resolution scans
    -- the catalog, too slow to spend on a typo'd name.
    local problem = nil
    catalog:withReadAccessDo(function()
        local matches = findAllCollections(catalog, args.collection_name)
        if #matches == 0 then
            problem = "Collection not found: " .. args.collection_name
        elseif #matches > 1 then
            problem = string.format("%d collections are named '%s'; use a collection path",
                #matches, args.collection_name)
        elseif matches[1]:isSmartCollection() then
            problem = "Cannot remove photos from a smart collection: " .. args.collection_name
        end
    end)
    if problem then
        error(problem)
    end

    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)

    catalog:withWriteAccessDo("Remove Photos from Collection", function()
        local matches = findAllCollections(catalog, args.collection_name)
        if #matches == 0 then
            error("Collection not found: " .. args.collection_name)
        end
        if #matches > 1 then
            error(string.format("%d collections are named '%s'; use a collection path",
                #matches, args.collection_name))
        end
        local targetCollection = matches[1]
        if targetCollection:isSmartCollection() then
            error("Cannot remove photos from a smart collection: " .. args.collection_name)
        end

        local members = {}
        for _, photo in ipairs(targetCollection:getPhotos()) do
            members[photo] = true
        end

        -- Only members count as removed, so `removed` says what changed rather
        -- than echoing how many ids were sent.
        local photosToRemove = {}
        local selected = {}
        for _, entry in ipairs(resolved) do
            if not entry.photo then
                missingCount = missingCount + 1
                missingIds[missingCount] = tostring(entry.id)
            elseif members[entry.photo] then
                if not selected[entry.photo] then
                    table.insert(photosToRemove, entry.photo)
                    selected[entry.photo] = true
                end
            else
                notInCollection = notInCollection + 1
            end
        end

        if #photosToRemove > 0 then
            targetCollection:removePhotos(photosToRemove)
            removedCount = #photosToRemove
        end
    end)

    Log.info(string.format("Removed %d photos from collection: %s", removedCount, args.collection_name))

    return {
        success = true,
        removed = removedCount,
        not_in_collection = notInCollection,
        missing = missingIds,
    }
end

-- Returns a page of a collection's photos, regular or smart, in the shape
-- search_photos uses.
function CollectionsHandler.getCollectionPhotos(args)
    args = args or {}
    if type(args.collection_name) ~= "string" or args.collection_name == "" then
        error("collection_name is required")
    end

    -- floor: a fractional offset would index photos[i] with a non-integer key
    -- (always nil) and crash the row builder.
    local limit = math.floor(tonumber(args.limit) or 100)
    if limit < 0 then limit = 0 end
    local offset = math.floor(tonumber(args.offset) or 0)
    if offset < 0 then offset = 0 end

    local catalog = LrApplication.activeCatalog()

    local collection = nil
    local problem = nil
    catalog:withReadAccessDo(function()
        local matches = findAllCollections(catalog, args.collection_name)
        if #matches == 0 then
            problem = "Collection not found: " .. args.collection_name
        elseif #matches > 1 then
            problem = string.format("%d collections are named '%s'; use a collection path",
                #matches, args.collection_name)
        else
            collection = matches[1]
        end
    end)
    if problem then
        error(problem)
    end

    -- OUTSIDE withReadAccessDo: a smart collection's getPhotos() runs a
    -- catalog search, and a query that yields inside the read gate deadlocks
    -- on Windows (#134/#124), as getTargetPhotos and findPhotos do.
    local photos = collection:getPhotos() or {}
    local total = #photos

    local last = math.min(offset + limit, total)
    local results = PhotoSummary.page(catalog, photos, offset + 1, last,
        args.include_path == true, args.include_revision == true)

    Log.info(string.format("Collection %s has %d photos, returning %d (offset=%d, limit=%d)",
        args.collection_name, total, #results, offset, limit))

    return {
        count = total,
        photos = results,
        catalog_id = args.include_revision == true and PhotoSummary.catalogId(catalog) or nil,
        has_more = (offset + #results) < total,
    }
end

-- Deletes the collection itself; its photos stay in the catalog.
function CollectionsHandler.deleteCollection(args)
    if type(args.collection_name) ~= "string" or args.collection_name == "" then
        error("collection_name is required")
    end

    local catalog = LrApplication.activeCatalog()
    local found
    catalog:withReadAccessDo(function()
        found = findOneCollection(catalog, args.collection_name)
    end)
    local photoCount = #(found:getPhotos() or {})

    catalog:withWriteAccessDo("Delete Collection", function()
        findOneCollection(catalog, args.collection_name):delete()
    end)

    Log.info(string.format("Deleted collection: %s (%d photos, still in the catalog)",
        args.collection_name, photoCount))

    return {
        success = true,
        photo_count = photoCount,
        message = "Photos stay in the catalog.",
    }
end

-- Finds the collection set at `names` (top level first), matching names
-- ignoring case as Lightroom does. Returns the set and its path as stored, or
-- nil when any level is missing. A set whose own name contains ' / ' reads
-- the same as a nested path, so a path that could name either is refused.
local function lookupSet(catalog, names)
    local sets = catalog:getChildCollectionSets()
    local found = nil
    local stored = {}
    for i, name in ipairs(names) do
        for last = i + 1, #names do
            local literal = findNamed(sets, table.concat(names, " / ", i, last))
            if literal then
                error(string.format("Collection set path '%s' is ambiguous: the set '%s' has ' / ' in its name; "
                    .. "rename it in Lightroom first", table.concat(names, " / "), literal:getName()), 0)
            end
        end
        found = findNamed(sets, name)
        if not found then return nil end
        stored[i] = found:getName()
        sets = found:getChildCollectionSets()
    end
    return found, table.concat(stored, " / ")
end

-- Everything inside `set`: the collections and child sets in delete order
-- (collections first, then sets deepest first), with their paths.
local function contentsOf(set, prefix)
    local collections, sets, paths, setPaths = {}, {}, {}, {}
    local function walk(current, currentPrefix)
        for _, collection in ipairs(current:getChildCollections()) do
            collections[#collections + 1] = collection
            paths[#paths + 1] = currentPrefix .. collection:getName()
        end
        for _, child in ipairs(current:getChildCollectionSets()) do
            walk(child, currentPrefix .. child:getName() .. " / ")
            sets[#sets + 1] = child
            setPaths[#setPaths + 1] = currentPrefix .. child:getName()
        end
    end
    walk(set, prefix .. " / ")
    return collections, sets, paths, setPaths
end

local function sameItems(left, right)
    if #left ~= #right then return false end
    local seen = {}
    for _, item in ipairs(left) do seen[item] = (seen[item] or 0) + 1 end
    for _, item in ipairs(right) do
        if not seen[item] or seen[item] == 0 then return false end
        seen[item] = seen[item] - 1
    end
    return true
end

local function collectionPath(collection)
    local path = collection:getName()
    local parent = collection:getParent()
    while parent do
        path = parent:getName() .. " / " .. path
        parent = parent:getParent()
    end
    return path
end

local function sameRules(left, right)
    if left == right then return true end
    if type(left) ~= "table" or type(right) ~= "table" then return false end
    for key, value in pairs(left) do
        if not sameRules(value, right[key]) then return false end
    end
    for key in pairs(right) do
        if left[key] == nil then return false end
    end
    return true
end

-- A smart collection runs a search here. Keep it outside both catalog gates.
local function memberIds(collection)
    local ids = {}
    for i, photo in ipairs(collection:getPhotos()) do ids[i] = photo.localIdentifier end
    return ids
end

local function changeCollection(selector, newName, parentNames)
    if type(selector) ~= "string" or not selector:find("%S") then error("collection_name is required") end
    local catalog = LrApplication.activeCatalog()
    local collection = findOneCollection(catalog, selector)
    local original = collectionPath(collection)
    local id = collection.localIdentifier
    local members = memberIds(collection)
    local rules = collection:isSmartCollection() and collection:getSearchDescription()
    local path

    catalog:withWriteAccessDo(newName and "Rename Collection" or "Move Collection", function()
        local current = findOneCollection(catalog, selector)
        if current.localIdentifier ~= id or collectionPath(current) ~= original then
            error("Collection changed before writing: " .. original)
        end
        local parent = current:getParent()
        local destination = parent
        if parentNames then
            destination = lookupSet(catalog, parentNames)
            if parentNames[1] and not destination then
                error("Collection set not found: " .. table.concat(parentNames, " / "))
            end
        end
        local name = newName or current:getName()
        path = destination and (collectionPath(destination) .. " / " .. name) or name
        local container = destination or catalog
        local sibling = findNamed(container:getChildCollections(), name)
        if (sibling and sibling.localIdentifier ~= id) or findNamed(container:getChildCollectionSets(), name) then
            error("Collection or collection set already exists: " .. path)
        end
        -- A literal ' / ' in an existing name can also shadow the resulting path.
        for _, other in ipairs(findAllCollections(catalog, path, true)) do
            if other.localIdentifier ~= id then error("Ambiguous collection path: " .. path) end
        end
        if newName then
            if newName ~= current:getName() and current:setName(newName) == false then
                error("Lightroom refused to rename collection: " .. original)
            end
        elseif (parent and parent.localIdentifier) ~= (destination and destination.localIdentifier) then
            if current:setParent(destination) == false then
                error("Lightroom refused to move collection: " .. original)
            end
        end
    end)

    local saved = findOneCollection(catalog, path)
    if saved.localIdentifier ~= id or collectionPath(saved) ~= path then
        error("Could not verify collection at " .. path .. " after changing " .. original)
    end
    if not sameRules(rules, saved:isSmartCollection() and saved:getSearchDescription())
        or not sameItems(members, memberIds(saved)) then
        error("Collection rules or membership changed at " .. path .. "; check the collection in Lightroom")
    end
    return { success = true, original_path = original, path = path }
end

function CollectionsHandler.renameCollection(args)
    local name = args.new_name
    if type(name) ~= "string" or name == "" or name:find(" / ", 1, true)
        or name:find("^[%s/]") or name:find("[%s/]$") then
        error("new_name must be a single collection name without leading or trailing spaces or slashes")
    end
    return changeCollection(args.collection_name, name)
end

function CollectionsHandler.moveCollection(args)
    if args.to_root == true and args.parent == nil then
        return changeCollection(args.collection_name, nil, {})
    end
    if args.to_root ~= nil or type(args.parent) ~= "string" then
        error("Specify an existing parent collection set path or to_root: true")
    end
    return changeCollection(args.collection_name, nil, splitSetPath(args.parent))
end

-- Deletes a collection set. A set that holds collections or other sets is
-- refused unless delete_contents is true; then every collection and set inside
-- it is deleted first, explicitly, rather than relying on what Lightroom does
-- with the children of a deleted set. Photos stay in the catalog.
function CollectionsHandler.deleteCollectionSet(args)
    args = args or {}
    if type(args.collection_set) ~= "string" or args.collection_set:match("^%s*$") then
        error("collection_set is required")
    end
    if args.delete_contents ~= nil and type(args.delete_contents) ~= "boolean" then
        error("delete_contents must be a boolean")
    end
    local deleteContents = args.delete_contents == true
    local names = splitSetPath(args.collection_set, "collection_set")

    local catalog = LrApplication.activeCatalog()
    local path, planned, plannedSets, collectionPaths, setPaths

    catalog:withReadAccessDo(function()
        local set
        set, path = lookupSet(catalog, names)
        if not set then error("Collection set not found: " .. args.collection_set) end
        local collections, sets
        collections, sets, collectionPaths, setPaths = contentsOf(set, path)
        planned, plannedSets = #collections, #sets
    end)

    if (planned > 0 or plannedSets > 0) and not deleteContents then
        error(string.format(
            "Collection set '%s' contains %d collections and %d collection sets; "
                .. "pass delete_contents: true to delete them too (photos stay in the catalog)",
            path, planned, plannedSets))
    end

    catalog:withWriteAccessDo("Delete Collection Set", function()
        local set = lookupSet(catalog, names)
        if not set then error("Collection set not found: " .. args.collection_set) end
        local collections, sets, nowPaths, nowSetPaths = contentsOf(set, path)
        -- Checked inside the gate that deletes: what was refused or listed
        -- above must still be what goes, so the reported paths are true.
        if not sameItems(nowPaths, collectionPaths) or not sameItems(nowSetPaths, setPaths) then
            error("Collection set '" .. path .. "' changed while deleting; nothing was deleted")
        end
        for _, collection in ipairs(collections) do collection:delete() end
        for _, child in ipairs(sets) do child:delete() end
        set:delete()
    end)

    local remaining
    catalog:withReadAccessDo(function()
        remaining = lookupSet(catalog, names)
    end)
    if remaining then
        if planned > 0 or plannedSets > 0 then
            error(string.format("Lightroom did not delete collection set '%s', but its contents were deleted: "
                .. "%d collections (%s) and %d collection sets", path, planned,
                table.concat(collectionPaths, ", "), plannedSets), 0)
        end
        error("Lightroom did not delete collection set '" .. path .. "'", 0)
    end

    Log.info(string.format("Deleted collection set: %s (%d collections, %d sets inside)",
        path, planned, plannedSets))

    return {
        success = true,
        path = path,
        deleted_collections = collectionPaths,
        deleted_sets = plannedSets,
        message = "Photos stay in the catalog.",
    }
end

return CollectionsHandler
