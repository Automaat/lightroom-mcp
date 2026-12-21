local LrApplication = import 'LrApplication'
local PathForms = require 'PathForms'
local PhotoSummary = require 'PhotoSummary'
local PhotoLookup = require 'PhotoLookup'

local FoldersHandler = {}

local function pageBounds(args)
    return math.max(0, math.floor(tonumber(args.limit) or 100)),
        math.max(0, math.floor(tonumber(args.offset) or 0))
end

local function foldersInTreeOrder(catalog)
    local all = {}
    local paths = {}
    local function visit(folder)
        local path = folder:getPath()
        if paths[path] then
            error("Duplicate folder path in catalog: " .. path)
        end
        paths[path] = true
        table.insert(all, { folder = folder, path = path, name = folder:getName() })
        for _, child in ipairs(folder:getChildren() or {}) do
            visit(child)
        end
    end
    for _, folder in ipairs(catalog:getFolders() or {}) do
        visit(folder)
    end
    if #all == 0 and #(catalog:getAllPhotos() or {}) > 0 then
        error("Catalog has photos but returned no root folders")
    end
    return all
end

function FoldersHandler.listFolders(args)
    args = args or {}
    local limit, offset = pageBounds(args)
    local all = foldersInTreeOrder(LrApplication.activeCatalog())
    local folders = {}
    for i = offset + 1, math.min(offset + limit, #all) do
        local entry = all[i]
        table.insert(folders, {
            path = entry.path,
            name = entry.name,
            photo_count = #(entry.folder:getPhotos(false) or {}),
        })
    end
    return { count = #all, folders = folders, has_more = offset + #folders < #all }
end

local function findFolder(catalog, folderPath)
    local target
    for _, entry in ipairs(foldersInTreeOrder(catalog)) do
        if PathForms.same(entry.path, folderPath) then target = entry.folder end
    end
    if not target then error("Folder not found: " .. folderPath) end
    return target
end

function FoldersHandler.getFolderPhotos(args)
    args = args or {}
    if type(args.folder_path) ~= "string" or args.folder_path == "" then
        error("folder_path is required")
    end
    local catalog = LrApplication.activeCatalog()
    local target = findFolder(catalog, args.folder_path)
    local photos = target:getPhotos(args.include_subfolders == true) or {}
    local limit, offset = pageBounds(args)
    local results = PhotoSummary.page(catalog, photos, offset + 1, math.min(offset + limit, #photos), true)
    return { count = #photos, photos = results, has_more = offset + #results < #photos }
end

local MAX_RESOLVE_NAMES = 5000

-- Lightroom keeps a macOS file name in NFD, a typed one is usually NFC.
-- Decomposing first also folds the case of accented Latin letters, whose base
-- letter is then ASCII; string.lower would depend on the C locale.
local function nameKey(name)
    if not PathForms.isAscii(name) then name = PathForms.toNfd(name) end
    return (name:gsub("[A-Z]", function(letter) return string.char(letter:byte() + 32) end))
end
FoldersHandler.nameKey = nameKey

-- Maps file names to photo ids in one pass over the catalog or a folder,
-- instead of one search_photos call per name. Matching ignores ASCII case
-- and Unicode normalization. Virtual copies share their master's file name,
-- so they are left out unless asked for.
function FoldersHandler.resolveNames(args)
    args = args or {}
    local names = args.file_names
    if type(names) ~= "table" or #names == 0 or #names > MAX_RESOLVE_NAMES then
        error(string.format("file_names must be an array of 1 to %d file names", MAX_RESOLVE_NAMES))
    end
    local wanted = {}
    for _, name in ipairs(names) do
        if type(name) ~= "string" or name == "" then
            error("file_names must hold non-empty strings")
        end
        wanted[nameKey(name)] = {}
    end
    if args.folder_path ~= nil and (type(args.folder_path) ~= "string" or args.folder_path == "") then
        error("folder_path must be a non-empty string when given")
    end

    local catalog = LrApplication.activeCatalog()
    local photos
    if args.folder_path then
        photos = findFolder(catalog, args.folder_path):getPhotos(args.include_subfolders == true) or {}
    else
        photos = catalog:getAllPhotos() or {}
    end

    local formatted = catalog:batchGetFormattedMetadata(photos, { 'fileName' }) or {}
    local matched = {}
    for _, photo in ipairs(photos) do
        local fileName = (formatted[photo] or {}).fileName
        local hits = type(fileName) == "string" and wanted[nameKey(fileName)]
        if hits then
            hits[#hits + 1] = photo
            matched[#matched + 1] = photo
        end
    end
    local virtual = {}
    if args.include_virtual_copies ~= true and #matched > 0 then
        virtual = catalog:batchGetRawMetadata(matched, { 'isVirtualCopy' }) or {}
    end

    local resolved, ambiguous, missing, done, unique = {}, {}, {}, {}, {}
    local anyResolved, anyAmbiguous = false, false
    for _, name in ipairs(names) do
        if not done[name] then
            done[name] = true
            local ids = {}
            local candidate
            for _, photo in ipairs(wanted[nameKey(name)]) do
                if (virtual[photo] or {}).isVirtualCopy ~= true then
                    ids[#ids + 1] = photo.localIdentifier
                    candidate = photo
                end
            end
            if #ids == 1 then
                resolved[name] = ids[1]
                unique[name] = candidate
                anyResolved = true
            elseif #ids > 1 then
                ambiguous[name] = ids
                anyAmbiguous = true
            else
                missing[#missing + 1] = name
            end
        end
    end
    -- JSON:encode writes an empty table as [], so an empty map is left out.
    return {
        resolved = anyResolved and resolved or nil,
        ambiguous = anyAmbiguous and ambiguous or nil,
        missing = missing,
    }, unique
end

function FoldersHandler.resolvePhotoIds(args)
    local result = FoldersHandler.resolveNames(args)
    return result
end

-- An empty lookup checks the active catalog before the client sends a query.
function FoldersHandler.matchOriginals(args)
    local catalog = LrApplication.activeCatalog()
    local catalogId = PhotoSummary.catalogId(catalog)
    if args.catalog_id ~= catalogId then error("Catalog changed", 0) end
    local rows = {}
    for i, path in ipairs(args.paths) do
        local photo = PhotoLookup.findByPath(catalog, path)
        local row = { status = "missing" }
        if photo and PathForms.same(photo:getRawMetadata("path"), path) then
            local master = photo:getRawMetadata("masterPhoto") or photo
            local ids = PhotoLookup.pathCandidates(photo, master, master:getRawMetadata("virtualCopies") or {})
            row.original = require('HandlerSmartPreviews').originalState(photo:getRawMetadata("path"))
            if #ids > 1 then
                row.status = "ambiguous"
                row.candidate_ids = ids
            else
                row.status = "matched"
                row.photo_id = master.localIdentifier
            end
        end
        rows[i] = row
    end
    return { catalog_id = catalogId, rows = rows }
end

return FoldersHandler
