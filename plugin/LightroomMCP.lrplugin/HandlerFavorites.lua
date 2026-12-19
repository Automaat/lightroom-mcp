local LrApplication = import 'LrApplication'
local FavoriteNames = require 'FavoriteNames'
local Folders = require 'HandlerFolders'
local Search = require 'HandlerSearch'
local PhotoExtensions = require 'PhotoExtensions'
local PhotoLookup = require 'PhotoLookup'
local PhotoSummary = require 'PhotoSummary'

local Favorites = {}
local previews = {}

local function checkCatalog(catalog, id)
    if type(id) ~= "string" or PhotoSummary.catalogId(catalog):lower() ~= id:lower() then
        error("Saved catalog_id does not match the open catalog", 0)
    end
end

local function stem(name)
    local base, extension = name:match("^(.+)%.([%a%d]+)$")
    if PhotoExtensions.importable[extension] then return base end
    return name
end

-- Compare both possible readings of a dotted favorite (the gallery can
-- omit or substitute an extension). Never break a tie using row order.
local function manifestMatches(args, rows)
    local proofs, uuids, uncertain = {}, {}, false
    for _, item in ipairs(args.manifest or {}) do
        if item.status == "exported" then
            local file = type(item.path) == "string" and item.path:match("([^/\\]+)$")
            if not file or type(item.uuid) ~= "string" then error("Invalid exported proof", 0) end
            proofs[#proofs + 1] = stem(Folders.nameKey(file))
            uuids[#uuids + 1] = item.uuid
        elseif item.status == "uncertain" then
            -- An uncertain rendition has no trusted name to exclude.
            uncertain = true
        end
    end
    if #proofs > 0 then
        local photos = Search.resolvePhotoUuids({ catalog_id = args.catalog_id, uuids = uuids }).photos
        for _, row in ipairs(rows) do
            local key = Folders.nameKey(row.filename)
            local base = stem(key)
            local match
            for i, proof in ipairs(proofs) do
                if proof == key or proof == base then
                    if match and match.uuid ~= photos[i].uuid then
                        row.status = "ambiguous"
                        break
                    end
                    match = photos[i]
                end
            end
            if match then
                row.source = "manifest"
                if not row.status then
                    row.status = match.missing and "missing" or "matched"
                    row.id, row.uuid, row.isVirtualCopy = match.id, match.uuid, match.isVirtualCopy
                end
            end
        end
    end
    return uncertain
end

local function folderMatches(catalog, args, rows)
    local names = {}
    for _, row in ipairs(rows) do
        if not row.status then names[#names + 1] = row.filename end
    end
    if #names == 0 then return end
    local result, unique = Folders.resolveNames({
        file_names = names, folder_path = args.folder_path, include_virtual_copies = true,
    })
    local photos = {}
    for _, photo in pairs(unique) do photos[#photos + 1] = photo end
    local raw = #photos > 0 and catalog:batchGetRawMetadata(photos, { "uuid", "isVirtualCopy" }) or {}
    for _, row in ipairs(rows) do
        if not row.status then
            row.source = "folder"
            local photo = unique[row.filename]
            local values = raw[photo]
            if values and values.uuid then
                row.status, row.id, row.uuid = "matched", photo.localIdentifier, values.uuid
                row.isVirtualCopy = values.isVirtualCopy == true
            elseif (result.ambiguous or {})[row.filename] then
                row.status = "ambiguous"
            end
        end
    end
end

function Favorites.preview(args)
    local catalog = LrApplication.activeCatalog()
    checkCatalog(catalog, args.catalog_id)
    if type(args.name) ~= "string" or args.name:match("^%s*$") or args.name:find("[/%c]") then
        error("Supply one new top-level collection name", 0)
    end
    if not args.manifest and not args.folder_path then error("Supply a manifest or folder_path", 0) end
    local rows, ids, byId = {}, {}, {}
    for i, name in ipairs(FavoriteNames.parse(args.filenames, args.filename_column)) do
        rows[i] = { filename = name }
    end
    local uncertain = manifestMatches(args, rows)
    if args.folder_path and not uncertain then folderMatches(catalog, args, rows) end
    for _, row in ipairs(rows) do
        row.status = row.status or (uncertain and "uncertain" or "missing")
        if row.id and not byId[row.id] then
            ids[#ids + 1] = row.id
            byId[row.id] = row.uuid
        end
    end
    local result = { name = args.name, catalog_id = args.catalog_id, rows = rows, photo_ids = ids }
    if #ids > 0 then
        result.preview_id = import('LrUUID').generateUUID()
        previews[#previews + 1] = {
            id = result.preview_id, catalogId = args.catalog_id, name = args.name, byId = byId,
        }
        if #previews > 8 then table.remove(previews, 1) end
    end
    return result
end

local function takePreview(args)
    for i, plan in ipairs(previews) do
        if plan.id == args.preview_id then
            if plan.name ~= args.name or plan.catalogId ~= args.catalog_id then
                error("Collection name and catalog must match the preview", 0)
            end
            local ids = args.approved_photo_ids
            if type(ids) ~= "table" or #ids == 0 then error("Approve at least one photo ID", 0) end
            local seen = {}
            for _, id in ipairs(ids) do
                if seen[id] or not plan.byId[id] then error("Approve only unique previewed photo IDs", 0) end
                seen[id] = true
            end
            -- Consume before any yielding SDK query, including on a failed write.
            return table.remove(previews, i)
        end
    end
    error("Unknown or expired preview_id. Preview favorites again.", 0)
end

function Favorites.create(args)
    local plan = takePreview(args)
    local catalog = LrApplication.activeCatalog()
    checkCatalog(catalog, plan.catalogId)
    local photos = {}
    for i, entry in ipairs(PhotoLookup.resolveManyForWrite(catalog, args.approved_photo_ids)) do
        if not entry.photo then error("Approved photo is missing. Preview favorites again.", 0) end
        photos[i] = entry.photo
    end
    local raw = catalog:batchGetRawMetadata(photos, { "uuid" })
    for _, photo in ipairs(photos) do
        if (raw[photo] or {}).uuid ~= plan.byId[photo.localIdentifier] then
            error("Approved photo changed. Preview favorites again.", 0)
        end
    end
    catalog:withWriteAccessDo("Create Favorites Collection", function()
        checkCatalog(LrApplication.activeCatalog(), plan.catalogId)
        local created = catalog:createCollection(plan.name, nil, false)
        if not created then error("Cannot create new collection: " .. plan.name, 0) end
        created:addPhotos(photos)
    end)
    return { path = plan.name, added = #photos, photo_ids = args.approved_photo_ids }
end

return Favorites
