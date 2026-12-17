local helper = require 'spec_helper'
local ImageFrame = require 'ImageFrame'

local function setup(photos, version, sleep)
    local catalog = helper.fakeCatalog({ photos = photos })
    catalog.setSelectedPhotos = function() error("selection changed") end
    helper.installImport({
        LrApplication = {
            activeCatalog = function() return catalog end,
            versionTable = function() return version or { major = 16, minor = 0 } end,
        },
        LrTasks = { pcall = pcall, yield = function() end, sleep = sleep or function() end },
    })
    package.loaded.HandlerRotation = nil
    return require 'HandlerRotation', catalog
end

local function statuses(result)
    local values = {}
    for i, row in ipairs(result.results) do values[i] = row.status end
    return values
end

describe("rotate_photos", function()
    local orientations = { "AB", "BA", "CD", "DC", "CB", "BC", "AD", "DA" }
    for _, orientation in ipairs(orientations) do
        for _, direction in ipairs({ "left", "right" }) do
            it("checks a displayed " .. direction .. " turn from " .. orientation, function()
                local meta = { id = 1, orientation = orientation, developSettings = { CropAngle = 9 } }
                local photo = helper.fakePhoto(meta)
                local calls = 0
                -- Derive the target independently from the displayed corner coordinates.
                local x, y = ImageFrame.fromOrientation(orientation).toDisplayed(0.25, 0.125)
                if direction == "right" then x, y = 1 - y, x else x, y = y, 1 - x end
                local target
                for _, candidate in ipairs(orientations) do
                    local u, v = ImageFrame.fromOrientation(candidate).toDisplayed(0.25, 0.125)
                    if x == u and y == v then target = candidate end
                end
                photo[direction == "left" and "rotateLeft" or "rotateRight"] = function()
                    calls = calls + 1
                    meta.orientation = target
                end
                local handler = setup({ photo }, { major = 11, minor = 4 })
                local result = handler.rotate({ photo_ids = { 1 }, direction = direction })
                assert.same({ success = true, complete = true, results = {
                    { id = "1", status = "rotated", before = orientation, after = target },
                } }, result)
                assert.equals(1, calls)
                assert.is_nil(meta.__appliedSettings)
                assert.equals(9, meta.developSettings.CropAngle)
            end)
        end
    end

    it("resolves aliases once and does not rotate a master when its copy was requested", function()
        local master = helper.fakePhoto({ id = 1, path = "/shared", orientation = "AB" })
        local copy = helper.fakePhoto({ id = 2, path = "/shared", masterPhoto = master, orientation = "AB" })
        master:setRawMetadata("virtualCopies", { copy })
        local other = helper.fakePhoto({ id = 3, path = "/other", orientation = "AB" })
        function copy:rotateLeft() self:setRawMetadata("orientation", "DA") end
        other.rotateLeft = copy.rotateLeft
        local handler, catalog = setup({ master, copy, other })
        assert.has_error(function()
            handler.rotate({ photo_ids = { 3, "/shared" }, direction = "left" })
        end)
        assert.equals("AB", other:getRawMetadata("orientation"))
        local result = handler.rotate({ photo_ids = { 2, "2", "/other", 3 }, direction = "left" })
        assert.same({ "rotated", "duplicate", "rotated", "duplicate" }, statuses(result))
        assert.is_true(result.success)
        assert.equals("AB", master:getRawMetadata("orientation"))
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("isolates failed, unchanged and wrong turns without repeating a command", function()
        local photos, calls = {}, 0
        for i = 1, 6 do
            photos[i] = helper.fakePhoto({ id = i, orientation = "AB" })
            photos[i].rotateRight = function(self)
                calls = calls + 1
                if i == 1 then return end
                self:setRawMetadata("orientation", i == 2 and "DA" or "BC")
                if i == 3 then error("SDK failure") end
            end
        end
        photos[4]:setRawMetadata("orientation", "??")
        photos[5]:setRawMetadata("fileFormat", "VIDEO")
        local handler = setup(photos)
        local result = handler.rotate({ photo_ids = { 1, 1, 2, 3, 4, 5, 6, 99 }, direction = "right" })
        assert.same({ "failed", "duplicate", "failed", "failed", "failed", "unsupported_video", "rotated", "missing" },
            statuses(result))
        assert.equals(4, calls)
        assert.equals("AB", result.results[1].after)
        assert.equals("DA", result.results[3].after)
        assert.equals("BC", result.results[4].after)
        assert.matches("SDK failure", result.results[4].error)
        assert.is_true(result.complete)
        assert.is_false(result.success)
    end)

    it("finishes read-back before honoring cancellation and rejects an overlapping turn", function()
        local photo = helper.fakePhoto({ id = 1, orientation = "AB" })
        local nextPhoto = helper.fakePhoto({ id = 2, orientation = "AB" })
        local cancelled, nested, handler, progress = false
        function photo:rotateRight() cancelled = true end
        handler = setup({ photo, nextPhoto }, nil, function()
            nested = handler.rotate({ photo_ids = { 1 }, direction = "left" })
            photo:setRawMetadata("orientation", "BC")
        end)
        local result = handler.rotate({ photo_ids = { 1, 2 }, direction = "right" }, {
            isCanceled = function() return cancelled end,
            report = function(_, i) progress = i end,
        })
        assert.matches("in progress", nested.results[1].error)
        assert.same({ "rotated", "not_attempted" }, statuses(result))
        assert.equal(1, progress)
        assert.is_false(result.complete)
        assert.is_false(result.success)
    end)

    it("rejects unsafe runtimes and malformed batches before any turn", function()
        local photo = helper.fakePhoto({ id = 1, orientation = "AB" })
        local calls = 0
        function photo:rotateRight() calls = calls + 1 end
        for _, version in ipairs({ {}, { major = 10, minor = 5 }, { major = 11, minor = 3 } }) do
            local handler = setup({ photo }, version)
            assert.has_error(function() handler.rotate({ photo_ids = { 1 }, direction = "right" }) end)
        end
        local handler = setup({ photo })
        local ids = {}
        for i = 1, 101 do ids[i] = 1 end
        for _, invalid in ipairs({ {}, ids, { 1, false }, { 1, " " } }) do
            assert.has_error(function() handler.rotate({ photo_ids = invalid, direction = "right" }) end)
        end
        assert.has_error(function() handler.rotate({ photo_ids = { 1 }, direction = "down" }) end)
        assert.equals(0, calls)
    end)
end)
