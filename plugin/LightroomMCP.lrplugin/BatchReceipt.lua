local LrApplication = import 'LrApplication'
local LrDigest = import 'LrDigest'
local LrTasks = import 'LrTasks'
local AIMaskData = require 'AIMaskData'
local CatalogWrite = require 'CatalogWrite'
local JSON = require 'JSON'
local PhotoSummary = require 'PhotoSummary'

local BatchReceipt = {}
local running = {}

local function refuse(reason)
    error(reason .. ". Check the original client, catalog, Develop History and snapshots before editing. "
        .. "Do not repeat the batch with a new key.", 0)
end

local function digest(value)
    local hash = LrDigest.SHA256.digest(value)
    if type(hash) ~= "string" or #hash ~= 64 then refuse("Fingerprint unavailable") end
    return hash
end

-- SDK tables have no iteration order. Preserve key types and double precision.
local function canonical(value)
    local kind = type(value)
    if kind == "string" then return #value .. ":" .. value end
    if kind == "number" then return "n" .. string.format("%.17g", value) .. ";" end
    if kind == "boolean" then return value and "t" or "f" end
    if kind ~= "table" then refuse("Unsupported Develop value") end
    local items = {}
    for key, child in pairs(value) do items[#items + 1] = canonical(key) .. canonical(child) end
    table.sort(items)
    return "{" .. table.concat(items) .. "}"
end

local function fingerprint(value)
    return digest(canonical(value))
end

BatchReceipt.fingerprint = fingerprint

-- One immutable plan and one small property per target. Save each transition
-- inside the catalog transaction that performs the corresponding SDK write.
local function save(catalog, field, record)
    local payload = JSON:encode(record)
    local raw = digest(field .. payload) .. payload
    catalog:setPropertyForPlugin(_PLUGIN, field, raw)
    return raw
end

local function loadRecord(field, raw)
    if type(raw) ~= "string" or digest(field .. raw:sub(65)) ~= raw:sub(1, 64) then
        refuse("Incomplete batch receipt")
    end
    return JSON:decode(raw:sub(65))
end

local function checkCatalog(catalog, id)
    if PhotoSummary.catalogId(catalog) ~= id or PhotoSummary.catalogId(LrApplication.activeCatalog()) ~= id then
        refuse("Catalog changed")
    end
end

local function uuid(photo)
    local value = photo and photo:getRawMetadata("uuid")
    if type(value) ~= "string" or value == "" then refuse("Photo unavailable") end
    return value
end

local function current(photo)
    local settings = photo:getDevelopSettings()
    if type(settings) ~= "table" then refuse("Develop settings unavailable") end
    return settings
end

local function overlay(base, changes)
    local result = {}
    for k, v in pairs(base) do result[k] = v end
    for k, v in pairs(changes) do result[k] = v end
    return result
end

-- A preset appends corrections. Only the new corrections have IDs that
-- cannot be predicted. Preserve existing mask identities and all edits.
local function deferredHash(row, before, expected, preset)
    local projected = overlay(before, expected)
    local added = expected.MaskGroupBasedCorrections
    if preset and type(added) == "table" and #added > 0 then
        local groups = overlay(before.MaskGroupBasedCorrections or {}, {})
        row.first_new = #groups + 1
        for _, group in ipairs(added) do groups[#groups + 1] = group end
        projected.MaskGroupBasedCorrections = groups
    end
    row.before_hash = row.hash
    return fingerprint(projected)
end

-- Wait outside the gates while the pre-edit image is still visible. Bind
-- the exact saved IDs before the next write, even on a restarted call.
local function settle(catalog, entry, api)
    local row = entry.row
    if not row.before_hash then return end
    for attempt = 1, 31 do
        local settings
        catalog:withReadAccessDo(function()
            if uuid(entry.photo) ~= row.uuid then refuse("Target UUID changed") end
            settings = current(entry.photo)
        end)
        local saved = fingerprint(settings)
        if row.first_new and settings.MaskGroupBasedCorrections then
            local groups = {}
            for i, group in ipairs(settings.MaskGroupBasedCorrections) do
                groups[i] = i < row.first_new and group or api.withoutVolatileIds(group)
            end
            settings = overlay(settings, { MaskGroupBasedCorrections = groups })
        end
        if fingerprint(settings) == row.hash then
            row.hash, row.before_hash, row.first_new = saved, nil, nil
            return
        end
        if saved ~= row.before_hash then refuse("Develop settings changed on photo " .. row.id) end
        if attempt < 31 then LrTasks.sleep(0.1) end
    end
    refuse("Develop settings not yet visible on photo " .. row.id .. ". Wait and retry resume_operation")
end

local function snapshotId(photo, name)
    local id
    for _, snapshot in ipairs(photo:getDevelopSnapshots() or {}) do
        if snapshot.name == name then
            if id or snapshot.snapshotID == nil then refuse("Ambiguous pre-edit snapshot") end
            id = tostring(snapshot.snapshotID)
        end
    end
    if not id then refuse("Missing pre-edit snapshot") end
    return id
end

local function validate(entry)
    local row = entry.row
    if uuid(entry.photo) ~= row.uuid then refuse("Target UUID changed") end
    if row.snapshot_name and snapshotId(entry.photo, row.snapshot_name) ~= row.snapshot_id then
        refuse("Pre-edit snapshot changed or its creation was interrupted")
    end
    local settings = current(entry.photo)
    if row.state == "checking" then settings = AIMaskData.withoutComputedData(settings) end
    if fingerprint(settings) ~= row.hash then refuse("Develop settings changed on photo " .. row.id) end
end

local function checkSource(plan, header)
    if plan.source and uuid(plan.source) ~= header.source_uuid then refuse("Source UUID changed") end
    local settings = plan.settings()
    if fingerprint(settings) ~= header.source_hash then refuse("Preset or copied settings changed") end
    return settings
end

local function start(catalog, field, args, request, api, owner)
    local plan = api.plan(args.batch_action, args)
    if plan.preset and not plan.selector.preset_uuid then refuse("Preset UUID unavailable") end
    local targets = api.resolve(args.batch_action == "apply_develop_preset" and args.photo_ids or args.target_ids)
    local header = {
        action = args.batch_action, catalog = args.catalog_id, owner = owner, request = request,
        selector = plan.selector, snapshot = args.pre_edit_snapshot == true, ids = {},
    }
    catalog:withReadAccessDo(function()
        local settings = plan.values or plan.settings()
        header.source_hash = fingerprint(settings)
        header.source_uuid = plan.source and uuid(plan.source)
        header.ai = AIMaskData.scan(settings).count
        local seen = {}
        for i, entry in ipairs(targets) do
            local identity = uuid(entry.photo)
            if seen[identity] or identity == header.source_uuid then refuse("Ambiguous batch target") end
            seen[identity] = true
            local id = tostring(entry.photo.localIdentifier)
            header.ids[i] = id
            entry.row = { id = id, uuid = identity, hash = fingerprint(current(entry.photo)), state = "untouched" }
        end
    end)
    CatalogWrite.write(catalog, "Prepare Develop Batch", function()
        checkCatalog(catalog, header.catalog)
        if catalog:getPropertyForPlugin(_PLUGIN, field) ~= nil
            or catalog:getPropertyForPlugin(_PLUGIN, field .. "_1") ~= nil then refuse("Batch already started") end
        for i, entry in ipairs(targets) do save(catalog, field .. "_" .. i, entry.row) end
        save(catalog, field, header)
    end)
end

local function resultOf(header, targets, cancelled)
    local result = {
        action = header.action, targets = {}, remaining_ids = {}, pending_ai_ids = {},
        ai_updated_ids = {}, ai_failed_ids = {}, failed = 0, cancelled = cancelled,
    }
    local count = 0
    for i, entry in ipairs(targets) do
        local row = entry.row
        local id = tonumber(row.id)
        result.targets[i] = { photo_id = id, uuid = row.uuid, state = row.state,
            snapshot_id = row.snapshot_id, snapshot_name = row.snapshot_name, failed_step = row.failed_step }
        if row.state == "untouched" then table.insert(result.remaining_ids, id) end
        if row.committed then count = count + 1 end
        if row.state == "failed" then
            result.failed = result.failed + 1
            if row.failed_step == "ai" then table.insert(result.ai_failed_ids, id) end
        elseif row.state == "ai_pending" then
            table.insert(result.pending_ai_ids, id)
        elseif row.state == "verified" and header.ai > 0 then
            table.insert(result.ai_updated_ids, id)
        end
    end
    result[header.action == "apply_develop_preset" and "applied" or "copied"] = count
    result.ai_updated = #result.ai_updated_ids
    result.complete = count == #targets and result.failed == 0 and #result.pending_ai_ids == 0
    result.success = result.complete
    if result.failed > 0 then
        result.message = "Inspect failed targets in Develop History and AI Edit Status. Never reapply a committed preset."
    elseif not result.complete then
        result.message = "Continue with resume_operation in this catalog using the original idempotency_key."
    end
    return result
end

local function execute(catalog, field, args, context, api)
    checkCatalog(catalog, args.catalog_id)
    local owner = digest(args.idempotency_key)
    local request = args.batch_action and fingerprint(args)
    local raw = catalog:getPropertyForPlugin(_PLUGIN, field)
    if raw == nil then
        if not request then refuse("Unknown batch receipt") end
        start(catalog, field, args, request, api, owner)
        raw = catalog:getPropertyForPlugin(_PLUGIN, field)
    end
    local header = loadRecord(field, raw)
    if header.owner ~= owner or header.catalog ~= args.catalog_id then refuse("Unknown batch receipt") end
    if request and request ~= header.request then refuse("Different request for this idempotency key") end

    local targets = api.resolve(header.ids)
    if #targets ~= #header.ids then refuse("Batch targets changed") end
    local needsPlan = false
    local untouched, unbound = {}, nil
    catalog:withReadAccessDo(function()
        for i, entry in ipairs(targets) do
            entry.field = field .. "_" .. i
            entry.raw = catalog:getPropertyForPlugin(_PLUGIN, entry.field)
            entry.row = loadRecord(entry.field, entry.raw)
            if entry.row.id ~= header.ids[i] then refuse("Target changed") end
            if entry.row.state == "untouched" then
                needsPlan = true
                untouched[#untouched + 1] = entry.row.id
                if entry.row.snapshot_name and not entry.row.snapshot_id then unbound = entry.row.id end
            end
        end
    end)
    if unbound then
        error("Snapshot ID was not recorded on photo " .. unbound
            .. ". No edit was attempted on these targets: " .. table.concat(untouched, ", ")
            .. ". Verify their UUIDs, Develop History and snapshots, then start a new batch only for confirmed "
            .. "untouched targets. Never reapply to other targets.", 0)
    end
    for _, entry in ipairs(targets) do settle(catalog, entry, api) end
    catalog:withReadAccessDo(function()
        for _, entry in ipairs(targets) do validate(entry) end
    end)
    local plan
    if needsPlan then
        plan = api.plan(header.action, header.selector)
        if plan.values and fingerprint(plan.values) ~= header.source_hash then refuse("Copied settings changed") end
        catalog:withReadAccessDo(function() checkSource(plan, header) end)
    end

    local function stopped() return context ~= nil and context:isCanceled() end
    local function transition(entry, label, fn)
        CatalogWrite.write(catalog, label, function()
            checkCatalog(catalog, header.catalog)
            if catalog:getPropertyForPlugin(_PLUGIN, field) ~= raw
                or catalog:getPropertyForPlugin(_PLUGIN, entry.field) ~= entry.raw then
                refuse("Batch receipt changed")
            end
            validate(entry)
            if fn then fn(entry.row, entry.photo) end
            entry.raw = save(catalog, entry.field, entry.row)
        end)
    end

    local function apply(entry)
        local row = entry.row
        if header.snapshot and not row.snapshot_id then
            transition(entry, "Create Develop Snapshot", function(record, photo)
                if stopped() then return end
                record.snapshot_name = "Before MCP " .. import('LrUUID').generateUUID()
                if not photo:createDevelopSnapshot(record.snapshot_name, false) then refuse("Snapshot unavailable") end
            end)
            if not row.snapshot_name then return end
            -- Snapshot IDs become visible only after commit. Never adopt a
            -- same-name replacement on restart if this read was interrupted.
            row.snapshot_id = snapshotId(entry.photo, row.snapshot_name)
            -- A busy apply gate must not strand an already identified snapshot.
            transition(entry, "Record Develop Snapshot")
        end
        transition(entry, "Apply Develop Batch", function(record, photo)
            if stopped() then return end
            local expected = checkSource(plan, header)
            local before = current(photo)
            local previousAI = AIMaskData.scan(before).count
            local ok, applied = LrTasks.pcall(plan.apply, photo, expected)
            if ok and applied ~= false then
                record.committed, record.state = true, "applied"
                if plan.preset and header.ai > 0 then
                    record.minimumAI = previousAI + header.ai
                end
            else
                record.state, record.failed_step = "failed", "apply"
            end
            local after = current(photo)
            local hash = fingerprint(after)
            if record.committed and hash == record.hash then
                hash = deferredHash(record, before, expected, plan.preset)
            end
            record.hash = hash
        end)
    end

    local checking = {}
    for i, entry in ipairs(targets) do
        local row = entry.row
        if row.state == "untouched" and not stopped() then apply(entry) end
        if row.state == "applied" then
            settle(catalog, entry, api)
            transition(entry, "Verify Develop Batch", function(record, photo)
                local scan = AIMaskData.scan(current(photo))
                if header.ai == 0 then
                    record.state = "verified"
                elseif scan.count < (record.minimumAI or header.ai) then
                    record.state, record.failed_step = "failed", "ai"
                else
                    record.state, record.aiCount = "ai_pending", scan.count
                end
            end)
        end
        if row.state == "ai_pending" and not stopped() then
            transition(entry, "Update AI Settings", function(record, photo)
                if stopped() then return end
                if LrTasks.pcall(api.updateAI, photo) then
                    record.state = "checking"
                    record.hash = fingerprint(AIMaskData.withoutComputedData(current(photo)))
                else
                    record.state, record.failed_step = "failed", "ai"
                    record.hash = fingerprint(current(photo))
                end
            end)
        end
        if row.state == "checking" then
            entry.aiCount = row.aiCount
            checking[#checking + 1] = entry
        end
        if context and not stopped() then context:report(i, #targets, "Develop batch") end
        if LrTasks.yield then LrTasks.yield() end
    end
    api.verifyAI(catalog, checking)
    for _, entry in ipairs(checking) do
        transition(entry, "Verify AI Settings", function(row, photo)
            local settings = current(photo)
            local scan = AIMaskData.scan(settings)
            row.hash = fingerprint(settings)
            if entry.aiStatus == "verified" and scan.count == row.aiCount and not scan.pending and not scan.failed then
                row.state = "verified"
            else
                row.state, row.failed_step = "failed", "ai"
            end
        end)
    end
    return resultOf(header, targets, stopped())
end

function BatchReceipt.run(catalog, args, context, api)
    local key = args.idempotency_key
    if type(key) ~= "string" or #key ~= 64 or not key:match("^[0-9a-f]+$") or args.dry_run then
        refuse("Invalid batch key or dry run")
    end
    local field = "batchV1_" .. key:sub(1, 32)
    if running[field] then refuse("Batch in progress") end
    running[field] = true
    local ok, result = LrTasks.pcall(execute, catalog, field, args, context, api)
    running[field] = nil
    if not ok then error(result, 0) end
    return result
end

return BatchReceipt
