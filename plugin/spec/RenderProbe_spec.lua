local helper = require 'spec_helper'
local JSON = require 'JSON'

local function fixture()
    local root = "/private/test/lrmcp-616-abcdef"
    local path = root .. "/render616.lrcat"
    local settings = { Exposure2012 = 0.5, Contrast2012 = 10 }
    local photo = helper.fakePhoto({ id = 7, uuid = "chart-id", path = root .. "/chart.png",
        isVirtualCopy = false, orientation = "AB", developSettings = settings })
    local catalog = helper.fakeCatalog({ path = path, photos = { photo } })
    local f = { build = "202611171809", photo = photo, settings = settings, calls = {}, catalog = catalog,
        marker = { catalogPath = path, render616 = { chart = { id = 7, uuid = "chart-id" } } } }
    local function step(name)
        table.insert(f.calls, name)
        if f.fail == name then error(name) end
    end
    local negative = {}
    function negative:isFinalQuality() return not f.preview end
    function negative:invalidateReference() step("release") end
    function negative:makeParametersFromSettings(input)
        f.input = input
        return "params"
    end
    function negative:renderToJPEGBlob(options)
        step("render")
        f.options = options
        if f.onRender then f.onRender() end
        return "\255\216mock", f.width or 512, 410
    end
    function photo:requestJpegThumbnail(_, _, callback)
        step("request")
        f.callback = callback
        if f.immediate then callback("cached") end
        local request = {
            requestSet = { loadNegativeInfo = function()
                step("load")
                if f.changed then f.marker.catalogPath = "changed" end
                if not f.cold then return { negative = negative } end
            end },
            cancel = function() step("cancel") return f.cancelResult end,
        }
        if f.noCancel then request.cancel = nil end
        return request
    end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end,
            versionTable = function() return { build = f.build } end },
        LrFileUtils = { readFile = function() return JSON:encode(f.marker) end },
        LrTasks = { pcall = pcall, sleep = function()
            f.sleeps = (f.sleeps or 0) + 1
            if f.onSleep then f.onSleep() end
        end },
        LrPathUtils = {}, LrLogger = helper.defaultLrLogger(),
        LrStringUtils = { encodeBase64 = function() return "encoded" end },
    })
    f.bind = dofile("tests/e2e/live/RenderProbe.lua")
    f.run = f.bind(root)
    return f
end

describe("isolated render experiment", function()
    it("keeps the private result separate from an immediate callback", function()
        local f = fixture()
        f.noCancel, f.immediate = true, true
        local result = f.run({ fixture = "chart" })
        assert.are.equal("callback", result.requestCleanup)
        assert.are.equal("candidate", result.outcome)
        assert.is_nil(f.sleeps)
    end)

    it("waits for an uncancellable request and records a thumbnail error separately", function()
        local f = fixture()
        f.noCancel, f.cold = true, true
        f.onSleep = function() f.callback(nil, "error loading thumb") end
        local result = f.run({ fixture = "chart" })
        assert.are.equal("no_negative", result.outcome)
        assert.are.equal("error loading thumb", result.thumbnailError)
        assert.are.equal("callback", result.requestCleanup)
        assert.are.equal(1, f.sleeps)
    end)

    it("discards pixels on timeout even when the callback arrives later", function()
        local f = fixture()
        f.noCancel = true
        local result = f.run({ fixture = "chart" })
        assert.are.equal(200, f.sleeps)
        f.callback("late")
        assert.are.equal("cleanup_failed", result.outcome)
        assert.is_nil(result.jpeg)
        assert.are.same({ "request", "load", "render", "release" }, f.calls)
    end)

    it("uses saved values or overrides one key in a separate table", function()
        local f = fixture()
        assert.are.equal("candidate", f.run({ fixture = "chart" }).outcome)
        assert.are.equal(0.5, f.input.Exposure2012)
        local result = f.run({ fixture = "chart", exposure = -1 })
        assert.are.equal("encoded", result.jpeg)
        assert.are.equal(0.5, result.before.exposure)
        assert.are.same(result.before, result.after)
        assert.are.same({ Exposure2012 = -1, Contrast2012 = 10 }, f.input)
        assert.are.equal(0.5, f.settings.Exposure2012)
        assert.are.equal("AB", f.options.orientation)
        assert.are.equal("params", f.options.parameters)
    end)

    it("refuses other builds, markers, sources and patches before requesting pixels", function()
        local f = fixture()
        local function run() f.run({ fixture = "chart" }) end
        assert.has_error(function() f.run({ fixture = "chart", exposure = 5 }) end)
        assert.has_error(function() f.run({ fixture = "other" }) end)
        f.build = "different"
        assert.has_error(run)
        f.build = "202611171809"
        f.photo:setRawMetadata("isVirtualCopy", true)
        assert.has_error(run)
        f.photo:setRawMetadata("isVirtualCopy", false)
        f.marker.render616.chart.uuid = "other"
        assert.has_error(run)
        f.marker.render616.chart.uuid = "chart-id"
        f.marker.catalogPath = "other"
        assert.has_error(run)
        assert.are.same({}, f.calls)
    end)

    it("rejects a different open catalog or photo path even with matching IDs", function()
        local f = fixture()
        assert.has_error(function() f.bind("/private/test") end)
        function f.catalog:getPath() return "/other/render616.lrcat" end
        assert.has_error(function() f.run({ fixture = "chart" }) end, "wrong catalog")
        assert.are.same({}, f.calls)
        f = fixture()
        f.photo:setRawMetadata("path", "/other/chart.png")
        assert.has_error(function() f.run({ fixture = "chart" }) end, "wrong source")
        assert.are.same({}, f.calls)
    end)

    it("reports a change during rendering separately from the input", function()
        local f = fixture()
        f.onRender = function() f.settings.Exposure2012 = 0.75 end
        local result = f.run({ fixture = "chart", exposure = -1 })
        assert.are.equal(0.5, result.before.exposure)
        assert.are.equal(-1, result.inputExposure)
        assert.are.equal(0.75, result.after.exposure)
    end)

    it("releases a negative even on a marker switch", function()
        local f = fixture()
        f.changed = true
        assert.has_error(function() f.run({ fixture = "chart" }) end)
        assert.are.same({ "request", "load", "release", "cancel" }, f.calls)
    end)

    for _, case in ipairs({
        { "cold", true, "no_negative", { "request", "load", "cancel" } },
        { "preview", true, "not_final", { "request", "load", "release", "cancel" } },
        { "fail", "load", "error", { "request", "load", "cancel" } },
        { "fail", "render", "error" },
        { "width", 513, "error" },
        { "fail", "release", "cleanup_failed" },
        { "fail", "cancel", "cleanup_failed" },
        { "cancelResult", false, "cleanup_failed" },
    }) do
        it("discards pixels on " .. case[1] .. "=" .. tostring(case[2]), function()
            local f = fixture()
            f[case[1]] = case[2]
            local result = f.run({ fixture = "chart" })
            assert.are.equal(case[3], result.outcome)
            assert.is_nil(result.jpeg)
            assert.are.same(case[4] or { "request", "load", "render", "release", "cancel" }, f.calls)
        end)
    end
end)
