local helper = require 'spec_helper'

local function leafName(path)
    return path:match("([^/\\]+)$")
end

local function removeExtension(name)
    return (name:gsub("%.[^%.]*$", ""))
end

local function setup(path, version, missing)
    local sdk = setmetatable({}, { __index = function(_, key)
        if key == missing then return nil end
        return function() error("unexpected SDK call " .. key) end
    end })
    helper.installImport({
        LrApplication = {
            activeCatalog = function()
                return {
                    getPath = function() return path end,
                    deleteAllEmptyMasks = sdk.deleteAllEmptyMasks,
                    createVirtualCopies = sdk.createVirtualCopies,
                }
            end,
            versionTable = function() return version end,
        },
        LrPathUtils = { leafName = leafName, removeExtension = removeExtension },
        LrDevelopController = sdk,
        LrSelection = sdk,
    })
    package.loaded.HandlerCatalog = nil
    return require 'HandlerCatalog'
end

describe("HandlerCatalog.getCatalogInfo", function()
    it("returns the catalog path, its name and the Lightroom version", function()
        local handler = setup("/Users/me/Pictures/Lightroom/My Catalog.v2.lrcat",
            { major = 15, minor = 6, revision = 1, build = 202512041021, display = "15.6.1" })
        local result = handler.getCatalogInfo({})
        assert.are.equal("/Users/me/Pictures/Lightroom/My Catalog.v2.lrcat", result.path)
        assert.are.equal("My Catalog.v2", result.name)
        assert.are.same({ major = 15, minor = 6, revision = 1, build = 202512041021 }, result.lightroom_version)
        assert.are.same(require('Info').VERSION, result.plugin_version)
        assert.is_true(result.capabilities.depth_range.available)
        assert.is_true(result.capabilities.depth_range.photo_requirements.device_depth)
        assert.are.same({ "15.4" }, result.capabilities.mask_geometry.photo_requirements.process_versions)
    end)

    it("keeps the depth exception separate from the geometry gate across patch releases", function()
        local caps = setup("/c/a.lrcat", { major = 16, minor = 0, revision = 1 }).getCatalogInfo().capabilities
        assert.is_true(caps.mask_geometry.available)
        assert.is_false(caps.depth_range.available)
        assert.are.same({ "15.6" }, caps.depth_range.tested_versions)
        assert.are.equal("untested_version", caps.depth_range.reason)
        local later = setup("/c/a.lrcat", { major = 16, minor = 1 }).getCatalogInfo().capabilities
        assert.is_false(later.mask_geometry.available)
        assert.is_false(later.depth_range.available)
        assert.is_true(later.list_masks.available)
    end)

    it("gates versions even when calls exist", function()
        local caps = setup("/c/a.lrcat", { major = 13, minor = 2 }).getCatalogInfo().capabilities
        assert.is_true(caps.mask_point_color.available)
        assert.is_false(caps.lens_blur.available)
        assert.are.equal("13.3", caps.lens_blur.minimum)
        assert.is_false(caps.apply_denoise.available)
        assert.is_false(caps.delete_empty_masks.available)
        assert.is_false(caps.remove_photos_from_catalog.available)
        assert.is_false(caps.spots.available)
    end)

    it("checks required calls without executing them or inspecting a photo", function()
        local version = { major = 15, minor = 6 }
        local caps = setup("/c/a.lrcat", version, "selectMask").getCatalogInfo().capabilities
        for _, key in ipairs({ "list_masks", "mask_geometry", "depth_range", "mask_curves", "mask_point_color" }) do
            assert.is_false(caps[key].available)
            assert.are.equal("missing_call", caps[key].reason)
            assert.are.equal("selectMask", caps[key].call)
        end
        assert.is_true(caps.point_color.available)
        assert.are.equal("Version 3", caps.point_color.photo_requirements.minimum_process_version_label)
        assert.is_true(caps.lens_blur.available)
        for key, name in pairs({
            spots = "goToRemove", apply_denoise = "changeDenoiseAmount", lens_blur = "setLensBlurBokeh",
            set_process_version = "setProcessVersion", delete_empty_masks = "deleteAllEmptyMasks",
            point_color = "getProcessVersion", mask_point_color = "addPointColorSwatch", remove_photos_from_catalog = "removeFromCatalog",
            create_virtual_copies = "createVirtualCopies",
        }) do
            local feature = setup("/c/a.lrcat", version, name).getCatalogInfo().capabilities[key]
            assert.are.same({ false, name }, { feature.available, feature.call })
        end
    end)

    it("names a Windows catalog from its leaf", function()
        local handler = setup("C:\\Users\\me\\Lightroom\\Scratch.lrcat", { major = 16, minor = 0, revision = 0, build = 1 })
        local result = handler.getCatalogInfo(nil)
        assert.are.equal("C:\\Users\\me\\Lightroom\\Scratch.lrcat", result.path)
        assert.are.equal("Scratch", result.name)
    end)

    it("leaves unknown version fields out", function()
        local handler = setup("/c/Test.lrcat", nil)
        local result = handler.getCatalogInfo({})
        assert.are.same({}, result.lightroom_version)
        assert.is_false(result.capabilities.mask_geometry.available)
        assert.are.equal("unknown_version", result.capabilities.list_masks.reason)
    end)

    it("fails when Lightroom returns an empty path", function()
        local handler = setup("", { major = 15 })
        assert.has_error(function() handler.getCatalogInfo({}) end,
            "Lightroom returned no path for the open catalog")
    end)

    it("fails when Lightroom returns no path", function()
        local handler = setup(nil, { major = 15 })
        assert.has_error(function() handler.getCatalogInfo({}) end,
            "Lightroom returned no path for the open catalog")
    end)
end)
