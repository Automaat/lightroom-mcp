local helper = require 'spec_helper'

local function setup()
    _G._PLUGIN = { id = 'com.lightroom.mcp' }
    local birds = helper.fakeKeyword('Birds')
    local duck = helper.fakeKeyword('Mallard', { parent = birds })
    local existing = helper.fakeKeyword('Wildlife')
    local meta = { id = 1, editCount = 0, lastEditTime = 3.125, keywords = { existing },
        rating = 5, pickStatus = -1, colorNameForLabel = 'red' }
    local photos = { helper.fakePhoto(meta), helper.fakePhoto({ id = 2, editCount = 1 }) }
    local catalog = helper.fakeCatalog({ photos = photos, keywords = { existing, birds } })
    local fields = { {}, {} }
    for i, photo in ipairs(photos) do
        photo.getPropertyForPlugin = function(_, _, key) return fields[i][key] end
        photo.setPropertyForPlugin = function(_, plugin, key, value)
            assert.is_true(helper.insideWriteGate)
            assert.are.equal(_PLUGIN, plugin)
            fields[i][key] = value
        end
    end
    helper.installImport({ LrApplication = { activeCatalog = function() return catalog end } })
    package.loaded.HandlerSearch = nil
    package.loaded.HandlerAiMetadata = nil
    local handler = require 'HandlerAiMetadata'
    local args = { approve = true, catalog_id = string.rep('a', 64), selections = {
        { uuid = 'uuid-1', id = 1, editCount = 0, lastEditTime = 3.125, keyword = 'Birds|Mallard' },
        { uuid = 'uuid-2', id = 2, editCount = 1, score = 0 },
    } }
    return function() return handler.applySuggestions(args) end, args, meta, fields, catalog, duck, handler
end

describe('approved photo suggestions', function()
    it('checks exact paths before preview and again after a rename', function()
        local apply, args, meta, _, catalog, duck, handler = setup()
        local request = { catalog_id = args.catalog_id, allow_processing = true, uuids = { 'uuid-1' } }
        for _, path in ipairs({ 'birds|mallard', 'Birds|Missing', 'Mallard' }) do
            request.species = { path }
            assert.has_error(function() handler.previewSuggestions(request) end, 'Missing keyword path')
        end
        request.species = { 'Birds|Mallard' }
        local page = handler.previewSuggestions(request)
        assert.is_true(page.paths_checked)
        assert.are.equal('uuid-1', page.photos[1].uuid)
        assert.are.equal(0, catalog.getWriteAccessCount())
        duck:setAttributes({ keywordName = 'Renamed' })
        assert.has_error(apply, 'Missing keyword path')
        assert.is_nil(meta.__addedKeywords)
    end)

    it('adds only the existing child and writes only the selected private score', function()
        local apply, args, meta, fields, catalog, duck = setup()
        fields[1].aiReason = 'prior decision'
        assert.are.same(args.selections, apply().applied)
        assert.are.same({ { aiReason = 'prior decision' }, { aiScore = '0' } }, fields)
        assert.are.same({ duck }, meta.__addedKeywords)
        assert.are.equal('Birds', duck:getParent():getName())
        assert.are.equal('Wildlife', meta.keywords[1]:getName())
        assert.is_nil(meta.__removedKeywords)
        assert.are.same({ 5, -1, 'red' }, { meta.rating, meta.pickStatus, meta.colorNameForLabel })
        assert.is_false(catalog.getQueriedInsideWriteAccess())
        assert.are.equal(1, catalog.getWriteAccessCount())
    end)

    it('refuses the whole selection before modifying the first photo', function()
        for _, change in ipairs({
            function(a) a.approve = false end,
            function(a) a.catalog_id = string.rep('b', 64) end,
            function(a) a.selections[2].uuid = 'unknown' end,
            function(a) a.selections[2].uuid = 'uuid-1' end,
            function(a) a.selections[2].id = 3 end,
            function(a) a.selections[2].editCount = 0 end,
            function(a) a.selections[1].lastEditTime = nil end,
            function(a) a.selections[2].keyword = 'Birds|Missing' end,
            function(a) a.selections[2].keyword = 'Mallard' end,
            function(a) a.selections[2].score = 101 end,
            function(_, fields) fields[2].aiReason = 'keep' end,
            function(_, fields) fields[2].aiScore = '70' end,
        }) do
            local apply, args, meta, fields = setup()
            change(args, fields)
            assert.has_error(apply)
            assert.is_nil(meta.__addedKeywords)
            assert.are_not.equal('0', fields[2].aiScore)
        end
    end)
end)
