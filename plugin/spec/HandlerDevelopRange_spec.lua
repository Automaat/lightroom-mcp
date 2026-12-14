local helper = require 'spec_helper'

local function setup(opts)
    opts = opts or {}
    local photos = { helper.fakePhoto({ id = '1' }), helper.fakePhoto({ id = '2' }) }
    local catalog = helper.fakeCatalog({ photos = photos })
    local active, selection, module = photos[2], { photos[2] }, 'library'
    local sources = { 'collection' }
    local ranges = opts.ranges or {
        Temperature = { 2000, 50000 }, Tint = { -150, 150 }, Exposure = { -5, 5 },
    }
    local values = opts.values or { Temperature = 5500, Tint = 10, Exposure = 0.35 }
    local rangeCalls, valueActive = {}, {}
    catalog.getTargetPhoto = function() return active end
    catalog.getTargetPhotos = function() return selection end
    catalog.setSelectedPhotos = function(_, photo, selected) active, selection = photo, selected end
    catalog.getActiveSources = function() return sources end
    catalog.setActiveSources = function(_, nextSources) sources = nextSources end
    local controller = {
        getRange = function(name)
            rangeCalls[#rangeCalls + 1] = name
            if opts.throwOnUnknown and not ranges[name] then error('unknown parameter ' .. name) end
            if opts.stealOn == name then active = photos[2] end
            local range = ranges[name]
            if range then return range[1], range[2] end
            if opts.defaultRange then return -100, 100 end
        end,
        getValue = function(name)
            valueActive[#valueActive + 1] = { name = name, module = module, active = active }
            if opts.valueError == name then error('value failed') end
            return values[name]
        end,
    }
    if opts.noGetRange then controller.getRange = nil end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrDevelopController = controller,
        LrApplicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(value) module = value end,
        },
        LrSelection = { selectNone = function() active, selection = nil, {} end },
        LrTasks = { pcall = pcall, sleep = function() end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.DevelopSession = nil
    package.loaded.HandlerDevelopRange = nil
    return {
        Handler = require 'HandlerDevelopRange', photos = photos,
        rangeCalls = rangeCalls, valueActive = valueActive,
        view = function() return { active = active.localIdentifier, module = module, sources = sources } end,
    }
end

local function failure(fn)
    local ok, err = pcall(fn)
    assert.is_false(ok)
    return tostring(err)
end

describe('HandlerDevelopRange', function()
    it('reads min, max and value in request order inside Develop and restores the view', function()
        local ctx = setup()

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Tint', 'Temperature' } })

        assert.are.equal('1', result.photo_id)
        assert.are.same({
            { name = 'Tint', min = -150, max = 150, value = 10 },
            { name = 'Temperature', min = 2000, max = 50000, value = 5500 },
        }, result.ranges)
        for _, read in ipairs(ctx.valueActive) do
            assert.are.equal('develop', read.module)
            assert.are.equal(ctx.photos[1], read.active)
        end
        assert.are.same({ active = '2', module = 'library', sources = { 'collection' } }, ctx.view())
    end)

    it('reports the range of a non-raw photo as Lightroom gives it', function()
        local ctx = setup({ ranges = { Temperature = { -100, 100 } }, values = { Temperature = 0 } })

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Temperature' } })

        assert.are.same({ { name = 'Temperature', min = -100, max = 100, value = 0 } }, result.ranges)
    end)

    it('returns a per-name error for a name Lightroom does not know', function()
        local ctx = setup()

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Bogus', 'Tint' } })

        assert.are.same({ name = 'Bogus', error = 'Lightroom reports no range for Bogus' }, result.ranges[1])
        assert.are.same({ name = 'Tint', min = -150, max = 150, value = 10 }, result.ranges[2])
    end)

    it('returns a per-name error for an unknown name that Lightroom gives a default range', function()
        local ctx = setup({ defaultRange = true })

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Bogus', 'Tint' } })

        assert.are.equal('Bogus', result.ranges[1].name)
        assert.matches('Lightroom has no value for Bogus on this photo', result.ranges[1].error, 1, true)
        assert.is_nil(result.ranges[1].min)
        assert.are.same({ name = 'Tint', min = -150, max = 150, value = 10 }, result.ranges[2])
    end)

    it('retries a 2012 name without the suffix when Lightroom gives it a default range and no value', function()
        local ctx = setup({ defaultRange = true })

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Exposure2012' } })

        assert.are.same({ { name = 'Exposure2012', parameter = 'Exposure', min = -5, max = 5, value = 0.35 } },
            result.ranges)
    end)

    it('returns the controller error per name when getRange throws', function()
        local ctx = setup({ throwOnUnknown = true })

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Bogus' } })

        assert.are.equal('Bogus', result.ranges[1].name)
        assert.matches('unknown parameter Bogus', result.ranges[1].error, 1, true)
        assert.is_nil(result.ranges[1].min)
    end)

    it('retries a 2012 name without the suffix and names the parameter it read', function()
        local ctx = setup({ throwOnUnknown = true })

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Exposure2012' } })

        assert.are.same({ { name = 'Exposure2012', parameter = 'Exposure', min = -5, max = 5, value = 0.35 } },
            result.ranges)
        assert.are.same({ 'Exposure2012', 'Exposure' }, ctx.rangeCalls)
    end)

    it('keeps a 2012 name the controller accepts without retrying', function()
        local ctx = setup({ ranges = { Contrast2012 = { -100, 100 } }, values = { Contrast2012 = 12 } })

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Contrast2012' } })

        assert.are.same({ { name = 'Contrast2012', min = -100, max = 100, value = 12 } }, result.ranges)
        assert.are.same({ 'Contrast2012' }, ctx.rangeCalls)
    end)

    it('reports the original error when neither the 2012 name nor its base is known', function()
        local ctx = setup({ throwOnUnknown = true })

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Bogus2012' } })

        assert.matches('unknown parameter Bogus2012', result.ranges[1].error, 1, true)
        assert.are.same({ 'Bogus2012', 'Bogus' }, ctx.rangeCalls)
    end)

    it('does not strip a bare 2012 name', function()
        local ctx = setup()

        local result = ctx.Handler.get({ photo_id = '1', names = { '2012' } })

        assert.are.same({ name = '2012', error = 'Lightroom reports no range for 2012' }, result.ranges[1])
        assert.are.same({ '2012' }, ctx.rangeCalls)
    end)

    it('reports a getValue failure for that name only', function()
        local ctx = setup({ valueError = 'Tint' })

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Tint', 'Temperature' } })

        assert.matches('value failed', result.ranges[1].error, 1, true)
        assert.are.equal(5500, result.ranges[2].value)
    end)

    it('rejects an inverted or nonnumeric range per name', function()
        local ctx = setup({ ranges = { Tint = { 10, -10 }, Temperature = { 'a', 'b' } } })

        local result = ctx.Handler.get({ photo_id = '1', names = { 'Tint', 'Temperature' } })

        assert.are.equal('Lightroom reports no range for Tint', result.ranges[1].error)
        assert.are.equal('Lightroom reports no range for Temperature', result.ranges[2].error)
    end)

    it('stops and restores the view when another photo becomes active', function()
        local ctx = setup({ stealOn = 'Tint' })

        local err = failure(function()
            ctx.Handler.get({ photo_id = '1', names = { 'Tint', 'Temperature' } })
        end)

        assert.matches('Another photo became active', err, 1, true)
        assert.are.same({ active = '2', module = 'library', sources = { 'collection' } }, ctx.view())
    end)

    it('validates names and photo before opening Develop', function()
        local ctx = setup()
        local tooMany = {}
        for index = 1, 51 do tooMany[index] = 'Name' .. index end

        assert.matches('nonempty array', failure(function() ctx.Handler.get({ photo_id = '1', names = {} }) end), 1, true)
        assert.matches('nonempty array', failure(function() ctx.Handler.get({ photo_id = '1' }) end), 1, true)
        assert.matches('without spaces', failure(function()
            ctx.Handler.get({ photo_id = '1', names = { 'Tint', 'two words' } })
        end), 1, true)
        assert.matches('Tint twice', failure(function()
            ctx.Handler.get({ photo_id = '1', names = { 'Tint', 'Tint' } })
        end), 1, true)
        assert.matches('at most 50', failure(function()
            ctx.Handler.get({ photo_id = '1', names = tooMany })
        end), 1, true)
        assert.matches('photo_id is required', failure(function()
            ctx.Handler.get({ names = { 'Tint' } })
        end), 1, true)
        assert.matches('Photo not found: 99', failure(function()
            ctx.Handler.get({ photo_id = '99', names = { 'Tint' } })
        end), 1, true)
        assert.are.same({}, ctx.rangeCalls)
        assert.are.same({ active = '2', module = 'library', sources = { 'collection' } }, ctx.view())
    end)

    it('fails before opening Develop when the controller lacks getRange', function()
        local ctx = setup({ noGetRange = true })

        local err = failure(function() ctx.Handler.get({ photo_id = '1', names = { 'Tint' } }) end)

        assert.matches('needs LrDevelopController.getRange', err, 1, true)
        assert.are.equal('library', ctx.view().module)
    end)
end)
