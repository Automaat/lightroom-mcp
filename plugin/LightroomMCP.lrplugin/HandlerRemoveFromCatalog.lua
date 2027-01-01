local LrApplication = import 'LrApplication'
local LrApplicationView = import 'LrApplicationView'
local LrSelection = import 'LrSelection'
local LrTasks = import 'LrTasks'

local DevelopSession = require 'DevelopSession'
local Log = require 'Log'
local PhotoLookup = require 'PhotoLookup'
local PhotoSources = require 'PhotoSources'

local Handler = {}

-- Lightroom drops a selection set while a huge source such as All Photographs is
-- still loading, so the call is repeated until it sticks (#462).
local SELECT_TIMEOUT_SECONDS = 30
local RESELECT_SECONDS = 2

local function sameSelection(catalog, photos)
    if catalog:getTargetPhoto() ~= photos[1] then return false end
    local expected = {}
    for _, photo in ipairs(photos) do expected[photo] = true end
    local actual = catalog:getTargetPhotos() or {}
    if #actual ~= #photos then return false end
    for _, photo in ipairs(actual) do
        if not expected[photo] then return false end
        expected[photo] = nil
    end
    return next(expected) == nil
end

local function selectExactly(catalog, photos)
    return DevelopSession.retryUntil(
        function() return sameSelection(catalog, photos) end,
        function() catalog:setSelectedPhotos(photos[1], photos) end,
        SELECT_TIMEOUT_SECONDS, RESELECT_SECONDS)
end

local function surviving(catalog, photos)
    local raw = catalog:batchGetRawMetadata(photos, { 'uuid' }) or {}
    local result = {}
    for _, photo in ipairs(photos) do
        if (raw[photo] or {}).uuid then result[#result + 1] = photo end
    end
    return result
end

local function isPhotoId(id)
    return type(id) == "number" and id > 0 and id <= 9007199254740991 and id == math.floor(id)
end

-- Selection can take 30 seconds. Verify the same copies and masters again
-- before removal, even when the caller hasn't pinned a particular master.
local function checkCopies(catalog, photos, expectedMaster, before)
    local raw = catalog:batchGetRawMetadata(photos, { 'uuid', 'isVirtualCopy', 'masterPhoto' }) or {}
    for _, photo in ipairs(photos) do
        local info = raw[photo] or {}
        local masterId = info.masterPhoto and tonumber(info.masterPhoto.localIdentifier)
        local id = photo.localIdentifier
        if info.isVirtualCopy ~= true or not info.uuid or info.uuid == ""
            or not isPhotoId(masterId) or masterId == tonumber(id) then
            error("Cannot verify photo " .. id .. " is a virtual copy; nothing was removed")
        end
        if expectedMaster and masterId ~= expectedMaster then
            error("Virtual copy " .. id .. " does not belong to expected_master_id " .. expectedMaster
                .. "; nothing was removed")
        end
        if before and (info.uuid ~= before[photo].uuid or info.masterPhoto ~= before[photo].masterPhoto) then
            error("Virtual copy " .. id .. " or its master changed; nothing was removed")
        end
    end
    return raw
end

local function restore(catalog, view)
    local ok, result = LrTasks.pcall(function()
        catalog:setActiveSources(view.sources)
        local photos = surviving(catalog, view.selection)
        if #photos > 0 then
            local active = photos[1]
            for _, photo in ipairs(photos) do
                if photo == view.active then active = photo end
            end
            local ordered = { active }
            for _, photo in ipairs(photos) do
                if photo ~= active then ordered[#ordered + 1] = photo end
            end
            if not selectExactly(catalog, ordered) then
                error("Lightroom did not restore the surviving selection")
            end
        else
            LrSelection.selectNone()
            if not DevelopSession.waitFor(function() return catalog:getTargetPhoto() == nil end, 10) then
                error("Lightroom did not restore the empty selection")
            end
        end
    end)
    LrApplicationView.switchToModule(view.module)
    if not ok then error(result, 0) end
end

function Handler.removePhotos(args)
    args = args or {}
    if args.checked ~= nil then
        args = args.checked
        if type(args) ~= "table" or args.virtual_copies_only ~= true then
            error("Checked removal requires virtual_copies_only: true")
        end
    end
    if args.confirm ~= true then error("confirm must be true to remove photos from the catalog") end
    local copiesOnly, expectedMaster = args.virtual_copies_only, args.expected_master_id
    if copiesOnly ~= nil and type(copiesOnly) ~= "boolean" then error("virtual_copies_only must be boolean") end
    if expectedMaster ~= nil and (not copiesOnly or not isPhotoId(expectedMaster)) then
        error("expected_master_id requires a positive integer and virtual_copies_only: true")
    end
    local ids = args.photo_ids
    if type(ids) ~= "table" or #ids < 1 or #ids > 100 then
        error("photo_ids must contain between 1 and 100 IDs or paths")
    end
    local count = 0
    for key, id in pairs(ids) do
        if copiesOnly and not isPhotoId(id) then error("virtual_copies_only requires positive integer photo_ids") end
        count = count + 1
        if type(key) ~= "number" or key < 1 or key > #ids or key ~= math.floor(key)
            or not ((type(id) == "string" and id:find("%S"))
                or (type(id) == "number" and id == id and math.abs(id) < math.huge)) then
            error("photo_ids must be an array of IDs or paths")
        end
    end
    if count ~= #ids then error("photo_ids must be an array of IDs or paths") end
    if type(LrSelection.removeFromCatalog) ~= "function" then
        error("remove_photos_from_catalog needs Lightroom Classic 14.3 or later")
    end
    local catalog = LrApplication.activeCatalog()
    local catalogPath = copiesOnly and catalog:getPath()
    local photos, missing, seen, missingSeen = {}, {}, {}, {}
    local resolved = PhotoLookup.resolveManyForWrite(catalog, ids)
    for _, entry in ipairs(resolved) do
        if copiesOnly and (not entry.photo or tonumber(entry.photo.localIdentifier) ~= entry.id) then
            error("Cannot resolve photo " .. entry.id .. "; nothing was removed")
        end
        if entry.photo then
            if not seen[entry.photo] then
                photos[#photos + 1] = entry.photo
                seen[entry.photo] = true
            end
        elseif not missingSeen[tostring(entry.id)] then
            missing[#missing + 1] = tostring(entry.id)
            missingSeen[tostring(entry.id)] = true
        end
    end
    if #photos == 0 then error("No photos matched photo_ids") end
    local copies
    catalog:withReadAccessDo(function()
        if copiesOnly then
            copies = checkCopies(catalog, photos, expectedMaster)
            return
        end
        local raw = catalog:batchGetRawMetadata(photos, { 'virtualCopies', 'masterPhoto' }) or {}
        for _, entry in ipairs(resolved) do
            local info = entry.photo and raw[entry.photo] or {}
            if entry.photo and tonumber(entry.id) == nil then
                PhotoLookup.requireUniquePath(entry.id, entry.photo, info.masterPhoto or entry.photo,
                    info.virtualCopies or {})
            end
        end
        for _, photo in ipairs(photos) do
            for _, copy in ipairs((raw[photo] or {}).virtualCopies or {}) do
                if not seen[copy] then
                    error("Include every virtual copy when removing its master from the catalog")
                end
            end
        end
    end)
    return DevelopSession.run("remove_photos_from_catalog", catalog, false, function()
        local active = catalog:getTargetPhoto()
        local view = {
            module = LrApplicationView.getCurrentModuleName(),
            sources = catalog:getActiveSources(),
            active = active,
            selection = active and catalog:getTargetPhotos() or {},
        }
        local ok, result = LrTasks.pcall(function()
            LrApplicationView.switchToModule("library")
            LrApplicationView.gridView()
            local sources = PhotoSources.foldersOrAll(catalog, photos)
            Log.info(string.format("remove_photos_from_catalog: selecting %d photo(s) in %s", #photos,
                sources[1] == catalog.kAllPhotos and "All Photographs" or (#sources .. " folder(s)")))
            catalog:setActiveSources(sources)
            if not selectExactly(catalog, photos) then
                error("Lightroom did not select exactly the requested photos; nothing was removed")
            end
            if copiesOnly then
                catalog:withReadAccessDo(function() checkCopies(catalog, photos, expectedMaster, copies) end)
            end
            if LrApplicationView.getCurrentModuleName() ~= "library" or not sameSelection(catalog, photos) then
                error("The selection changed; nothing was removed")
            end
            if copiesOnly and LrApplication.activeCatalog():getPath() ~= catalogPath then
                error("The catalog changed; nothing was removed")
            end
            LrSelection.removeFromCatalog()
            if not DevelopSession.waitFor(function() return #surviving(catalog, photos) == 0 end, 10) then
                error("Lightroom did not remove every requested photo; check the catalog before retrying")
            end
            return { success = true, removed = #photos, missing = missing,
                virtual_copies_only = copiesOnly or nil, expected_master_id = expectedMaster }
        end)
        local restored, restoreError = LrTasks.pcall(restore, catalog, view)
        if not restored then
            error((ok and "Photos removed" or tostring(result))
                .. "; could not restore selection: " .. tostring(restoreError))
        end
        if not ok then error(result, 0) end
        return result
    end)
end

return Handler
