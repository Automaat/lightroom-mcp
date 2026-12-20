local LrApplication = import 'LrApplication'
local LrApplicationView = import 'LrApplicationView'
local LrFileUtils = import 'LrFileUtils'
local LrSelection = import 'LrSelection'
local LrStringUtils = import 'LrStringUtils'
local LrTasks = import 'LrTasks'
local LrUUID = import 'LrUUID'

local BatchReceipt = require 'BatchReceipt'
local CheckedDevelop = require 'CheckedDevelop'
local Copies = require 'HandlerVirtualCopies'
local Develop = require 'HandlerDevelop'
local DevelopSession = require 'DevelopSession'
local Log = require 'Log'
local MaskState = require 'MaskState'
local PhotoLookup = require 'PhotoLookup'
local PhotoSummary = require 'PhotoSummary'

local Handler = {}

local function plan(args)
    if args.reference == true and args.variants == nil then return { { label = "Baseline" } } end
    if type(args.variants) ~= "table" or #args.variants < 1 or #args.variants > 4 then
        error("Supply 1 to 4 variants", 0)
    end
    local tiles = { { label = "Baseline" } }
    local labels = { baseline = true }
    for _, variant in ipairs(args.variants) do
        local label = type(variant) == "table" and variant.label
        local key = type(label) == "string" and label:match("^%s*(.-)%s*$"):lower()
        if not key or key == "" or labels[key] then error("Expected unique variant labels", 0) end
        labels[key] = true
        tiles[#tiles + 1] = { label = label, settings = Develop.validatedSettings(variant.settings) }
    end
    return tiles
end

local function read(catalog, catalogId, photo, row)
    local settings, revision
    catalog:withReadAccessDo(function()
        settings, revision = CheckedDevelop.current(catalogId, photo, row)
    end)
    if not revision then error("Develop edit still pending", 0) end
    if MaskState.summarize(settings).state ~= "none" then error("Cannot compare photos with AI masks", 0) end
    return settings, revision
end

local function selectOne(catalog, photo)
    if not Copies.select(catalog, photo, { photo }) then
        catalog:setActiveSources({ catalog.kAllPhotos })
        if not Copies.select(catalog, photo, { photo }) then error("Cannot select comparison photo", 0) end
    end
end

local function restore(catalog, view)
    if PhotoSummary.catalogId(LrApplication.activeCatalog()) ~= view.catalog_id then
        error("Catalog changed before view restoration", 0)
    end
    if not Copies.samePhotos(catalog:getActiveSources(), view.sources) then
        catalog:setActiveSources(view.sources)
    end
    if LrApplicationView.getCurrentModuleName() ~= view.module then
        LrApplicationView.switchToModule(view.module)
    end
    if not Copies.select(catalog, view.active, view.selection)
        or not Copies.samePhotos(catalog:getActiveSources(), view.sources)
        or LrApplicationView.getCurrentModuleName() ~= view.module then
        error("Could not restore the original module, sources and selection", 0)
    end
end

-- Keep the Library view mode intact. Remove only one verified, newly returned
-- copy at a time, never a set inferred from names, paths or catalog diffs.
local function assertOwned(job, copy, record)
    if PhotoSummary.catalogId(LrApplication.activeCatalog()) ~= job.catalog_id
        or not record.uuid or copy:getRawMetadata("uuid") ~= record.uuid
        or not copy:getRawMetadata("isVirtualCopy")
        or copy:getRawMetadata("masterPhoto") ~= job.master
        or job.existing[record.copy_id] then
        error("Cannot verify temporary virtual copy ownership", 0)
    end
end

local function remove(job, copy, record)
    assertOwned(job, copy, record)
    local catalog = job.catalog
    selectOne(catalog, copy)
    local targets = catalog:getTargetPhotos()
    assertOwned(job, copy, record)
    if #targets ~= 1 or targets[1] ~= copy or catalog:getTargetPhoto() ~= copy then
        error("Selection changed before cleanup", 0)
    end
    LrSelection.removeFromCatalog()
    if not DevelopSession.waitFor(function()
        local raw = catalog:batchGetRawMetadata({ copy }, { "uuid" })
        return not (raw[copy] or {}).uuid
    end, 10) then error("Removal could not be verified", 0) end
    record.removed = true
end

local function checkSource(job)
    local settings, revision = read(job.catalog, job.catalog_id, job.source, job.result)
    if job.result.revision and revision ~= job.result.revision then error("Source edit changed", 0) end
    job.result.revision = revision
    return settings
end

local function render(job, copy, record, tile)
    job.checkCancel()
    assertOwned(job, copy, record)
    local inherited, before = read(job.catalog, job.catalog_id, copy, record)
    if BatchReceipt.fingerprint(inherited) ~= job.baselineHash then
        error("Virtual copy did not inherit the source edit", 0)
    end
    local settings = {}
    if tile.settings then
        local edit = CheckedDevelop.run(job.catalog, {
            { photo = copy, settings = tile.settings, expected = before },
        }, {}, {}, job.context)
        job.checkCancel()
        local row = edit.results[1]
        if not edit.success then error(row.reason or "Could not verify variant settings", 0) end
        for key, field in pairs(row.settings) do settings[key] = field.saved end
        before = row.revision
    end
    assertOwned(job, copy, record)
    local _, revision = read(job.catalog, job.catalog_id, copy, record)
    if revision ~= before then error("Temporary edit changed before export", 0) end
    job.checkCancel()
    local jpeg = require('HandlerExport').renderJpeg(copy, 512, record)
    if #jpeg > 1024 * 1024 then error("Comparison JPEG exceeds 1 MiB", 0) end
    local _, after = read(job.catalog, job.catalog_id, copy, record)
    if after ~= revision then error("Temporary edit changed during export", 0) end
    return {
        requested_id = tile.label, label = tile.label, settings = tile.settings and settings or nil,
        photo_id = job.result.photo_id, revision = job.result.revision,
        copy_id = record.copy_id, copy_uuid = record.uuid,
        rendered_by = "export", freshness = "at_render",
        image = { mime_type = "image/jpeg", data = LrStringUtils.encodeBase64(jpeg) },
    }
end

local function compareTile(job, tile, index)
    local catalog = job.catalog
    selectOne(catalog, job.source)
    checkSource(job)
    job.checkCancel()
    local targets = catalog:getTargetPhotos()
    if #targets ~= 1 or targets[1] ~= job.source or catalog:getTargetPhoto() ~= job.source then
        error("Selection changed before virtual copy creation", 0)
    end
    local record = { name = job.prefix .. " " .. index, removed = false }
    job.result.cleanup[index] = record
    local created = catalog:createVirtualCopies(record.name) or {}
    record.returned_ids = {}
    for _, photo in ipairs(created) do
        table.insert(record.returned_ids, tostring(photo.localIdentifier))
    end
    if #created ~= 1 then error("Expected one virtual copy. Check the returned IDs.", 0) end
    local copy = created[1]
    record.copy_id = record.returned_ids[1]
    record.uuid = copy:getRawMetadata("uuid")
    local ok, preview = LrTasks.pcall(render, job, copy, record, tile)
    local removed, reason = LrTasks.pcall(remove, job, copy, record)
    if not removed then record.error = tostring(reason) end
    if not ok then error(preview, 0) end
    if not removed or record.render_folder then error("Temporary cleanup failed", 0) end
    job.result.previews[index] = preview
end

function Handler.compare(args, context)
    local tiles = plan(args)
    local catalog = LrApplication.activeCatalog()
    if type(catalog.createVirtualCopies) ~= "function" or type(LrSelection.removeFromCatalog) ~= "function" then
        error("compare_edits needs Lightroom Classic 14.3 or later", 0)
    end
    if not args.photo_id then error("photo_id is required", 0) end
    local source = PhotoLookup.resolveOneForWrite(catalog, args.photo_id)
    if not source then error("Source photo not found", 0) end
    if source:getRawMetadata("fileFormat") == "VIDEO" then error("Cannot compare videos", 0) end
    local path = source:getRawMetadata("path")
    if not path or LrFileUtils.exists(path) ~= "file" then error("Original file unavailable", 0) end
    return DevelopSession.run("compare_edits", catalog, false, function()
        local result = {
            catalog_id = PhotoSummary.catalogId(catalog), photo_id = source.localIdentifier,
            requested_photo_id = args.photo_id,
            history = "Each export and edit is recorded on its temporary virtual copy."
                .. " Lightroom Undo is shared. Check for restored comparison copies after Undo.",
            cleanup = {}, previews = {}, complete = false,
        }
        local master = source:getRawMetadata("masterPhoto") or source
        local job = {
            source = source, master = master, catalog = catalog, catalog_id = result.catalog_id,
            result = result, prefix = "MCP comparison " .. LrUUID.generateUUID(),
            existing = { [tostring(source.localIdentifier)] = true, [tostring(master.localIdentifier)] = true },
            checkCancel = function()
                if context and context:isCanceled() then error("Comparison cancelled", 0) end
            end,
            context = context and { isCanceled = function() return context:isCanceled() end, report = function() end },
        }
        for _, photo in ipairs(master:getRawMetadata("virtualCopies") or {}) do
            job.existing[tostring(photo.localIdentifier)] = true
        end
        local baseline = checkSource(job)
        job.baselineHash = BatchReceipt.fingerprint(baseline)
        result.baseline_settings = {}
        if args.reference == true then
            result.baseline_settings.Exposure2012 = baseline.Exposure2012
            result.baseline_settings.Saturation = baseline.Saturation
        end
        for _, tile in ipairs(tiles) do
            for key in pairs(tile.settings or {}) do result.baseline_settings[key] = baseline[key] end
        end
        local active = catalog:getTargetPhoto()
        local view = { catalog_id = result.catalog_id, active = active, selection = active and catalog:getTargetPhotos() or {},
            sources = catalog:getActiveSources(), module = LrApplicationView.getCurrentModuleName() }
        local ok, reason = LrTasks.pcall(function()
            for index, tile in ipairs(tiles) do
                job.checkCancel()
                if context then context:report(index - 1, #tiles, tile.label) end
                compareTile(job, tile, index)
            end
            checkSource(job)
            job.checkCancel()
        end)
        local restored, failure = LrTasks.pcall(restore, catalog, view)
        result.view_restored = restored
        if not restored then result.view_error = tostring(failure) end
        result.cancelled = context and context:isCanceled() or false
        if not ok then result.error = tostring(reason) end
        result.complete = ok and restored and not result.cancelled
        local last = result.cleanup[#result.cleanup]
        if result.cancelled then
            Log.info("compare_edits cancelled after " .. #result.cleanup .. " of " .. #tiles .. " copies")
        end
        if last and (not last.removed or last.render_folder) then
            Log.warn("compare_edits: check " .. last.name .. " (IDs "
                .. table.concat(last.returned_ids or {}, ", ") .. "), render folder " .. tostring(last.render_folder))
        end
        return result
    end)
end

return Handler
