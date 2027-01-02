local helper = require 'spec_helper'

local BUILD = { major = 16, minor = 1, revision = 0, build = 202612111216 }
local BOUNDS_RIGHT, BOUNDS_BOTTOM = 6000, 4000

local function enhance()
    return { Name = "Enhance", FilterID = 1, CompressedSettings = "D40", Images = { { GlobalInputDigest = "d" } } }
end

local function dust(images)
    local entry = { Name = "Dust Removal", FilterID = 6, CompressedSettings = "X" }
    if images then
        entry.Images = {}
        for i = 1, images do entry.Images[i] = { LocalInputDigest = tostring(i) } end
    end
    return entry
end

local function skyMask(digest)
    return { { What = "Correction", CorrectionMasks = { { What = "Mask/Image", MaskDigest = digest } } } }
end

-- spec.finds: areas Lightroom detects (0 drops the filter), nil keeps it pending.
local function dustPhoto(id, spec)
    spec = spec or {}
    local settings = { ProcessVersion = spec.process or "15.4", FilterList = spec.filterList,
        MaskGroupBasedCorrections = spec.masks }
    local photo = helper.fakePhoto({ id = id, fileFormat = spec.format or "RAW",
        dimensions = { width = BOUNDS_RIGHT, height = BOUNDS_BOTTOM } })
    photo.calls = { writes = {}, updates = 0 }
    photo.getDevelopSettings = function() return settings end
    photo.applyDevelopSettings = function(_, values)
        photo.calls.writes[#photo.calls.writes + 1] = values
        if not spec.ignoresWrites then settings.FilterList = values.FilterList end
    end
    photo.updateAISettings = function()
        photo.calls.updates = photo.calls.updates + 1
        if spec.onUpdate then spec.onUpdate(settings) end
        if spec.updateError then error(spec.updateError) end
        if spec.finds == nil then return end
        local kept = {}
        for _, entry in ipairs(settings.FilterList.Filters) do
            if entry.Name ~= "Dust Removal" then kept[#kept + 1] = entry end
        end
        if spec.finds > 0 then kept[#kept + 1] = dust(spec.finds) end
        settings.FilterList = #kept > 0 and { Filters = kept } or {}
    end
    photo.settings = settings
    return photo
end

local function setup(photos, version)
    local clock = { now = 0 }
    local catalog = helper.fakeCatalog({ photos = photos })
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end,
            versionTable = function() return version or BUILD end },
        LrApplicationView = {}, LrDevelopController = {}, LrSelection = {},
        LrDate = { currentTime = function() return clock.now end },
        LrTasks = { pcall = pcall, yield = function() end,
            sleep = function(seconds) clock.now = clock.now + seconds end },
        LrLogger = helper.defaultLrLogger(),
    })
    for _, name in ipairs({ "HandlerDust", "DustFilter", "DevelopSession", "DevelopRevision", "CatalogWrite",
        "PhotoLookup", "PhotoSources", "RuntimeSupport", "Log" }) do package.loaded[name] = nil end
    return require 'HandlerDust', clock
end

describe("remove_dust", function()
    local mac, win
    before_each(function()
        mac, win = _G.MAC_ENV, _G.WIN_ENV
        _G.MAC_ENV, _G.WIN_ENV = true, false
    end)
    after_each(function() _G.MAC_ENV, _G.WIN_ENV = mac, win end)

    it("requests detection with the photo's bounds and counts the areas", function()
        local photo = dustPhoto(1, { finds = 16 })
        local result = setup({ photo }).remove({ photo_ids = { 1 } })
        assert.is_true(result.success)
        assert.same({ { id = "1", status = "applied", area_count = 16 } }, result.results)
        local request = photo.calls.writes[1].FilterList.Filters[1]
        assert.is_nil(request.Images)
        for _, prefix in ipairs({ "SrcBounds", "DstBounds", "SrcDefaultCropArea", "DstDefaultCropArea" }) do
            assert.same({ 0, 0, BOUNDS_BOTTOM, BOUNDS_RIGHT }, { request[prefix .. "Top"], request[prefix .. "Left"],
                request[prefix .. "Bottom"], request[prefix .. "Right"] })
        end
        assert.is_string(request["Table_" .. request.CompressedSettings])
    end)

    it("reports none_found when Lightroom drops the filter", function()
        local result = setup({ dustPhoto(1, { finds = 0 }) }).remove({ photo_ids = { 1 } })
        assert.equals("none_found", result.results[1].status)
        assert.equals(1, result.none_found)
        assert.is_true(result.success)
    end)

    it("leaves a photo with computed dust unchanged", function()
        local photo = dustPhoto(1, { finds = 9, filterList = { Filters = { dust(3) } } })
        local result = setup({ photo }).remove({ photo_ids = { 1 } })
        assert.same({ id = "1", status = "unchanged", area_count = 3 }, result.results[1])
        assert.equals(0, #photo.calls.writes + photo.calls.updates)
    end)

    it("computes an existing request without writing another", function()
        local photo = dustPhoto(1, { finds = 2, filterList = { Filters = { dust() } } })
        local result = setup({ photo }).remove({ photo_ids = { 1 } })
        assert.equals("applied", result.results[1].status)
        assert.equals(0, #photo.calls.writes)
    end)

    it("keeps Denoise and AI masks", function()
        local photo = dustPhoto(1, { finds = 12, filterList = { Filters = { enhance() } }, masks = skyMask("a"),
            onUpdate = function(settings) settings.MaskGroupBasedCorrections = skyMask("b") end })
        local result = setup({ photo }).remove({ photo_ids = { 1 } })
        assert.equals("applied", result.results[1].status)
        assert.same(enhance(), photo.settings.FilterList.Filters[1])
    end)

    it("restores the filters when Denoise changes", function()
        local photo = dustPhoto(1, { finds = 12, filterList = { Filters = { enhance() } },
            onUpdate = function(settings) settings.FilterList = { Filters = { dust() } } end })
        local result = setup({ photo }).remove({ photo_ids = { 1 } })
        assert.equals("failed", result.results[1].status)
        assert.matches("Denoise.*previous filters restored", result.results[1].reason)
        assert.same({ Filters = { enhance() } }, photo.settings.FilterList)
        assert.is_false(result.success)
    end)

    it("restores the filters when detection never runs or raises", function()
        for _, spec in ipairs({ {}, { updateError = "AI failed" } }) do
            local photo = dustPhoto(1, spec)
            local result = setup({ photo }).remove({ photo_ids = { 1 } })
            assert.equals("failed", result.results[1].status)
            assert.matches("previous filters restored", result.results[1].reason)
            assert.same({ Filters = {} }, photo.settings.FilterList)
        end
    end)

    it("does not take a refused write for a clean photo", function()
        local photo = dustPhoto(1, { ignoresWrites = true, finds = 0 })
        local result = setup({ photo }).remove({ photo_ids = { 1 } })
        assert.equals("failed", result.results[1].status)
        assert.matches("did not save the Dust setting", result.results[1].reason)
        assert.equals(0, photo.calls.updates)
    end)

    it("fails without writing on an unknown filter format", function()
        for _, list in ipairs({ { Filters = { {} } }, { Filters = {}, Extra = 1 }, { Other = {} },
            { Filters = { dust(1), dust(1) } } }) do
            local photo = dustPhoto(1, { finds = 1, filterList = list })
            local result = setup({ photo }).remove({ photo_ids = { 1 } })
            assert.matches("Unknown filter format", result.results[1].reason)
            assert.equals(0, #photo.calls.writes)
        end
    end)

    it("skips videos, old process versions, duplicates and missing photos", function()
        local photos = { dustPhoto(1, { format = "VIDEO" }), dustPhoto(2, { process = "11.0" }), dustPhoto(3, { finds = 1 }) }
        local result = setup(photos).remove({ photo_ids = { 1, 2, 3, 3, 4 } })
        local statuses = {}
        for i, row in ipairs(result.results) do statuses[i] = row.status end
        assert.same({ "skipped", "skipped", "applied", "skipped", "skipped" }, statuses)
        assert.equals(4, result.skipped)
    end)

    it("returns the photos left when the time budget runs out or the call is cancelled", function()
        local clock
        local slow = function() clock.now = clock.now + 201 end
        local handler
        handler, clock = setup({ dustPhoto(1, { finds = 1, onUpdate = slow }), dustPhoto(2, { finds = 1 }) })
        local result = handler.remove({ photo_ids = { 1, 2 } })
        assert.same({ "2" }, result.remaining_ids)
        assert.is_false(result.complete)
        assert.is_false(result.success)

        local cancelled = setup({ dustPhoto(1, { finds = 1 }) }).remove({ photo_ids = { 1 } },
            { isCanceled = function() return true end, report = function() end })
        assert.same({ "1" }, cancelled.remaining_ids)
    end)

    it("refuses untested builds before writing", function()
        local photo = dustPhoto(1, { finds = 1 })
        for _, version in ipairs({ { major = 16, minor = 1, revision = 0, build = 1 }, { major = 16, minor = 2 } }) do
            local handler = setup({ photo }, version)
            assert.has_error(function() handler.remove({ photo_ids = { 1 } }) end)
        end
        _G.MAC_ENV, _G.WIN_ENV = false, true
        local handler = setup({ photo })
        assert.has_error(function() handler.remove({ photo_ids = { 1 } }) end)
        assert.equals(0, #photo.calls.writes)
    end)

    it("bounds photo_ids", function()
        local handler = setup({})
        for _, ids in ipairs({ {}, { "" }, { true } }) do
            assert.has_error(function() handler.remove({ photo_ids = ids }) end)
        end
    end)
end)
