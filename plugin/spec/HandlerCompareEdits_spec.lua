local helper = require 'spec_helper'

local function fixture()
    local f = { renders = {}, removed = {}, created = 0, online = true, sources = { "collection" } }
    f.source = helper.fakePhoto({ id = 1, path = "/original.jpg", developSettings = {
        Exposure2012 = 0, Contrast2012 = 7,
    } })
    f.sibling = helper.fakePhoto({ id = 2, isVirtualCopy = true, masterPhoto = f.source })
    f.source:setRawMetadata("virtualCopies", { f.sibling })
    local catalog = helper.fakeCatalog({ photos = { f.source, f.sibling } })
    f.catalog = catalog
    f.active, f.selection = f.sibling, { f.sibling, f.source }
    catalog.kAllPhotos = "all"
    function catalog:getActiveSources() return f.sources end
    function catalog:setActiveSources(sources) f.sources = sources end
    function catalog:getTargetPhoto() return f.active end
    function catalog:getTargetPhotos() return f.selection end
    function catalog:setSelectedPhotos(active, selection)
        if f.restoreFailure and #selection == 2 then return end
        if f.restricted and active == f.source and f.sources[1] ~= "all" then return end
        f.active, f.selection = active, selection
    end
    function catalog:createVirtualCopies()
        assert.are.equal(f.source, f.active)
        f.created = f.created + 1
        if f.create then return f.create() end
        local settings = {}
        for key, value in pairs(f.source:getDevelopSettings()) do settings[key] = value end
        if f.badInheritance then settings.Contrast2012 = 12 end
        local copy = helper.fakePhoto({ id = f.created + 10, isVirtualCopy = true,
            masterPhoto = f.source, developSettings = settings })
        function copy:applyDevelopSettings(values)
            assert.is_true(helper.insideWriteGate)
            if f.reject then return false end
            for key, value in pairs(values) do settings[key] = value end
        end
        f.active, f.selection = copy, { copy }
        if f.onCreate then f.onCreate(copy) end
        return { copy }
    end
    local hashes, count = {}, 0
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = { getCurrentModuleName = function() return "library" end },
        LrFileUtils = { exists = function() return f.online and "file" end },
        LrStringUtils = { encodeBase64 = function(data) return data end },
        LrDigest = { SHA256 = { digest = function(text)
            if not hashes[text] then count = count + 1 hashes[text] = string.format("%064x", count) end
            return hashes[text]
        end } },
        LrLogger = helper.defaultLrLogger(), LrPathUtils = {}, LrDevelopController = {},
        LrUUID = { generateUUID = function() return "unique" end },
        LrTasks = { pcall = pcall, sleep = function() end },
        LrSelection = {
            selectNone = function() f.active, f.selection = nil, {} end,
            removeFromCatalog = function()
                assert.are.equal(1, #f.selection)
                assert.are.equal(f.active, f.selection[1])
                assert.is_true(f.active.localIdentifier > 10)
                if f.removeFailure then error("removal blocked") end
                f.removed[#f.removed + 1] = f.active.localIdentifier
                f.active:setRawMetadata("uuid", nil)
            end,
        },
    })
    for _, name in ipairs({ "BatchReceipt", "CatalogWrite", "CheckedDevelop", "DevelopRevision",
        "DevelopSession", "HandlerCompareEdits", "HandlerDevelop", "HandlerVirtualCopies", "PhotoSummary" }) do
        package.loaded[name] = nil
    end
    package.loaded.HandlerExport = { renderJpeg = function(copy, edge, record)
        assert.are.equal(512, edge)
        assert.is_false(catalog.isInsideReadAccess())
        assert.is_true(copy.localIdentifier > 10)
        table.insert(f.renders, copy:getDevelopSettings())
        if f.onRender then f.onRender(copy, record) end
        return "jpeg"
    end }
    f.args = { photo_id = 1, variants = {
        { label = "Light", settings = { Exposure2012 = 1 } },
        { label = "Flat", settings = { Contrast2012 = 0 } },
    } }
    local handler = require 'HandlerCompareEdits'
    f.run = function()
        return handler.compare(f.args, {
            isCanceled = function() return f.cancelled end, report = function() end,
        })
    end
    return f
end

describe("compare_edits", function()
    local originalExport
    before_each(function() originalExport = package.loaded.HandlerExport end)
    after_each(function() package.loaded.HandlerExport = originalExport end)

    it("refuses trials and reference baselines before creating copies without the 14.3 removal API", function()
        local f = fixture()
        import("LrSelection").removeFromCatalog = nil
        local message = "compare_edits needs Lightroom Classic 14.3 or later"
        assert.has_error(f.run, message)
        f.args.variants, f.args.reference = nil, true
        assert.has_error(f.run, message)
        assert.are.equal(0, f.created)
        assert.are.same({}, f.renders)
        assert.are.same({ f.sibling, f.source }, f.selection)
    end)

    it("renders a reference baseline only on request and returns current slider values", function()
        local f = fixture()
        f.args.variants = nil
        assert.has_error(f.run)
        assert.are.equal(0, f.created)
        f.args.reference = true
        f.source:getDevelopSettings().Saturation = -4
        local result = f.run()
        assert.is_true(result.complete, result.error)
        assert.are.same({ Exposure2012 = 0, Saturation = -4 }, result.baseline_settings)
        assert.are.same({ f.source:getDevelopSettings() }, f.renders)
        assert.are.same({ 11 }, f.removed)
        assert.is_nil(f.source:getRawMetadata("__appliedSettings"))
    end)

    it("renders independent copies including baseline, then restores sources and multi-selection", function()
        local f = fixture()
        f.restricted = true
        local result = f.run()
        assert.is_true(result.complete, result.error)
        assert.are.same({ { Exposure2012 = 0, Contrast2012 = 7 }, { Exposure2012 = 1, Contrast2012 = 7 },
            { Exposure2012 = 0, Contrast2012 = 0 } }, f.renders)
        assert.are.same({ 11, 12, 13 }, f.removed)
        assert.are.same({ "collection" }, f.sources)
        assert.are.same({ f.sibling, f.source }, f.selection)
        assert.are.equal(f.sibling, f.active)
        assert.are.equal("Baseline", result.previews[1].label)
        assert.are.equal(f.args.photo_id, result.requested_photo_id)
        for i, preview in ipairs(result.previews) do
            assert.are.equal(1, preview.photo_id)
            assert.are.equal(result.revision, preview.revision)
            assert.are.equal(tostring(10 + i), preview.copy_id)
            assert.are.equal(result.cleanup[i].uuid, preview.copy_uuid)
        end
        assert.are.same({ Exposure2012 = 1 }, result.previews[2].settings)
        assert.are.equal("at_render", result.previews[2].freshness)
        assert.are.same(f.renders[1], result.baseline_settings)
        assert.are.same(result.baseline_settings, f.source:getDevelopSettings())
        assert.is_nil(f.source:getRawMetadata("__appliedSettings"))
        assert.is_false(f.catalog.getQueriedInsideReadAccess())
    end)

    it("preflights all patches, the original and AI state before creation", function()
        local f = fixture()
        f.args.variants[2].settings = { MaskGroupBasedCorrections = {} }
        assert.has_error(f.run)
        f.args.variants[2].settings = { Exposure2012 = "bad" }
        assert.has_error(f.run)
        f.args.variants[2].settings = { Contrast2012 = 4 }
        f.online = false
        assert.has_error(f.run, "Original file unavailable")
        f.online = true
        f.source:getDevelopSettings().MaskGroupBasedCorrections = { { CorrectionMasks = {
            { What = "Mask/Image", MaskDigest = "computed" },
        } } }
        assert.has_error(f.run, "Cannot compare photos with AI masks")
        assert.are.equal(0, f.created)
    end)

    it("stops at cancellation and still removes the in-flight copy", function()
        local f = fixture()
        f.active, f.selection = nil, {}
        f.onRender = function() f.cancelled = true end
        local result = f.run()
        assert.is_true(result.cancelled)
        assert.is_false(result.complete)
        assert.are.same({ 11 }, f.removed)
        assert.is_nil(f.active)
    end)

    it("recovers after a failed export without a cache fallback", function()
        local f = fixture()
        f.onRender = function() error("render failed") end
        local result = f.run()
        assert.matches("render failed", result.error)
        assert.are.same({}, result.previews)
        assert.are.same({ 11 }, f.removed)
        assert.is_true(result.view_restored)
        f.onRender = nil
        assert.is_true(f.run().complete)
    end)

    it("refuses an unverified edit or a different inherited baseline", function()
        local f = fixture()
        f.reject = true
        assert.is_false(f.run().complete)
        assert.are.same({ 11, 12 }, f.removed)
        f.badInheritance = true
        assert.matches("inherit", f.run().error)
        assert.are.equal(1, #f.renders)
    end)

    it("never deletes a source, existing copy or changed identity", function()
        local f = fixture()
        for _, photo in ipairs({ f.source, f.sibling }) do
            f.create = function() return { photo } end
            assert.is_false(f.run().cleanup[1].removed)
        end
        f.create = nil
        f.onRender = function(copy) copy:setRawMetadata("uuid", "another") end
        local result = f.run()
        assert.is_false(result.complete)
        assert.matches("ownership", result.cleanup[1].error)
        assert.are.same({}, f.removed)
    end)

    it("discloses both failed cleanup and failed restoration", function()
        local f = fixture()
        f.removeFailure, f.restoreFailure = true, true
        f.onRender = function(_, record) record.render_folder = "/leftover" end
        local result = f.run()
        assert.is_false(result.complete)
        assert.is_false(result.view_restored)
        assert.matches("restore", result.view_error)
        assert.are.equal("11", result.cleanup[1].copy_id)
        assert.are.equal("/leftover", result.cleanup[1].render_folder)
        assert.matches("removal blocked", result.cleanup[1].error)
        assert.are.equal(1, f.created)
    end)
end)
