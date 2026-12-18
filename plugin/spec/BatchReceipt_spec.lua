local helper = require 'spec_helper'

local key = string.rep("a", 64)
local catalogId = string.rep("c", 64)

local function fixture()
    local state = { writes = 0, updates = 0, properties = {}, snapshots = {}, cancelled = false }
    local photos = {}
    local hashes = { ["/private/test.lrcat"] = catalogId }
    local serial = 0
    local function digest(text)
        if not hashes[text] then
            serial = serial + 1
            hashes[text] = string.format("%064x", serial)
        end
        return hashes[text]
    end
    local function masked()
        return { Exposure2012 = state.exposure or 1, MaskGroupBasedCorrections = {
            { CorrectionMasks = { { What = "Mask/Image" } } },
        } }
    end
    state.source = { Exposure2012 = 2 }
    for i = 1, 3 do
        local photo = helper.fakePhoto({ id = i, developSettings = i == 3 and state.source or {} })
        photos[i] = photo
        function photo:applyDevelopPreset()
            state.writes = state.writes + 1
            local settings = masked()
            self.getDevelopSettings = function() return settings end
        end
        function photo:applyDevelopSettings(settings)
            state.writes = state.writes + 1
            local edited = { Exposure2012 = settings.Exposure2012 }
            self.getDevelopSettings = function() return edited end
        end
        function photo:updateAISettings()
            state.updates = state.updates + 1
            if state.fail then return false end
            self:getDevelopSettings().MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskDigest = "done"
        end
        function photo:createDevelopSnapshot(name, replace)
            assert.is_false(replace)
            state.snapshots[i] = { { name = name, snapshotID = i } }
            return true
        end
        function photo:getDevelopSnapshots() return state.snapshots[i] end
    end
    state.photos = photos
    local catalog = helper.fakeCatalog({ photos = photos })
    function catalog:getPropertyForPlugin(_, field) return state.properties[field] end
    function catalog:setPropertyForPlugin(_, field, value)
        assert.is_true(helper.insideWriteGate)
        state.properties[field] = value
    end
    local write = catalog.withWriteAccessDo
    function catalog:withWriteAccessDo(label, fn, options)
        if state.before then state.before(label) end
        write(self, label, fn, options)
        if state.after then state.after(label) end
    end
    local preset = {
        getName = function() return "Adaptive" end, getUuid = function() return "preset-1" end,
        getSetting = masked,
    }
    helper.installImport({
        LrApplication = {
            activeCatalog = function() return catalog end,
            getDevelopPresetsForPlugin = function() return { preset } end,
            developPresetFolders = function() return {} end,
        },
        LrDigest = { SHA256 = { digest = digest } }, LrUUID = { generateUUID = function() return "snapshot" end },
        LrTasks = { pcall = pcall, sleep = function() end },
        LrLogger = helper.defaultLrLogger(), LrPathUtils = {}, LrDevelopController = {},
        LrApplicationView = {}, LrSelection = {},
    })
    local context = { isCanceled = function() return state.cancelled end, report = function() end }
    function state.restart()
        for _, name in ipairs({ "BatchReceipt", "HandlerDevelop", "PhotoSummary", "CatalogWrite" }) do
            package.loaded[name] = nil
        end
        package.loaded.GuardedMaskWrite = { preflight = function() end }
        state.handler = require 'HandlerDevelop'
    end
    state.restart()
    function state.apply(ids, snapshot)
        return state.handler.applyDevelopPreset({
            idempotency_key = key, catalog_id = catalogId, preset_uuid = "preset-1",
            photo_ids = ids or { 1 }, pre_edit_snapshot = snapshot,
        }, context)
    end
    function state.copy()
        return state.handler.copyDevelopSettings({
            idempotency_key = key, catalog_id = catalogId, source_id = 3,
            target_ids = { 1, 2 }, settings = { "Exposure2012" },
        }, context)
    end
    function state.resume(otherKey, otherCatalog)
        return state.handler.resumeOperation({
            idempotency_key = otherKey or key, catalog_id = otherCatalog or catalogId,
        }, context)
    end
    return state
end

describe("durable batch receipts", function()
    local originalPlugin = _G._PLUGIN
    before_each(function() _G._PLUGIN = { id = "com.lightroom.mcp" } end)
    after_each(function()
        _G._PLUGIN = originalPlugin
        for _, name in ipairs({ "BatchReceipt", "HandlerDevelop", "PhotoSummary", "CatalogWrite", "GuardedMaskWrite" }) do
            package.loaded[name] = nil
        end
    end)

    for _, label in ipairs({ "Prepare Develop Batch", "Create Develop Snapshot", "Record Develop Snapshot", "Apply Develop Batch",
        "Verify Develop Batch", "Update AI Settings", "Verify AI Settings" }) do
        for _, when in ipairs({ "before", "after" }) do
            it("restarts " .. when .. " " .. label, function()
                local s = fixture()
                s[when] = function(step) if label == step then error("interrupt", 0) end end
                local function original() return s.apply({ 1 }, true) end
                assert.has_error(original, "interrupt")
                s[when] = nil
                s.restart()
                if label == "Prepare Develop Batch" and when == "before" then
                    assert.has_error(s.resume)
                elseif (label == "Create Develop Snapshot" and when == "after")
                    or (label == "Record Develop Snapshot" and when == "before") then
                    -- The snapshot exists, but its ID was never committed.
                    local ok, err = pcall(s.resume)
                    assert.is_false(ok)
                    assert.matches("untouched targets", err)
                    assert.has_error(original)
                    assert.equals(0, s.writes)
                    return
                else
                    assert.is_true(s.resume().complete)
                end
                local duplicate = original()
                assert.equals("verified", duplicate.targets[1].state)
                assert.equals("1", duplicate.targets[1].snapshot_id)
                assert.equals(1, s.writes)
                assert.equals(1, s.updates)
            end)
        end
    end

    for _, when in ipairs({ "before", "after" }) do
        it("recovers a copy " .. when .. " its first target commit", function()
            local s = fixture()
            s[when] = function(step) if step == "Apply Develop Batch" then error("interrupt", 0) end end
            assert.has_error(s.copy, "interrupt")
            s[when] = nil
            s.restart()
            assert.equals(2, s.resume().copied)
            assert.equals(2, s.writes)
        end)
    end

    it("retains snapshot identity when the apply gate is busy", function()
        local s = fixture()
        s.before = function(step) if step == "Apply Develop Batch" then error("busy", 0) end end
        assert.has_error(function() s.apply({ 1, 2 }, true) end, "busy")
        local original = s.snapshots[1]
        s.before = nil
        s.restart()
        assert.equals(2, s.resume().applied)
        assert.equals(original, s.snapshots[1])
        assert.equals(2, s.writes)
    end)

    for _, existing in ipairs({ false, true }) do
        it("binds newly assigned mask IDs after a deferred commit, existing masks " .. tostring(existing), function()
            local s = fixture()
            local photo = s.photos[1]
            local old = { CorrectionID = "prior", CorrectionMasks = { { What = "Mask/Image", MaskDigest = "done" } } }
            if existing then
                photo.getDevelopSettings = function() return { MaskGroupBasedCorrections = { old } } end
            end
            local added = { CorrectionID = "new", CorrectionMasks = { { What = "Mask/Image", MaskID = "tool" } } }
            local saved = { Exposure2012 = 1, MaskGroupBasedCorrections = existing and { old, added } or { added } }
            photo.applyDevelopPreset = function() s.writes = s.writes + 1 end
            photo.updateAISettings = function()
                s.updates = s.updates + 1
                added.CorrectionMasks[1].MaskDigest = "done"
            end
            s.after = function(step)
                if step == "Apply Develop Batch" then
                    photo.getDevelopSettings = function() return saved end
                    error("interrupt", 0)
                end
            end
            assert.has_error(s.apply, "interrupt")
            s.restart()
            if existing then
                old.CorrectionID = "replaced"
                assert.has_error(s.resume)
                old.CorrectionID = "prior"
            end
            saved.Contrast2012 = 4
            assert.has_error(s.resume)
            saved.Contrast2012 = nil
            assert.is_true(s.resume().complete)
            added.CorrectionID = "changed"
            assert.has_error(s.resume)
            assert.equals(1, s.writes)
            assert.equals(1, s.updates)
        end)
    end

    it("waits for delayed copy visibility outside the gate", function()
        local s = fixture()
        local reads = 0
        s.photos[1].applyDevelopSettings = function(photo, settings)
            s.writes = s.writes + 1
            photo.getDevelopSettings = function()
                reads = reads + 1
                if reads <= 3 then return {} end
                return settings
            end
        end
        assert.equals(2, s.copy().copied)
        assert.equals(2, s.writes)
    end)

    it("requires the predicted read-back when Lightroom exposes the old settings until commit", function()
        local s = fixture()
        local pending
        s.photos[1].applyDevelopSettings = function(_, settings) pending = settings end
        s.after = function(step)
            if step == "Apply Develop Batch" and pending then
                local saved = pending
                pending = nil
                s.photos[1].getDevelopSettings = function() return saved end
            end
        end
        assert.is_true(s.copy().complete)
        assert.equals(2, s.photos[1]:getDevelopSettings().Exposure2012)
    end)

    it("refuses an unconfirmed write without attempting it again", function()
        local s = fixture()
        s.photos[1].applyDevelopSettings = function() s.writes = s.writes + 1 end
        assert.has_error(s.copy)
        assert.has_error(s.resume)
        assert.equals(1, s.writes)
    end)

    it("resumes pending AI without resolving the preset again and keeps failures terminal", function()
        local s = fixture()
        s.after = function(step) if step == "Apply Develop Batch" then s.cancelled = true end end
        local partial = s.apply()
        assert.same({ 1 }, partial.pending_ai_ids)
        assert.equals("ai_pending", partial.targets[1].state)
        s.cancelled, s.fail, s.exposure = false, true, 4
        s.restart()
        assert.equals("failed", s.resume().targets[1].state)
        assert.same({ 1 }, s.resume().ai_failed_ids)
        assert.equals(1, s.writes)
        assert.equals(1, s.updates)
    end)

    it("checks every target, source, caller and request before continuing", function()
        local s = fixture()
        s.after = function(step) if step == "Apply Develop Batch" then s.cancelled = true end end
        local partial = s.copy()
        assert.same({ 2 }, partial.remaining_ids)
        assert.equals("untouched", partial.targets[2].state)
        s.after, s.cancelled = nil, false
        s.restart()
        assert.has_error(function() s.resume(key:sub(1, 32) .. string.rep("b", 32)) end)
        assert.has_error(function() s.resume(nil, string.rep("d", 64)) end)
        assert.has_error(s.apply)
        s.source.Exposure2012 = 1
        assert.has_error(s.resume)
        s.source.Exposure2012 = 2
        s.photos[1]:setRawMetadata("uuid", "other")
        assert.has_error(s.resume)
        s.photos[1]:setRawMetadata("uuid", "uuid-1")
        s.photos[1]:getDevelopSettings().Exposure2012 = 9
        assert.has_error(s.resume)
        s.photos[1]:getDevelopSettings().Exposure2012 = 2
        assert.equals(1, s.writes)
        assert.equals(2, s.resume().copied)
        assert.equals(2, s.copy().copied)
        assert.equals(2, s.writes)
    end)

    it("refuses a missing or replaced snapshot and a damaged receipt", function()
        local s = fixture()
        s.apply({ 1 }, true)
        local snapshots = s.snapshots[1]
        s.snapshots[1] = nil
        assert.has_error(s.resume)
        snapshots[1].snapshotID = 88
        s.snapshots[1] = snapshots
        assert.has_error(s.resume)
        snapshots[1].snapshotID = 1
        s.properties["batchV1_" .. key:sub(1, 32) .. "_1"] = nil
        assert.has_error(s.resume)
        assert.equals(1, s.writes)
    end)

    it("refuses nested duplicates, changed presets and edits while waiting for the gate", function()
        local s = fixture()
        s.cancelled = true
        assert.equals("untouched", s.apply().targets[1].state)
        s.cancelled, s.exposure = false, 3
        assert.has_error(s.resume)
        s.exposure = nil
        s.before = function(label)
            if label == "Apply Develop Batch" then
                assert.has_error(s.apply)
                s.photos[1].getDevelopSettings = function() return { Contrast2012 = 5 } end
            end
        end
        assert.has_error(s.resume)
        assert.equals(0, s.writes)
    end)
end)
