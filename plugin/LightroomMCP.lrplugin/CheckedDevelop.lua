local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'
local BatchReceipt = require 'BatchReceipt'
local CatalogWrite = require 'CatalogWrite'
local Revision = require 'DevelopRevision'
local PhotoSummary = require 'PhotoSummary'

local CheckedDevelop = {}

function CheckedDevelop.validate(args, items)
    for _, key in ipairs({ "dry_run", "verify", "pre_edit_snapshot" }) do
        if args[key] ~= nil and type(args[key]) ~= "boolean" then error(key .. " must be a boolean") end
    end
    if args.items and args.expected_revision ~= nil then error("Put expected_revision on each item") end
    local checked = args.dry_run or args.verify or args.pre_edit_snapshot
    for _, item in ipairs(items) do
        if type(item) == "table" and item.expected_revision ~= nil then
            local token = item.expected_revision
            if type(token) ~= "string" or #token ~= 64 or not token:match("^%x+$") then
                error("expected_revision must be a revision from dry_run")
            end
            checked = true
        end
    end
    return checked
end

local function preview(target, before)
    local fields, changed = {}, false
    for key, requested in pairs(target.settings) do
        local value = before[key]
        local same = Revision.equal(value, requested)
        fields[key] = {
            before = value, requested = requested,
            tolerance = Revision.tolerance(key, requested),
            status = same and "unchanged" or (value == nil and "unavailable" or "would_change"),
        }
        if not same then changed = true end
    end
    return fields, changed
end

local function compare(fields, saved)
    local verified = true
    for key, field in pairs(fields) do
        local value = saved[key]
        field.saved = value
        if value == nil then
            field.status = "unavailable"
            verified = false
        elseif Revision.equal(value, field.requested) then
            field.status = Revision.equal(field.before, value) and "unchanged" or "applied"
        elseif Revision.matches(key, field.requested, value) then
            field.status = "normalized"
        else
            field.status = "mismatched"
            verified = false
        end
    end
    return verified
end

-- editCount can be shared by rapid edits. Include even the settings the
-- caller cannot write, but never send them back or apply them.
function CheckedDevelop.current(catalogId, photo, row)
    if PhotoSummary.catalogId(LrApplication.activeCatalog()) ~= catalogId then error("Catalog changed", 0) end
    local uuid = photo:getRawMetadata("uuid")
    if type(uuid) ~= "string" or uuid == "" or (row.uuid and uuid ~= row.uuid) then
        error("Photo identity changed", 0)
    end
    row.uuid = uuid
    local settings = photo:getDevelopSettings()
    if type(settings) ~= "table" then error("Develop settings unavailable", 0) end
    if not Revision.confirmed(photo, settings) then return settings, nil end
    return settings, BatchReceipt.fingerprint({ catalogId, uuid, settings, Revision.generation(photo) })
end

local function snapshotId(photo, name)
    local id
    for _, snapshot in ipairs(photo:getDevelopSnapshots() or {}) do
        if snapshot.name == name then
            if id or snapshot.snapshotID == nil then error("Ambiguous pre-edit snapshot", 0) end
            id = tostring(snapshot.snapshotID)
        end
    end
    if not id then error("Missing pre-edit snapshot", 0) end
    return id
end

local function process(catalog, target, row, args, result, stopped, budget)
    local photo = target.photo
    local function read()
        local settings, revision
        catalog:withReadAccessDo(function()
            settings, revision = CheckedDevelop.current(result.catalog_id, photo, row)
        end)
        return settings, revision
    end
    local before, revision = read()
    if not revision then
        row.state = "conflict"
        row.reason = "Develop edit still pending. Wait for Lightroom to confirm it, then preview again."
        return false
    end
    row.revision = revision
    local changed
    if target.ai then
        if type(photo.updateAISettings) ~= "function" then error("AI update needs Lightroom 13.3+", 0) end
        row.ai_components = require('AIMaskData').scan(before).count
        changed = true
    else
        row.settings, changed = preview(target, before)
    end
    if target.expected and target.expected:lower() ~= revision:lower() then
        row.state = "conflict"
        return false
    end
    if args.dry_run or not changed then
        row.state = args.dry_run and "preview" or "unchanged"
        if not args.dry_run then compare(row.settings, before) end
        return true
    end

    local function write(label, fn)
        CatalogWrite.write(catalog, label, function()
            if stopped() then row.state = "cancelled" return end
            local _, now = CheckedDevelop.current(result.catalog_id, photo, row)
            if revision ~= now then row.state = "conflict" return end
            fn()
        end)
        return row.state == nil
    end
    if args.pre_edit_snapshot then
        local name = "Before MCP " .. import('LrUUID').generateUUID()
        if not write("Create Develop Snapshot", function()
            if not photo:createDevelopSnapshot(name, false) then error("Snapshot unavailable", 0) end
        end) then return false end
        row.snapshot_name = name
        row.snapshot_id = snapshotId(photo, name)
    end
    local generation
    if not write(target.ai and "Update AI Settings" or "Set Develop Settings", function()
        if row.snapshot_id and snapshotId(photo, row.snapshot_name) ~= row.snapshot_id then
            error("Pre-edit snapshot changed", 0)
        end
        if target.ai then
            row.ai_attempted = true
            target.ai.update(photo)
            return
        end
        -- An SDK error after entry cannot prove that the edit was untouched.
        target.settingsAttempted = true
        if photo:applyDevelopSettings(Revision.forWrite(target.settings), "Set Develop Settings") == false then
            error("Develop write rejected", 0)
        end
        Revision.wrote(photo, target.settings)
        generation = Revision.generation(photo)
    end) then return false end
    row.applied = true
    result.applied = result.applied + 1
    row.revision = nil
    if target.ai then
        target.ai.verify(catalog, photo, row.ai_components)
        row.state = "verified"
        return true
    end

    -- Lightroom can publish the old settings briefly after commit. Bound
    -- retries both per photo and across the call. Never roll back on a race.
    for attempt = 1, 6 do
        local saved, after = read()
        local matched = compare(row.settings, saved)
        if Revision.generation(photo) ~= generation then break end
        if after and matched then
            row.revision = after
            row.state = "verified"
            return true
        end
        if attempt == 6 or stopped() or budget.left == 0 then break end
        budget.left = budget.left - 1
        LrTasks.sleep(0.1)
    end
    row.state = "unverified"
    return false
end

function CheckedDevelop.run(catalog, targets, missing, args, context)
    local result = {
        catalog_id = PhotoSummary.catalogId(catalog), dry_run = args.dry_run == true,
        applied = 0, failed = 0, missing = missing, results = {}, remaining_ids = {},
    }
    local budget = { left = 20 }
    local function stopped() return context and context:isCanceled() end
    for i, target in ipairs(targets) do
        local id = target.photo.localIdentifier
        local row = { photo_id = id }
        result.results[i] = row
        if stopped() then
            row.state = "cancelled"
        elseif not Revision.beginCheck(target.photo) then
            row.state = "conflict"
            row.reason = "Another checked Develop edit is in progress"
            result.failed = result.failed + 1
        else
            local ok, success = LrTasks.pcall(process, catalog, target, row, args, result, stopped, budget)
            Revision.endCheck(target.photo)
            if not ok then
                row.state = row.applied and "unverified" or "failed"
                row.reason = tostring(success)
                if row.applied or row.ai_attempted then
                    row.revision = nil
                    if row.settings then compare(row.settings, {}) end
                end
            end
            if row.state ~= "cancelled" and (not ok or not success) then result.failed = result.failed + 1 end
        end
        if row.state == "cancelled" then table.insert(result.remaining_ids, id) end
        if context and not stopped() then context:report(i, #targets, "Develop settings") end
        if i < #targets and LrTasks.yield then LrTasks.yield() end
    end
    result.cancelled = #result.remaining_ids > 0
    result.success = result.failed == 0 and not result.cancelled and #missing == 0
    return result
end

return CheckedDevelop
