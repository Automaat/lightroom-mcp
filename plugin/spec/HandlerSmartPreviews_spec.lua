local helper = require 'spec_helper'

local function setup(photos)
    local catalog = helper.fakeCatalog({ photos = photos })
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrTasks = { pcall = pcall, yield = function() end },
        LrFileUtils = { exists = function(path)
            if path == "/denied" then error("permission denied") end
            if path == "/offline" then return false end
            return "file"
        end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.HandlerSmartPreviews = nil
    package.loaded.HandlerMetadata = nil
    return require 'HandlerSmartPreviews', require 'HandlerMetadata', catalog
end

local function statuses(result)
    local values = {}
    for i, row in ipairs(result.results) do values[i] = row.status end
    return values
end

local info = { smartPreviewPath = "/preview.dng", smartPreviewSize = 123 }

describe("Smart Previews", function()
    it("reads hints only on request, outside the gate, independently of the original path", function()
        local photo = helper.fakePhoto({ id = 1, path = "/offline", smartPreviewInfo = info })
        local video = helper.fakePhoto({ id = 2, path = "/clip", fileFormat = "VIDEO" })
        local denied = helper.fakePhoto({ id = 3, path = "/denied", smartPreviewInfo = {} })
        local _, metadata, catalog = setup({ photo, video, denied })
        local reads = 0
        function photo:checkPhotoAvailability()
            reads = reads + 1
            assert.is_false(catalog.isInsideReadAccess())
            return true
        end
        function denied:checkPhotoAvailability() error("unknown") end
        assert.is_nil(metadata.getPhotoMetadata({ photo_id = 1 }).availability)
        assert.equals(0, reads)
        local result = metadata.getPhotoMetadata({ photo_ids = { 1, 2, 3, 1 }, sections = { "availability" } })
        assert.same({ original = "offline", smartPreview = "present", smartPreviewInfo = info,
            lightroomHint = "online" }, result.photos[1].availability)
        assert.equals("unsupported_video", result.photos[2].availability.smartPreview)
        assert.same({ original = "unknown", smartPreview = "absent", lightroomHint = "unknown" },
            result.photos[3].availability)
        assert.same(result.photos[1].availability, result.photos[4].availability)
        assert.equals(1, reads)
    end)

    it("isolates failed attempts and reports every selector in order", function()
        local existing = helper.fakePhoto({ id = 1, path = "/offline", smartPreviewInfo = info })
        local offline = helper.fakePhoto({ id = 2, path = "/offline", smartPreviewInfo = {} })
        local video = helper.fakePhoto({ id = 3, path = "/video", fileFormat = "VIDEO" })
        local bad = helper.fakePhoto({ id = 4, path = "/bad", smartPreviewInfo = {} })
        local good = helper.fakePhoto({ id = 5, path = "/good", smartPreviewInfo = {} })
        function bad:buildSmartPreview() error("disk full") end
        function good:buildSmartPreview() return "created" end
        local handler = setup({ existing, offline, video, bad, good })
        local result = handler.build({ photo_ids = { 1, 2, 3, 4, "/good", 5, 6 } })
        assert.same({ "existed", "offline", "unsupported_video", "failed", "created", "duplicate", "missing" },
            statuses(result))
        assert.matches("disk full", result.results[4].error)
        assert.is_true(result.complete)
        assert.is_false(result.success)
    end)

    it("stops between photos and never reports an unattempted build as failed", function()
        local photos, calls = {}, 0
        for i = 1, 3 do
            photos[i] = helper.fakePhoto({ id = i, path = "/" .. i, smartPreviewInfo = {} })
            photos[i].buildSmartPreview = function() calls = calls + 1; return "created" end
        end
        local handler = setup(photos)
        local result = handler.build({ photo_ids = { 1, 2, 3 } }, {
            isCanceled = function() return calls > 0 end,
            report = function() end,
        })
        assert.same({ "created", "not_attempted", "not_attempted" }, statuses(result))
        assert.equals(1, calls)
        assert.is_false(result.complete)
        assert.is_false(result.success)
    end)

    it("requires literal confirmation and never deletes an absent or unknown preview", function()
        local photos, calls = {}, 0
        for i, preview in ipairs({ info, {}, { unexpected = true }, info }) do
            photos[i] = helper.fakePhoto({ id = i, smartPreviewInfo = preview })
            photos[i].deleteSmartPreview = function()
                calls = calls + 1
                if calls == 1 then return "deleted" end
                return "failed", "busy"
            end
        end
        local handler = setup(photos)
        for _, confirm in ipairs({ false, "true", 1 }) do
            assert.has_error(function() handler.remove({ photo_ids = { 1 }, confirm = confirm }) end)
        end
        assert.equals(0, calls)
        local result = handler.remove({ photo_ids = { 1, 2, 3, 4 }, confirm = true })
        assert.same({ "deleted", "absent", "unknown", "failed" }, statuses(result))
        assert.equals("busy", result.results[4].error)
        assert.equals(2, calls)
    end)
end)
