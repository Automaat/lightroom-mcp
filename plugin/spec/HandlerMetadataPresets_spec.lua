local helper = require 'spec_helper'

local uuid = "7636F391-6AAA-4010-91CB-E6A8DE564583"
local path = "C:\\Presets\\Rights.lrtemplate"

local function setup(presets, count)
    local photos, calls = {}, {}
    for i = 1, count or 1 do
        local photo = helper.fakePhoto({ id = i, path = "/" .. i .. ".jpg" })
        function photo:applyMetadataPreset(id)
            assert.is_true(helper.insideWriteGate)
            calls[#calls + 1] = { self.localIdentifier, id }
        end
        photos[i] = photo
    end
    local catalog = helper.fakeCatalog({ photos = photos })
    helper.installImport({
        LrApplication = {
            activeCatalog = function() return catalog end,
            metadataPresets = function() return presets end,
        },
    })
    package.loaded.HandlerMetadataPresets = nil
    return require 'HandlerMetadataPresets', catalog, calls
end

describe("metadata presets", function()
    it("lists sorted names and keeps SDK path and UUID identifiers opaque", function()
        local handler = setup({ Rights = path, Author = uuid })
        assert.are.same({ count = 2, presets = {
            { name = "Author", id = uuid }, { name = "Rights", id = path },
        } }, handler.listMetadataPresets())
        assert.are.equal(0, setup({}).listMetadataPresets().count)
    end)

    it("applies by name or listed id once per resolved photo and reports missing selectors", function()
        local handler, catalog, calls = setup({ Rights = path, Author = uuid }, 2)
        local result = handler.applyMetadataPreset({ photo_ids = { "/2.jpg", 1, "2", 99 }, preset_name = "Rights" })
        assert.are.equal(2, result.applied)
        assert.are.same({ "99" }, result.missing)
        assert.are.equal(path, result.preset.id)
        handler.applyMetadataPreset({ photo_ids = { 1 }, preset_id = uuid })
        assert.are.same({ { 2, path }, { 1, path }, { 1, uuid } }, calls)
        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("rejects unknown, stale, ambiguous or non-exact selectors before writing", function()
        local presets = { Author = uuid, Rights = path, RIGHTS = "/other.lrtemplate" }
        local handler, catalog, calls = setup(presets)
        handler.listMetadataPresets()
        presets.Author = nil
        for _, args in ipairs({
            {}, { preset_id = uuid }, { preset_id = "/arbitrary.lrtemplate" }, { preset_name = "Right" },
            { preset_name = "Rights" }, { preset_id = path, preset_name = "Rights" }, { preset_id = " " },
        }) do
            args.photo_ids = { 1 }
            assert.has_error(function() handler.applyMetadataPreset(args) end)
        end
        for _, ids in ipairs({ {}, { false }, { 1, "" } }) do
            assert.has_error(function() handler.applyMetadataPreset({ preset_id = path, photo_ids = ids }) end)
        end
        assert.are.equal(0, catalog.getWriteAccessCount())
        handler.applyMetadataPreset({ preset_id = path, photo_ids = { 1 } })
        assert.are.same({ { 1, path } }, calls)
    end)

    it("cancels before the first transaction or after a committed chunk", function()
        local handler, catalog, calls = setup({ Author = uuid }, 51)
        local args = { photo_ids = {}, preset_name = "Author" }
        for i = 1, 51 do args.photo_ids[i] = i end
        local context = { isCanceled = function() return true end }
        assert.are.equal(0, handler.applyMetadataPreset(args, context).applied)
        context.isCanceled = function() return #calls > 0 end
        local result = handler.applyMetadataPreset(args, context)
        assert.is_true(result.cancelled)
        assert.are.equal(50, result.applied)
        assert.are.equal(50, #calls)
        assert.are.equal(1, catalog.getWriteAccessCount())
    end)
end)
