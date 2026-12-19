local LrApplication = import 'LrApplication'
local LrDate = import 'LrDate'
local LrStringUtils = import 'LrStringUtils'
local LrTasks = import 'LrTasks'

local MaskState = require 'MaskState'
local PathForms = require 'PathForms'
local PhotoSummary = require 'PhotoSummary'
local Publish = require 'HandlerPublish'
local Previews = require 'HandlerSmartPreviews'

local HandlerAudit = {}
local MAX_NAMES, MAX_MEMBERS, MAX_NODES = 100000, 100000, 1000
local INDEX_SECONDS, PAGE_SECONDS, TTL = 6, 10, 600
-- Multiple MCP clients share one plug-in. Keep the four most recently used scans.
local MAX_SCANS = 4
local scans = {}

local function remember(scan)
    for i, cached in ipairs(scans) do
        if cached == scan then
            table.remove(scans, i)
            break
        end
    end
    scan.expires = LrDate.currentTime() + TTL
    table.insert(scans, scan)
    if #scans > MAX_SCANS then table.remove(scans, 1) end
end

local function canceled(context)
    return context and context:isCanceled() or false
end

-- Keep only counts for repeated names. Never put a filename or provider string on the wire.
local function indexNames(catalog, scan, context)
    local names, coverage = {}, scan.coverage.filenames
    local deadline = LrDate.currentTime() + INDEX_SECONDS
    local total = math.min(#scan.photos, MAX_NAMES)
    for start = 1, total, 500 do
        if canceled(context) or LrDate.currentTime() >= deadline then break end
        local batch = {}
        for i = start, math.min(start + 499, total) do batch[#batch + 1] = scan.photos[i] end
        local ok, rows = LrTasks.pcall(function()
            return catalog:batchGetFormattedMetadata(batch, { 'fileName' })
        end)
        for i, photo in ipairs(batch) do
            local row = ok and rows and rows[photo]
            local name = row and row.fileName
            if type(name) == "string" and name ~= "" then
                local key = LrStringUtils.lower(PathForms.toNfc(name))
                local group = names[key] or { count = 0, first = photo.localIdentifier }
                names[key] = group
                group.count = group.count + 1
                scan.groups[start + i - 1] = group
                coverage.checked = coverage.checked + 1
            end
        end
        LrTasks.yield()
    end
    coverage.complete = coverage.checked == #scan.photos
end

-- Walk only the local publish tree. A partial traversal can prove a match, never a negative.
local function indexPublished(catalog, scan, context)
    local coverage = scan.coverage.publish
    local deadline = LrDate.currentTime() + INDEX_SECONDS
    local function stop()
        return canceled(context) or LrDate.currentTime() >= deadline
    end
    local function visit(parent, depth)
        if depth > 32 or stop() or coverage.nodes >= MAX_NODES then return false end
        coverage.nodes = coverage.nodes + 1
        LrTasks.yield()
        for _, collection in ipairs(parent:getChildCollections()) do
            if stop() or coverage.nodes >= MAX_NODES then return false end
            coverage.nodes = coverage.nodes + 1
            local ok, members = LrTasks.pcall(function() return collection:getPublishedPhotos() end)
            if ok and type(members) == "table" then
                for i, member in ipairs(members) do
                    if i % 100 == 0 then LrTasks.yield() end
                    if coverage.checked >= MAX_MEMBERS or stop() then return false end
                    local row = Publish.describePhoto(member)
                    coverage.checked = coverage.checked + 1
                    if row.status == "edited" then
                        scan.edited[row.photo_id] = true
                    elseif row.status == "unavailable" then
                        coverage.unavailable = coverage.unavailable + 1
                    end
                end
            else
                coverage.unavailable = coverage.unavailable + 1
            end
        end
        for _, child in ipairs(parent:getChildCollectionSets()) do
            if not visit(child, depth + 1) then return false end
        end
        return true
    end
    local ok, complete = LrTasks.pcall(function()
        for _, service in ipairs(catalog:getPublishServices()) do
            if not visit(service, 1) then return false end
        end
        return true
    end)
    coverage.complete = ok and complete and coverage.unavailable == 0
end

local function snapshot(catalog, catalogId, args, context)
    local now = LrDate.currentTime()
    for i = #scans, 1, -1 do
        if now >= scans[i].expires then table.remove(scans, i) end
    end
    if args.scan_id then
        for _, scan in ipairs(scans) do
            if scan.id == args.scan_id and scan.catalogId == catalogId then return scan end
        end
        return nil
    end
    local scan = {
        id = import('LrUUID').generateUUID(), catalogId = catalogId, photos = catalog:getAllPhotos(),
        groups = {}, edited = {},
        coverage = {
            filenames = { checked = 0, limit = MAX_NAMES, complete = false },
            publish = { checked = 0, limit = MAX_MEMBERS, nodes = 0, node_limit = MAX_NODES,
                unavailable = 0, complete = false },
            seconds_per_index = INDEX_SECONDS, seconds_per_page = PAGE_SECONDS,
        },
    }
    indexNames(catalog, scan, context)
    if not canceled(context) then indexPublished(catalog, scan, context) end
    return scan
end

local function blank(value)
    return value == nil or (type(value) == "string" and not value:find("%S"))
end

local function describe(scan, index, raw, rights, alt)
    local photo = scan.photos[index]
    local id = photo.localIdentifier
    local evidence, unsupported = {}, {}
    local function unknown(check)
        unsupported[#unsupported + 1] = check
    end
    local group = scan.groups[index]
    if group and group.count > 1 then
        evidence.duplicate_filename = { count = group.count, first_id = group.first }
    elseif not scan.coverage.filenames.complete then
        unknown("duplicate_filename")
    end
    if scan.edited[id] then
        evidence.unpublished_edits = "edited_after_publication"
    elseif not scan.coverage.publish.complete then
        unknown("unpublished_edits")
    end
    if not rights then unknown("rights")
    elseif blank(rights.copyright) and blank(rights.rightsUsageTerms) then
        evidence.missing_rights = "no_notice_or_usage_terms"
    end
    if not alt then unknown("accessibility")
    elseif blank(alt.altTextAccessibility) then evidence.missing_accessibility = "no_alt_text" end
    if not raw or (raw.gps ~= nil and type(raw.gps) ~= "table") then unknown("gps")
    elseif type(raw.gps) == "table" and (raw.gps.latitude ~= nil or raw.gps.longitude ~= nil) then
        evidence.gps = "present"
    end

    local original = Previews.originalState(raw and raw.path)
    if original == "offline" then evidence.unavailable_original = "file_absent"
    elseif original ~= "online" then unknown("original") end
    if not raw or raw.fileFormat == "VIDEO" then
        unknown("smart_preview")
        unknown("pending_ai")
    else
        local preview = Previews.previewState(photo, raw.fileFormat)
        if preview == "absent" then evidence.missing_smart_preview = "absent"
        elseif preview ~= "present" then unknown("smart_preview") end
        local ok, state = LrTasks.pcall(function()
            return MaskState.summarize(photo:getDevelopSettings()).state
        end)
        if not ok or state == "unknown" then unknown("pending_ai")
        elseif state == "pending" or state == "failed" then evidence.pending_ai = state end
    end
    return evidence, unsupported
end

local function batch(catalog, photos, keys, formatted)
    local ok, rows = LrTasks.pcall(function()
        if formatted then return catalog:batchGetFormattedMetadata(photos, keys) end
        return catalog:batchGetRawMetadata(photos, keys)
    end)
    return ok and rows or {}
end

local function audit(args, context)
    local offset, limit = args.offset or 0, args.limit or 50
    if limit < 1 or limit > 100 or limit % 1 ~= 0 or offset < 0 or offset % 1 ~= 0 then
        error("Invalid audit page")
    end
    local catalog = LrApplication.activeCatalog()
    local catalogId = PhotoSummary.catalogId(catalog)
    local scan = snapshot(catalog, catalogId, args, context)
    if not scan then return nil end
    local result = {
        catalog_id = catalogId, total = #scan.photos, offset = offset, limit = limit, scanned = 0,
        coverage = scan.coverage, findings = {}, affected_ids = {}, unsupported = {},
    }
    local deadline = LrDate.currentTime() + PAGE_SECONDS
    local last = math.min(offset + limit, result.total)
    for start = offset + 1, last, 20 do
        if canceled(context) or LrDate.currentTime() >= deadline then break end
        local photos = {}
        for i = start, math.min(start + 19, last) do photos[#photos + 1] = scan.photos[i] end
        local raw = batch(catalog, photos, { "path", "fileFormat", "gps" })
        local rights = batch(catalog, photos, { "copyright", "rightsUsageTerms" }, true)
        local alt = batch(catalog, photos, { "altTextAccessibility" })
        for i, photo in ipairs(photos) do
            if canceled(context) or LrDate.currentTime() >= deadline then break end
            local evidence, unknown = describe(scan, start + i - 1, raw[photo], rights[photo], alt[photo])
            local id = photo.localIdentifier
            if next(evidence) then
                table.insert(result.findings, { photo_id = id, evidence = evidence })
                table.insert(result.affected_ids, id)
            end
            if #unknown > 0 then table.insert(result.unsupported, { photo_id = id, checks = unknown }) end
            result.scanned = result.scanned + 1
            if context then context:report(result.scanned, last - offset, "Auditing catalog") end
            LrTasks.yield()
        end
    end
    result.cancelled = canceled(context)
    result.has_more = offset + result.scanned < result.total
    if result.has_more then result.next_offset = offset + result.scanned end
    if not result.cancelled or args.scan_id then
        remember(scan)
        result.scan_id = scan.id
    end
    return result
end

function HandlerAudit.auditCatalog(args, context)
    -- SDK exceptions can carry original paths and publish details.
    local ok, result = LrTasks.pcall(audit, args or {}, context)
    if not ok then error("Catalog audit unavailable", 0) end
    if not result then error("Audit scan expired, evicted or catalog changed. Start a new scan.", 0) end
    return result
end

return HandlerAudit
