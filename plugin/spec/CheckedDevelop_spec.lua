local helper = require 'spec_helper'

local function fixture(count)
    local f = { photos = {}, writes = 0, sleeps = 0, snapshots = {} }
    for i = 1, count or 2 do
        local photo = helper.fakePhoto({ id = i, editCount = 9, developSettings = {
            Exposure2012 = 0, Contrast2012 = 5, ConvertToGrayscale = false,
            MaskGroupBasedCorrections = { { CorrectionID = "original" } },
        } })
        f.photos[i] = photo
        function photo:applyDevelopSettings(settings)
            assert.is_true(helper.insideWriteGate)
            assert.is_nil(settings.MaskGroupBasedCorrections)
            f.writes = f.writes + 1
            if f.apply then return f.apply(self, settings) end
            for key, value in pairs(settings) do self:getDevelopSettings()[key] = value end
        end
        function photo:createDevelopSnapshot(name, replace)
            assert.is_false(replace)
            f.snapshots[i] = { { name = name, snapshotID = i, exposure = self:getDevelopSettings().Exposure2012 } }
            return true
        end
        function photo:getDevelopSnapshots() return f.snapshots[i] end
    end
    local catalog = helper.fakeCatalog({ photos = f.photos })
    f.catalog = catalog
    local write = catalog.withWriteAccessDo
    function catalog:withWriteAccessDo(label, fn, options)
        if f.before then f.before(label) end
        write(self, label, fn, options)
    end
    local hashes, serial = {}, 0
    helper.installImport({
        LrApplication = {
            activeCatalog = function() return f.catalog end,
            developPresetFolders = function()
                return { { getName = function() return "Folder" end, getDevelopPresets = function()
                    return { { getName = function() return "Test" end,
                        getSetting = function() return { Exposure2012 = 2 } end } }
                end } }
            end,
        },
        LrDigest = { SHA256 = { digest = function(text)
            if not hashes[text] then
                serial = serial + 1
                hashes[text] = string.format("%064x", serial)
            end
            return hashes[text]
        end } },
        LrUUID = { generateUUID = function() return "fresh" end },
        LrTasks = { pcall = pcall, sleep = function()
            assert.is_false(helper.insideWriteGate)
            assert.is_false(catalog.isInsideReadAccess())
            f.sleeps = f.sleeps + 1
            if f.onSleep then f.onSleep() end
        end },
        LrLogger = helper.defaultLrLogger(), LrPathUtils = {}, LrDevelopController = {},
        LrApplicationView = {}, LrSelection = {},
    })
    for _, name in ipairs({ "BatchReceipt", "HandlerDevelop", "PhotoSummary", "CatalogWrite",
        "CheckedDevelop", "DevelopRevision", "HandlerSnapshots", "OperationStatus", "BatchReview",
        "DevelopSession" }) do package.loaded[name] = nil end
    package.loaded.GuardedMaskWrite = { preflight = function() end }
    f.handler = require 'HandlerDevelop'
    local session = package.loaded.DevelopSession
    package.loaded.DevelopSession = { withPhoto = function(_, _, _, fn) return fn() end }
    f.snapshotHandler = require 'HandlerSnapshots'
    package.loaded.DevelopSession = session
    f.run = f.handler.setDevelopSettings
    f.settings = f.photos[1]:getDevelopSettings()
    return f
end

local function item(id, revision)
    return { photo_id = id, expected_revision = revision, settings = { Exposure2012 = 1 } }
end

local function approve(f, request, preview, context)
    return f.handler.approveBatch({
        decision = "approve", proposal = { request = request, revision = preview.revision },
    }, context)
end

describe("Batch review", function()
    it("lists effective values, exclusions and mandatory snapshots without changing the catalog", function()
        local f = fixture()
        local request = { items = { { photo_id = 1, settings = { IncrementalTemperature = 12 } },
            { photo_id = 2, settings = { Contrast2012 = 5 } }, item(3) } }
        local p = f.handler.previewBatch(request)
        assert.equals(0, f.catalog.getWriteAccessCount())
        assert.equals(1, #p.changes)
        assert.equals("Custom", p.changes[1].settings.WhiteBalance.requested)
        assert.equals("unchanged", p.excluded[1].reason)
        assert.equals("missing", p.excluded[2].reason)
        assert.is_true(p.pre_edit_snapshot)
        assert.equals(2, #p.warnings)
        f.catalog.getTargetPhotos = function() error("must not consult selection") end
        local result = approve(f, request, p)
        assert.is_true(result.success)
        assert.equals("1", result.results[1].snapshot_id)
        assert.equals("Custom", f.settings.WhiteBalance)
        assert.is_nil(f.snapshots[2])
    end)

    it("rejects a changed target, value, catalog or later photo before the first snapshot", function()
        for _, change in ipairs({
            function(_, request) request.items[2] = item(3) end,
            function(_, request) request.items[1].settings.Exposure2012 = 2 end,
            function(f) f.catalog.getPath = function() return "/another.lrcat" end end,
            function(f) f.photos[2]:getDevelopSettings().Contrast2012 = 17 end,
            function(f) require('DevelopRevision').invalidate(f.photos[2]) end,
        }) do
            local f = fixture(3)
            local request = { items = { item(1), item(2) } }
            local p = f.handler.previewBatch(request)
            change(f, request)
            assert.has_error(function() approve(f, request, p) end, "Batch changed or empty. Preview again before approving.")
            assert.equals(0, f.catalog.getWriteAccessCount())
        end
    end)

    it("stops a concurrent write at the transaction and reports untouched IDs on cancellation", function()
        local f = fixture(3)
        local request = { items = { item(1), item(2), item(3) } }
        local p = f.handler.previewBatch(request)
        f.before = function() f.photos[2]:getDevelopSettings().Contrast2012 = 22 end
        local done = 0
        local r = approve(f, request, p, {
            report = function(_, i) done = i end, isCanceled = function() return done >= 2 end,
        })
        assert.equals(1, r.applied)
        assert.equals("conflict", r.results[2].state)
        assert.same({ 2, 3 }, r.remaining_ids)
        assert.is_nil(f.snapshots[2])
        assert.is_nil(f.snapshots[3])
    end)

    it("distinguishes skipped edits from attempted writes without reporting cancellation", function()
        for _, ai in ipairs({ true, false }) do
            local f = fixture(4)
            for i, photo in ipairs(f.photos) do
                function photo:updateAISettings() return i ~= 4 end
            end
            local request = ai and { ai_photo_ids = { 1, 2, 3, 4 } }
                or { items = { item(1), item(2), item(3), item(4) } }
            local p = f.handler.previewBatch(request)
            f.before = function() f.photos[2]:getDevelopSettings().Contrast2012 = 22 end
            f.photos[3].createDevelopSnapshot = function() return false end
            f.photos[4].applyDevelopSettings = function() error("unknown outcome") end
            local r = approve(f, request, p)
            assert.is_false(r.cancelled)
            assert.is_false(r.success)
            assert.equals("verified", r.results[1].state)
            assert.equals("conflict", r.results[2].state)
            assert.equals("failed", r.results[3].state)
            assert.equals("failed", r.results[4].state)
            assert.same({ 2, 3 }, ai and r.pending_ai_ids or r.remaining_ids)
            if ai then
                assert.same({ 1 }, r.ai_updated_ids)
                assert.same({ 4 }, r.ai_failed_ids)
            end
        end
    end)

    it("separates verified, attempted and pending AI updates and never retries a failed update", function()
        local f = fixture(3)
        local calls = {}
        for i, photo in ipairs(f.photos) do
            function photo:updateAISettings()
                assert.is_true(helper.insideWriteGate)
                assert.is_not_nil(f.snapshots[i])
                table.insert(calls, i)
                return i ~= 2
            end
        end
        local request = { ai_photo_ids = { 1, 2, 3 } }
        local p = f.handler.previewBatch(request)
        assert.same({}, calls)
        local r = approve(f, request, p, {
            report = function() end, isCanceled = function() return #calls == 2 end,
        })
        assert.same({ 1, 2 }, calls)
        assert.same({ 1 }, r.ai_updated_ids)
        assert.same({ 2 }, r.ai_failed_ids)
        assert.same({ 3 }, r.pending_ai_ids)
        assert.is_false(r.success)
        assert.is_nil(f.snapshots[3])
    end)
end)

describe("Checked Develop settings", function()
    it("previews effective changes without opening a write or creating snapshots", function()
        local f = fixture()
        local r = f.run({ checked = { photo_id = 1, dry_run = true, pre_edit_snapshot = true,
            settings = { IncrementalTemperature = 12, ConvertToGrayscale = false, Exposure2012 = 1 } } })
        local row = r.results[1]
        assert.is_true(r.success)
        assert.equals(64, #row.revision)
        assert.equals("Custom", row.settings.WhiteBalance.requested)
        assert.equals("unchanged", row.settings.ConvertToGrayscale.status)
        assert.equals("would_change", row.settings.Exposure2012.status)
        assert.is_nil(row.settings.MaskGroupBasedCorrections)
        assert.equals(0, f.catalog.getWriteAccessCount())
    end)

    it("applies the same validation before preview, snapshot or partial batch writes", function()
        local f = fixture()
        for _, invalid in ipairs({
            { dry_run = true, photo_id = 1, settings = { MaskGroupBasedCorrections = {} } },
            { pre_edit_snapshot = true, items = { item(1), item(2, "stale") } },
            { verify = true, items = { item(1), { photo_id = 2, settings = { Exposure2012 = 9 } } } },
            { dry_run = "true", items = { item(1) } },
        }) do assert.has_error(function() f.run(invalid) end) end
        assert.equals(0, f.catalog.getWriteAccessCount())
    end)

    it("binds the whole state, catalog and UUID even when editCount is unchanged", function()
        local f = fixture()
        local token = f.run({ items = { item(1) }, dry_run = true }).results[1].revision
        assert.equals("conflict", f.run(item(2, token)).results[1].state)
        f.settings.MaskGroupBasedCorrections[1].CorrectionID = "different"
        assert.equals("conflict", f.run(item(1, token)).results[1].state)
        f.settings.MaskGroupBasedCorrections[1].CorrectionID = "original"
        f.catalog.getPath = function() return "/other.lrcat" end
        assert.equals("conflict", f.run(item(1, token)).results[1].state)
        assert.equals(0, f.catalog.getWriteAccessCount())
    end)

    it("detects a same-count concurrent edit while waiting for either write gate", function()
        for _, step in ipairs({ "Create Develop Snapshot", "Set Develop Settings" }) do
            local f = fixture()
            f.before = function(label)
                if label == step then f.settings.Contrast2012 = 42 end
            end
            local row = f.run({ items = { item(1) }, pre_edit_snapshot = true }).results[1]
            assert.equals("conflict", row.state)
            assert.equals(42, f.settings.Contrast2012)
            assert.equals(0, f.writes)
            if step == "Set Develop Settings" then assert.equals("1", row.snapshot_id)
            else assert.is_nil(f.snapshots[1]) end
        end
    end)

    it("supports an explicit scoped restore and refuses one after a later edit", function()
        local f = fixture()
        local row = f.run({ photo_id = 1, settings = item(1).settings, pre_edit_snapshot = true }).results[1]
        assert.equals("verified", row.state)
        assert.equals(0, f.snapshots[1][1].exposure)
        local restore = item(1, row.revision)
        restore.settings.Exposure2012 = row.settings.Exposure2012.before
        assert.is_true(f.run(restore).success)
        assert.equals(0, f.settings.Exposure2012)
        assert.equals("original", f.settings.MaskGroupBasedCorrections[1].CorrectionID)
        f.run(item(1))
        f.settings.Contrast2012 = 20
        assert.equals("conflict", f.run(restore).results[1].state)
        assert.equals(1, f.settings.Exposure2012)
        assert.equals(20, f.settings.Contrast2012)
    end)

    it("bounds read-back retries and never undoes intervening user changes", function()
        local f = fixture()
        f.apply = function() f.settings.Exposure2012 = 1.004 end
        f.onSleep = function() f.settings.Contrast2012 = 75 end
        local r = f.run({ photo_id = 1, verify = true, settings = {
            Exposure2012 = 1, Contrast2012 = 15, SharpenRadius = 1, ConvertToGrayscale = false,
        } })
        local fields = r.results[1].settings
        assert.is_false(r.success)
        assert.equals(1, r.applied)
        assert.equals("normalized", fields.Exposure2012.status)
        assert.equals(0.005, fields.Exposure2012.tolerance)
        assert.equals("mismatched", fields.Contrast2012.status)
        assert.equals(75, fields.Contrast2012.saved)
        assert.equals("unavailable", fields.SharpenRadius.status)
        assert.equals("unchanged", fields.ConvertToGrayscale.status)
        assert.equals(5, f.sleeps)
        assert.equals(1, f.writes)
        assert.equals(75, f.settings.Contrast2012)
    end)

    it("waits for delayed settings, compares curve values and skips unchanged writes", function()
        local f = fixture()
        f.apply = function() end
        f.onSleep = function() f.settings.ToneCurvePV2012 = { 0, 0, 255, 255 } end
        local args = { photo_id = 1, verify = true, settings = { ToneCurvePV2012 = { 0, 0, 255, 255 } } }
        assert.equals("applied", f.run(args).results[1].settings.ToneCurvePV2012.status)
        assert.equals("unchanged", f.run(args).results[1].state)
        assert.equals(1, f.sleeps)
        assert.equals(1, f.writes)
    end)

    it("refuses overlapping writes and stale no-ops until the saved edit becomes visible", function()
        local f = fixture()
        local token = f.run({ dry_run = true, items = { item(1) } }).results[1].revision
        local nested, unchanged, other
        f.apply = function(photo, settings)
            if photo.localIdentifier == 2 then photo:getDevelopSettings().Exposure2012 = settings.Exposure2012 end
        end
        f.onSleep = function()
            if nested then f.settings.Exposure2012 = 1 return end
            nested = f.run({ photo_id = 1, expected_revision = token, settings = { Exposure2012 = 0.5 } })
            unchanged = f.run({ photo_id = 1, verify = true, settings = { Exposure2012 = 0 } })
            other = f.run({ verify = true, items = { item(2) } })
        end
        local first = f.run({ items = { item(1, token) } })
        assert.equals("verified", first.results[1].state)
        assert.equals("conflict", nested.results[1].state)
        assert.equals("conflict", unchanged.results[1].state)
        assert.is_false(unchanged.success)
        assert.is_true(other.success)
        assert.equals(2, f.writes)
        assert.equals("unchanged", f.run(item(1, first.results[1].revision)).results[1].state)
    end)

    it("invalidates pre-commit revisions even if the SDK still returns the old values after retries", function()
        for _, verify in ipairs({ true, false }) do
            local f = fixture()
            f.apply = function() end
            local token = f.run({ dry_run = true, items = { item(1) } }).results[1].revision
            f.run({ items = { item(1) }, verify = verify })
            assert.equals("conflict", f.run(item(1, token)).results[1].state)
            assert.equals(1, f.writes)
        end
    end)

    it("rejects stale scoped restores across copy and preset writes even within one editCount", function()
        for _, writer in ipairs({ "copy", "preset" }) do
            local f = fixture()
            local first = f.run({ photo_id = 1, verify = true, settings = { Exposure2012 = 1 } }).results[1]
            local pending
            f.apply = function(_, values) pending = values end
            if writer == "copy" then
                f.photos[2]:getDevelopSettings().Exposure2012 = 2
                f.handler.copyDevelopSettings({ source_id = 2, target_ids = { 1 }, settings = { "Exposure2012" } })
            else
                f.photos[1].applyDevelopPreset = function(_, preset) pending = preset:getSetting() end
                f.handler.applyDevelopPreset({ photo_ids = { 1 }, preset_name = "Test" })
            end
            f.apply = nil
            assert.equals(2, pending.Exposure2012)
            local restore = { photo_id = 1, expected_revision = first.revision, settings = { Exposure2012 = 0 } }
            local writes = f.writes
            assert.equals("conflict", f.run(restore).results[1].state)
            assert.equals("conflict", f.run({ verify = true, items = { item(1) } }).results[1].state)
            assert.equals(writes, f.writes)
            f.settings.Exposure2012 = pending.Exposure2012
            assert.equals("conflict", f.run(restore).results[1].state)
            assert.equals(2, f.settings.Exposure2012)
            local fresh = f.run({ dry_run = true, items = { item(1) } }).results[1]
            assert.equals("preview", fresh.state)
            f.settings.Exposure2012 = 1
            assert.equals("conflict", f.run(restore).results[1].state)
            assert.equals(writes, f.writes)
        end
    end)

    it("refuses false unchanged reverts and snapshot restores until all outstanding fields settle", function()
        for _, verify in ipairs({ false, true }) do
            local f = fixture()
            f.apply = function() end
            local first = f.run({ photo_id = 1, verify = verify, settings = { Exposure2012 = 1 } })
            if verify then
                assert.equals("unverified", first.results[1].state)
                assert.is_nil(first.results[1].revision)
            end
            f.run({ items = { { photo_id = 1, settings = { Contrast2012 = 10 } } } })
            f.settings.Contrast2012 = 10
            f.apply = nil
            local revert = { photo_id = 1, verify = true, settings = { Exposure2012 = 0 } }
            local stale = f.run(revert)
            assert.is_false(stale.success)
            assert.equals("conflict", stale.results[1].state)
            assert.is_nil(stale.results[1].revision)
            assert.equals(2, f.writes)
            local applied = 0
            f.snapshots[1] = { { name = "Restore", snapshotID = 1 } }
            f.photos[1].applyDevelopSnapshot = function() applied = applied + 1 end
            local function restore() f.snapshotHandler.apply({ photo_id = 1, snapshot_id = "1" }) end
            assert.has_error(restore)
            assert.equals(0, applied)
            f.settings.Exposure2012 = 1
            assert.equals("verified", f.run(revert).results[1].state)
            assert.equals(3, f.writes)
            assert.equals(0, f.settings.Exposure2012)
            restore()
            assert.equals(1, applied)
            assert.equals("conflict", f.run(revert).results[1].state)
            f.settings.Exposure2012 = 1
            assert.equals("verified", f.run(revert).results[1].state)
        end
    end)

    it("skips a retry only after the same snapshot has published its settings", function()
        local f = fixture()
        f.snapshots[1] = { { name = "Restore", snapshotID = 1 } }
        local applied = 0
        f.photos[1].applyDevelopSnapshot = function() applied = applied + 1 end
        local function restore() return f.snapshotHandler.apply({ photo_id = 1, snapshot_id = "1" }) end
        local function preview() return f.run({ dry_run = true, items = { item(1) } }).results[1] end
        local first = preview()
        restore()
        assert.has_error(restore)
        assert.equals("conflict", preview().state)
        assert.equals(1, applied)

        f.settings.Exposure2012 = 2
        assert.is_true(restore().success)
        assert.equals("preview", preview().state)
        assert.equals("conflict", f.run(item(1, first.revision)).results[1].state)
        assert.is_true(restore().success)
        assert.equals(1, applied)

        f.settings.Contrast2012 = 42
        restore()
        assert.equals(2, applied)
        assert.equals("conflict", preview().state)
        f.settings.Contrast2012 = 5
        assert.equals("verified", f.run(item(1, preview().revision)).results[1].state)
    end)

    it("does not reuse a confirmed restore after snapshot replacement with the same ID", function()
        local f = fixture()
        f.snapshots[1] = { { name = "Before", snapshotID = 1 } }
        local applied = 0
        f.photos[1].applyDevelopSnapshot = function()
            applied = applied + 1
            f.settings.Exposure2012 = applied
        end
        local function restore() f.snapshotHandler.apply({ photo_id = 1, snapshot_id = "1" }) end
        restore()
        restore()
        assert.equals(1, applied)
        f.photos[1].createDevelopSnapshot = function() return true end
        f.snapshotHandler.create({ photo_id = 1, name = "Before", replace = true })
        restore()
        assert.equals(2, applied)
    end)

    it("refuses a snapshot restore when a user edit lands while opening Develop", function()
        local f = fixture()
        f.snapshots[1] = { { name = "Restore", snapshotID = 1 } }
        local applied = false
        f.photos[1].applyDevelopSnapshot = function() applied = true end
        f.before = function() f.settings.Contrast2012 = 42 end
        assert.has_error(function() f.snapshotHandler.apply({ photo_id = 1, snapshot_id = "1" }) end,
            "Develop settings changed before restore")
        assert.is_false(applied)
        assert.equals(42, f.settings.Contrast2012)
    end)

    it("releases the photo guard after an SDK failure", function()
        local f = fixture()
        f.apply = function() error("rejected") end
        assert.equals("failed", f.run({ verify = true, items = { item(1) } }).results[1].state)
        f.apply = nil
        assert.is_true(f.run({ verify = true, items = { item(1) } }).success)
    end)

    it("limits the whole batch to 20 sleeps even with persistent read-back mismatches", function()
        local f = fixture(10)
        local items = {}
        for i = 1, 10 do items[i] = item(i) end
        f.apply = function() end
        local r = f.run({ items = items, verify = true })
        assert.equals(10, r.failed)
        assert.equals(20, f.sleeps)
    end)

    it("distinguishes a committed edit with a failed read from a failed apply", function()
        local f = fixture()
        f.apply = function(photo)
            if photo.localIdentifier == 2 then error("apply failed") end
            photo.getDevelopSettings = function() error("read failed") end
        end
        local r = f.run({ items = { item(1), item(2) }, verify = true })
        assert.equals(1, r.applied)
        assert.equals(2, r.failed)
        assert.equals("failed", r.results[2].state)
        assert.equals("unverified", r.results[1].state)
        assert.equals("unavailable", r.results[1].settings.Exposure2012.status)
    end)

    it("reports partial and cancelled batches in the existing sanitized operation receipt", function()
        local f = fixture(3)
        local journal = require 'OperationStatus'
        local id = string.rep("a", 32)
        local entry = journal.start("set_develop_settings", id)
        local cancelled = false
        local r = f.run({ items = { item(1, string.rep("a", 64)), item(2), item(3), item(4) } }, {
            isCanceled = function() return cancelled end,
            report = function(_, i) if i == 2 then cancelled = true end end,
        })
        assert.equals("conflict", r.results[1].state)
        assert.equals("verified", r.results[2].state)
        assert.same({ 3 }, r.remaining_ids)
        assert.same({ "4" }, r.missing)
        journal.finish(entry, true, r)
        local receipt = journal.get({ operation_id = id })
        assert.equals("partial", receipt.status)
        assert.equals(1, receipt.result.applied)
        assert.equals(1, receipt.result.failed)
        assert.same({ 3 }, receipt.result.remaining_ids)
        assert.is_nil(receipt.result.results)
    end)
end)
