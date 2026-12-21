local helper = require 'spec_helper'

local function setup(moduleName)
    local first, second = helper.fakePhoto({ id = "1", path = "/1.jpg" }), helper.fakePhoto({ id = "2", path = "/2.jpg" })
    local catalog = helper.fakeCatalog({ photos = { first, second } })
    local active, selected = first, { first, second }
    catalog.getTargetPhoto = function() return active end
    catalog.getTargetPhotos = function() return selected end
    catalog.getActiveSources = function() return { "folder" } end
    catalog.setSelectedPhotos = function(_, photo, selection) active, selected = photo, selection end
    helper.installImport({
        LrApplicationView = { getCurrentModuleName = function() return moduleName or "library" end, switchToModule = function() end },
        LrDevelopController = {},
        LrSelection = { selectNone = function() end },
        LrTasks = { pcall = pcall, sleep = function() end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.DevelopSession = nil
    package.loaded.DevelopRevision = nil
    return require 'DevelopSession', catalog, first, second, function() return active, selected end
end

describe("DevelopSession.run", function()
    it("blocks checked edits during controller changes and leaves read-only sessions alone", function()
        local session, catalog, first, second = setup("develop")
        local revision = require 'DevelopRevision'
        session.withPhoto("get_lens_blur", catalog, first, function()
            assert.is_true(revision.confirmed(first, {}))
        end)
        assert.equals(0, revision.generation(first))
        session.withPhoto("set_lens_blur", catalog, first, function()
            assert.is_false(revision.confirmed(first, {}))
            assert.is_true(revision.confirmed(second, {}))
        end)
        assert.is_true(revision.confirmed(first, {}))
        assert.equals(1, revision.generation(first))
        assert.equals(0, revision.generation(second))
    end)

    it("restores a multi-photo selection when the last photo opened is the active one", function()
        local DevelopSession, catalog, first, second, state = setup()

        DevelopSession.run("tool", catalog, true, function()
            catalog:setSelectedPhotos(second, { second })
            catalog:setSelectedPhotos(first, { first })
        end)

        local active, selected = state()
        assert.are.equal(first, active)
        assert.are.same({ first, second }, selected)
    end)

    it("keeps the lock while restoringView runs and releases it afterwards", function()
        local DevelopSession, catalog = setup()
        local blocked

        DevelopSession.run("outer", catalog, false, function()
            DevelopSession.restoringView("outer", catalog, function() end)
            blocked = select(2, pcall(DevelopSession.run, "inner", catalog, false, function() end))
        end)

        assert.truthy(tostring(blocked):find("outer is already running", 1, true))
        assert.is_true(DevelopSession.run("after", catalog, false, function() return true end))
    end)
end)
