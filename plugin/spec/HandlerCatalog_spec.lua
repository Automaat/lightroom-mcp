local helper = require 'spec_helper'

local function leafName(path)
    return path:match("([^/\\]+)$")
end

local function removeExtension(name)
    return (name:gsub("%.[^%.]*$", ""))
end

local function setup(path, version)
    helper.installImport({
        LrApplication = {
            activeCatalog = function()
                return { getPath = function() return path end }
            end,
            versionTable = function() return version end,
        },
        LrPathUtils = { leafName = leafName, removeExtension = removeExtension },
    })
    package.loaded.HandlerCatalog = nil
    return require 'HandlerCatalog'
end

describe("HandlerCatalog.getCatalogInfo", function()
    it("returns the catalog path, its name and the Lightroom version", function()
        local handler = setup("/Users/me/Pictures/Lightroom/My Catalog.v2.lrcat",
            { major = 15, minor = 6, revision = 1, build = 202512041021, display = "15.6.1" })
        assert.are.same({
            path = "/Users/me/Pictures/Lightroom/My Catalog.v2.lrcat",
            name = "My Catalog.v2",
            lightroom_version = { major = 15, minor = 6, revision = 1, build = 202512041021 },
        }, handler.getCatalogInfo({}))
    end)

    it("names a Windows catalog from its leaf", function()
        local handler = setup("C:\\Users\\me\\Lightroom\\Scratch.lrcat", { major = 16, minor = 0, revision = 0, build = 1 })
        local result = handler.getCatalogInfo(nil)
        assert.are.equal("C:\\Users\\me\\Lightroom\\Scratch.lrcat", result.path)
        assert.are.equal("Scratch", result.name)
    end)

    it("leaves unknown version fields out", function()
        local handler = setup("/c/Test.lrcat", nil)
        assert.are.same({}, handler.getCatalogInfo({}).lightroom_version)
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
