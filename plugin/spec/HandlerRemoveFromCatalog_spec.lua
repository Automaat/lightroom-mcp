local helper = require 'spec_helper'

local function setup(opts)
    opts = opts or {}
    local photos = {}
    for i = 1, 4 do photos[i] = helper.fakePhoto({ id = tostring(i), path = "/" .. i .. ".jpg" }) end
    local catalog = helper.fakeCatalog({ photos = photos })
    local selected = opts.selected or { photos[4], photos[1] }
    local active = selected[1]
    local module = "develop"
    local sources = { "original source" }
    local alive = {}
    for _, p in ipairs(photos) do alive[p] = true end
    local calls = { selections = {}, removes = 0, sources = {}, grids = 0 }
    catalog.getTargetPhoto = function() return active end
    catalog.getTargetPhotos = function() return selected end
    catalog.getActiveSources = function() return sources end
    catalog.setActiveSources = function(_, value)
        sources = value
        calls.sources[#calls.sources + 1] = value
    end
    catalog.kAllPhotos = "all"
    calls.folderLookups = {}
    catalog.getFolderByPath = function(_, path)
        calls.folderLookups[#calls.folderLookups + 1] = path
        if opts.unknownFolder then return nil end
        return { folder = path }
    end
    catalog.setSelectedPhotos = function(_, p, value)
        calls.selections[#calls.selections + 1] = value
        if opts.ignoreSelection then return end
        if opts.ignoreSelections and #calls.selections <= opts.ignoreSelections then return end
        active, selected = p, value
        if opts.extraSelection then selected = { p, photos[4] } end
    end
    local batch = catalog.batchGetRawMetadata
    catalog.batchGetRawMetadata = function(self, list, keys)
        local raw = batch(self, list, keys)
        for _, p in ipairs(list) do
            if not alive[p] then raw[p].uuid = nil end
            if opts.virtualCopies and p == photos[1] then raw[p].virtualCopies = { photos[2] } end
        end
        return raw
    end
    local selection = {
        selectNone = function() active, selected = nil, {} end,
        removeFromCatalog = function()
            assert.are.equal("library", module)
            assert.are.equal(1, calls.grids)
            calls.removes = calls.removes + 1
            calls.removed = selected
            if opts.onRemove then opts.onRemove() end
            if opts.failRemoval then error("removal failed") end
            if opts.ignoreRemoval then return end
            for _, p in ipairs(selected) do alive[p] = nil end
            active, selected = nil, {}
        end,
    }
    if opts.withoutApi then selection.removeFromCatalog = nil end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(value) module = value end,
            gridView = function() calls.grids = calls.grids + 1 end,
        },
        LrPathUtils = { parent = function(path) return (path:gsub("/[^/]*$", "")) end },
        LrFileUtils = { exists = function() return not opts.offline and "directory" end },
        LrSelection = selection,
        LrDevelopController = {},
        LrTasks = { pcall = pcall, sleep = function() end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.DevelopSession = nil
    package.loaded.HandlerRemoveFromCatalog = nil
    local handler = require 'HandlerRemoveFromCatalog'
    calls.state = function() return selected, active, module, sources end
    return handler, calls, photos, alive, catalog
end

describe("remove_photos_from_catalog by path", function()
    it("refuses a path shared with a virtual copy and removes nothing", function()
        local handler, calls = setup({ virtualCopies = true })
        local ok, err = pcall(handler.removePhotos, { photo_ids = { "/1.jpg" }, confirm = true })
        assert.is_false(ok)
        assert.truthy(tostring(err):find("numeric id", 1, true))
        assert.truthy(tostring(err):find("Candidate IDs (master first): 1, 2", 1, true))
        assert.are.equal(0, calls.removes)
    end)
end)

local function failure(fn, text)
    local ok, err = pcall(fn)
    assert.is_false(ok)
    assert.truthy(tostring(err):find(text, 1, true), tostring(err))
end

describe("virtual-copy-only removal", function()
    local function setupCopies()
        local handler, calls, photos, alive, catalog = setup()
        photos[1]:setRawMetadata("virtualCopies", { photos[2], photos[3] })
        for i = 2, 3 do
            photos[i]:setRawMetadata("isVirtualCopy", true)
            photos[i]:setRawMetadata("masterPhoto", photos[1])
        end
        return handler, calls, photos, alive, catalog
    end

    it("removes only the requested copies and reports the checked master", function()
        local handler, calls, photos, alive, catalog = setupCopies()
        local result = handler.removePhotos({ checked = {
            photo_ids = { 2, 3, 2 }, confirm = true, virtual_copies_only = true, expected_master_id = 1,
        } })
        assert.are.same({ success = true, removed = 2, missing = {},
            virtual_copies_only = true, expected_master_id = 1 }, result)
        assert.are.same({ photos[2], photos[3] }, calls.removed)
        assert.is_true(alive[photos[1]])
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("allows copies of different masters only when no master is specified", function()
        local handler, calls, photos = setupCopies()
        photos[3]:setRawMetadata("masterPhoto", photos[4])
        local request = { photo_ids = { 2, 3 }, confirm = true, virtual_copies_only = true, expected_master_id = 1 }
        failure(function() handler.removePhotos(request) end, "expected_master_id")
        assert.are.equal(0, calls.removes)
        assert.are.same({}, calls.sources)
        request.expected_master_id = nil
        local result = handler.removePhotos(request)
        assert.is_true(result.virtual_copies_only)
        assert.is_nil(result.expected_master_id)
        assert.are.equal(2, result.removed)
    end)

    it("rejects invalid guards and IDs before changing the view", function()
        local handler, calls = setupCopies()
        local request = { photo_ids = { 2 }, confirm = true }
        failure(function() handler.removePhotos({ checked = request }) end, "virtual_copies_only")
        request.expected_master_id = 1
        failure(function() handler.removePhotos(request) end, "virtual_copies_only")
        request.virtual_copies_only = "true"
        failure(function() handler.removePhotos(request) end, "virtual_copies_only")
        request.virtual_copies_only = true
        request.confirm = false
        failure(function() handler.removePhotos({ checked = request }) end, "confirm")
        request.confirm = true
        for _, id in ipairs({ "2", "/2.jpg", -1, 0, 1.5, 9007199254740992 }) do
            request.expected_master_id = id
            failure(function() handler.removePhotos(request) end, "expected_master_id")
            request.expected_master_id, request.photo_ids = nil, { 2, id }
            failure(function() handler.removePhotos(request) end, "photo_ids")
        end
        assert.are.equal(0, calls.removes)
        assert.are.same({}, calls.sources)
    end)

    it("rejects a missing photo or a master even with all its copies included", function()
        local handler, calls = setupCopies()
        for _, id in ipairs({ 999, 1 }) do
            failure(function()
                handler.removePhotos({ photo_ids = { 2, 3, id }, confirm = true, virtual_copies_only = true })
            end, "nothing was removed")
        end
        assert.are.equal(0, calls.removes)
        assert.are.same({}, calls.sources)
    end)

    it("rechecks identity after selecting and restores the view on a mismatch", function()
        for _, change in ipairs({ "uuid", "masterPhoto", "isVirtualCopy", "missing", "catalog" }) do
            local handler, calls, photos, alive, catalog = setupCopies()
            local select = catalog.setSelectedPhotos
            catalog.setSelectedPhotos = function(...)
                select(...)
                if change == "missing" then alive[photos[3]] = nil
                elseif change == "catalog" then catalog.getPath = function() return "/other.lrcat" end
                elseif change == "uuid" then photos[3]:setRawMetadata(change, "replacement")
                elseif change == "masterPhoto" then photos[3]:setRawMetadata(change, photos[4])
                else photos[3]:setRawMetadata(change, false) end
            end
            failure(function()
                handler.removePhotos({ photo_ids = { 2, 3 }, confirm = true, virtual_copies_only = true })
            end, "nothing was removed")
            assert.are.equal(0, calls.removes)
            local selected, _, module, sources = calls.state()
            assert.are.same({ photos[4], photos[1] }, selected)
            assert.are.equal("develop", module)
            assert.are.same({ "original source" }, sources)
        end
    end)

    it("checks selection again after the final metadata read", function()
        local handler, calls, photos, _, catalog = setupCopies()
        local batch = catalog.batchGetRawMetadata
        catalog.batchGetRawMetadata = function(...)
            local raw = batch(...)
            if #calls.selections == 1 and raw[photos[2]] and raw[photos[2]].isVirtualCopy then
                catalog:setSelectedPhotos(photos[2], { photos[2], photos[1] })
            end
            return raw
        end
        failure(function()
            handler.removePhotos({ photo_ids = { 2 }, confirm = true, virtual_copies_only = true })
        end, "selection changed")
        assert.are.equal(0, calls.removes)
    end)
end)

describe("HandlerRemoveFromCatalog.removePhotos", function()
    it("requires literal confirm true before touching selection or removal", function()
        local handler, calls = setup()
        for _, args in ipairs({ {}, { confirm = false }, { confirm = "true" }, { confirm = 1 } }) do
            args.photo_ids = { "1" }
            failure(function() handler.removePhotos(args) end, "confirm must be true")
        end
        assert.are.equal(0, calls.removes)
        assert.are.same({}, calls.selections)
        assert.are.same({}, calls.sources)
    end)

    it("requires Lightroom Classic 14.3 before touching the view", function()
        local handler, calls = setup({ withoutApi = true })
        failure(function() handler.removePhotos({ photo_ids = { "1" }, confirm = true }) end,
            "Lightroom Classic 14.3")
        assert.are.same({}, calls.selections)
        assert.are.same({}, calls.sources)
    end)

    it("selects only resolved unique photos and restores surviving selection and module", function()
        local handler, calls, photos, alive, catalog = setup()
        local result = handler.removePhotos({ photo_ids = { "1", "/1.jpg", 2, "999", "999" }, confirm = true })
        assert.are.same({ success = true, removed = 2, missing = { "999" } }, result)
        assert.are.same({ photos[1], photos[2] }, calls.removed)
        assert.are.same({ photos[1], photos[2] }, calls.selections[1])
        local selected, active, module, sources = calls.state()
        assert.are.same({ photos[4] }, selected)
        assert.are.equal(photos[4], active)
        assert.are.equal("develop", module)
        assert.are.same({ "original source" }, sources)
        assert.is_nil(alive[photos[1]])
        assert.is_true(alive[photos[3]])
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("selects in the photos' own folders instead of All Photographs", function()
        local handler, calls, photos = setup()
        handler.removePhotos({ photo_ids = { "1", "2" }, confirm = true })
        assert.are.same({ { folder = "" } }, calls.sources[1])
        assert.are.same({ "" }, calls.folderLookups)
        assert.are.same({ photos[1], photos[2] }, calls.removed)
    end)

    it("falls back to All Photographs when a folder is not found", function()
        local handler, calls, photos = setup({ unknownFolder = true })
        handler.removePhotos({ photo_ids = { "1" }, confirm = true })
        assert.are.same({ "all" }, calls.sources[1])
        assert.are.same({ photos[1] }, calls.removed)
    end)

    it("falls back to All Photographs when a folder is on an unmounted drive", function()
        local handler, calls, photos = setup({ offline = true })
        handler.removePhotos({ photo_ids = { "1" }, confirm = true })
        assert.are.same({ "all" }, calls.sources[1])
        assert.are.same({}, calls.folderLookups)
        assert.are.same({ photos[1] }, calls.removed)
    end)

    it("repeats the selection until Lightroom keeps it", function()
        local handler, calls, photos = setup({ ignoreSelections = 4 })
        local result = handler.removePhotos({ photo_ids = { "1", "2" }, confirm = true })
        assert.are.equal(2, result.removed)
        assert.is_true(#calls.selections >= 5)
        assert.are.same({ photos[1], photos[2] }, calls.removed)
    end)

    it("gives up after 30 seconds without removing anything", function()
        local handler, calls = setup({ ignoreSelection = true })
        failure(function() handler.removePhotos({ photo_ids = { "1" }, confirm = true }) end,
            "did not select exactly")
        assert.are.equal(16, #calls.selections)
        assert.are.equal(0, calls.removes)
    end)

    it("accepts a selection that sticks on the last attempt", function()
        local handler, calls, photos = setup({ ignoreSelections = 15 })
        local result = handler.removePhotos({ photo_ids = { "1" }, confirm = true })
        assert.are.equal(1, result.removed)
        assert.is_true(#calls.selections >= 16)
        assert.are.same({ photos[1] }, calls.removed)
    end)

    it("makes a surviving photo active when the original active photo was removed", function()
        local handler, calls, photos = setup()
        handler.removePhotos({ photo_ids = { "4" }, confirm = true })
        local selected, active = calls.state()
        assert.are.same({ photos[1] }, selected)
        assert.are.equal(photos[1], active)
    end)

    it("restores an empty selection", function()
        local handler, calls = setup({ selected = {} })
        handler.removePhotos({ photo_ids = { "1" }, confirm = true })
        local selected, active = calls.state()
        assert.are.same({}, selected)
        assert.is_nil(active)
    end)

    it("errors without touching selection when no IDs resolve", function()
        local handler, calls = setup()
        failure(function() handler.removePhotos({ photo_ids = { "999" }, confirm = true }) end,
            "No photos matched")
        assert.are.same({}, calls.selections)
        assert.are.equal(0, calls.removes)
    end)

    it("rejects over 100 IDs and malformed arrays before changing the view", function()
        local handler, calls = setup()
        local ids = {}
        for i = 1, 101 do ids[i] = "1" end
        for _, bad in ipairs({ ids, {}, { true }, { "" }, { " " }, { [1] = "1", extra = "2" } }) do
            failure(function() handler.removePhotos({ photo_ids = bad, confirm = true }) end, "photo_ids")
        end
        assert.are.same({}, calls.selections)
        assert.are.equal(0, calls.removes)
    end)

    it("refuses both a rejected selection and one containing extra photos", function()
        for _, opts in ipairs({ { ignoreSelection = true }, { extraSelection = true } }) do
            local handler, calls = setup(opts)
            failure(function() handler.removePhotos({ photo_ids = { "1", "2" }, confirm = true }) end,
                "did not select exactly")
            assert.are.equal(0, calls.removes)
            local _, _, module, sources = calls.state()
            assert.are.equal("develop", module)
            assert.are.same({ "original source" }, sources)
        end
    end)

    it("restores the view after an SDK error and never reports ignored removal as success", function()
        for _, opts in ipairs({ { failRemoval = true }, { ignoreRemoval = true } }) do
            local handler, calls, photos = setup(opts)
            failure(function() handler.removePhotos({ photo_ids = { "2" }, confirm = true }) end,
                opts.failRemoval and "removal failed" or "did not remove every")
            local selected, active, module = calls.state()
            assert.are.same({ photos[4], photos[1] }, selected)
            assert.are.equal(photos[4], active)
            assert.are.equal("develop", module)
        end
    end)

    it("refuses a master whose virtual copies were not explicitly requested", function()
        local handler, calls = setup({ virtualCopies = true })
        failure(function() handler.removePhotos({ photo_ids = { "1" }, confirm = true }) end,
            "Include every virtual copy")
        assert.are.same({}, calls.selections)
        assert.are.equal(0, calls.removes)
    end)
end)
