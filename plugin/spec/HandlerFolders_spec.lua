local helper = require 'spec_helper'

local function setup(opts)
    local catalog = helper.fakeCatalog(opts)
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrFileUtils = { exists = function(path) return path ~= "/offline.jpg" and "file" end },
    })
    package.loaded.HandlerFolders = nil
    package.loaded.HandlerSmartPreviews = nil
    return catalog, require 'HandlerFolders'
end

describe("HandlerFolders", function()
    it("checks the catalog even for the preflight and maps exact originals without choosing a copy", function()
        local master = helper.fakePhoto({ id = 1, path = "/shared.jpg" })
        local copy = helper.fakePhoto({ id = 2, path = "/shared.jpg", masterPhoto = master })
        local other = helper.fakePhoto({ id = 3, path = "/offline.jpg" })
        local nfd = helper.fakePhoto({ id = 4, path = "/Zdje\204\168cia/a.jpg" })
        local catalog, handler = setup({ photos = { copy, master, other, nfd } })
        local id = string.rep("a", 64)
        assert.has_error(function()
            handler.matchOriginals({ catalog_id = string.rep("b", 64), paths = {} })
        end, "Catalog changed")
        assert.are.same({ catalog_id = id, rows = {} }, handler.matchOriginals({ catalog_id = id, paths = {} }))
        local result = handler.matchOriginals({ catalog_id = id, paths = {
            "/shared.jpg", "/missing.jpg", "/offline.jpg", "/Zdj\196\153cia/a.jpg",
        } })
        assert.are.same({
            { status = "ambiguous", candidate_ids = { 1, 2 }, original = "online" },
            { status = "missing" },
            { status = "matched", photo_id = 3, original = "offline" },
            { status = "matched", photo_id = 4, original = "online" },
        }, result.rows)
        assert.is_false(catalog:getQueriedInsideReadAccess())
    end)

    it("finds a folder whose path is in another Unicode form", function()
        local photo = helper.fakePhoto({ id = "1", path = "/Zdje\204\168cia/a.jpg" })
        local root = helper.fakeFolder("/Zdje\204\168cia", { photo })
        local _, handler = setup({ folders = { root } })
        local r = handler.getFolderPhotos({ folder_path = "/Zdj\196\153cia" })
        assert.are.equal(1, r.count)
    end)

    it("lists paths in tree order with direct photo counts", function()
        local grandchild = helper.fakeFolder("/root/child/grandchild", { 3 })
        local child = helper.fakeFolder("/root/child", { 2 }, { grandchild })
        local root = helper.fakeFolder("/root", { 1 }, { child })
        local _, handler = setup({ folders = { root } })
        local result = handler.listFolders({})
        assert.are.equal(3, result.count)
        assert.are.same({
            { path = "/root", name = "root", photo_count = 1 },
            { path = "/root/child", name = "child", photo_count = 1 },
            { path = "/root/child/grandchild", name = "grandchild", photo_count = 1 },
        }, result.folders)
        assert.is_false(result.has_more)
        local page = handler.listFolders({ limit = 1, offset = 1 })
        assert.are.equal("/root/child", page.folders[1].path)
        assert.is_true(page.has_more)
        assert.is_false(handler.listFolders({ offset = 3 }).has_more)
    end)

    it("counts exactly the returned folders outside read access", function()
        local folders, reads = {}, {}
        local catalog
        for i = 1, 50 do
            local folder = helper.fakeFolder("/folder" .. i)
            folder.getPhotos = function(_, recursive)
                assert.is_false(catalog:isInsideReadAccess())
                assert.is_false(recursive)
                table.insert(reads, i)
                return {}
            end
            table.insert(folders, folder)
        end
        local handler
        catalog, handler = setup({ folders = folders })
        local result = handler.listFolders({ limit = 5, offset = 10 })
        assert.are.equal(50, result.count)
        assert.are.same({ 11, 12, 13, 14, 15 }, reads)
        handler.listFolders({ limit = 0 })
        assert.are.equal(5, #reads)
    end)

    it("returns folder photos with optional descendants outside read access", function()
        local one = helper.fakePhoto({ id = "1", path = "/root/a.jpg" })
        local two = helper.fakePhoto({ id = "2", path = "/root/child/b.jpg" })
        local child = helper.fakeFolder("/root/child", { two })
        local folder = helper.fakeFolder("/root", { one }, { child })
        local original = folder.getPhotos
        local catalog, handler = setup({ folders = { folder }, photos = { one, two } })
        local flags = {}
        folder.getPhotos = function(self, recursive)
            assert.is_false(catalog:isInsideReadAccess())
            table.insert(flags, recursive)
            return original(self, recursive)
        end
        local direct = handler.getFolderPhotos({ folder_path = "/root" })
        assert.are.equal(1, direct.count)
        assert.are.equal("1", direct.photos[1].id)
        local nested = handler.getFolderPhotos({ folder_path = "/root", include_subfolders = true, limit = 1 })
        assert.are.equal(2, nested.count)
        assert.is_true(nested.has_more)
        local tail = handler.getFolderPhotos({ folder_path = "/root", include_subfolders = true, offset = 1 })
        assert.are.equal("2", tail.photos[1].id)
        assert.is_false(tail.has_more)
        assert.are.same({ false, true, true }, flags)
        local empty = handler.getFolderPhotos({ folder_path = "/root", limit = 0 })
        assert.are.equal(0, #empty.photos)
        assert.is_true(empty.has_more)
        assert.are.equal(0, #handler.getFolderPhotos({ folder_path = "/root", offset = 10 }).photos)
    end)

    it("names unknown paths and rejects a missing path", function()
        local _, handler = setup({})
        assert.has_error(function() handler.getFolderPhotos({ folder_path = "/missing" }) end,
            "Folder not found: /missing")
        assert.has_error(function() handler.getFolderPhotos({}) end, "folder_path is required")
    end)

    it("refuses duplicate paths and missing roots in a populated catalog", function()
        local _, handler = setup({ folders = { helper.fakeFolder("/same"), helper.fakeFolder("/same") } })
        assert.has_error(function() handler.listFolders({}) end, "Duplicate folder path in catalog: /same")
        _, handler = setup({ photos = { helper.fakePhoto({ id = "1" }) } })
        assert.has_error(function() handler.listFolders({}) end, "Catalog has photos but returned no root folders")
    end)
end)

describe("HandlerFolders.resolvePhotoIds", function()
    local function photo(id, fileName, extra)
        local meta = { id = id, path = "/p/" .. id .. "/" .. fileName, fileName = fileName }
        for k, v in pairs(extra or {}) do meta[k] = v end
        return helper.fakePhoto(meta)
    end

    it("matches names ignoring case and Unicode form, outside any read gate", function()
        -- Lightroom keeps "Église.JPG" decomposed (NFD); the caller types it composed.
        local photos = { photo(1, "DSC_0001.ARW"), photo(2, "E\204\129glise.JPG"), photo(3, "other.jpg") }
        local catalog, handler = setup({ photos = photos })

        local r = handler.resolvePhotoIds({ file_names = { "dsc_0001.arw", "\195\169glise.jpg", "nope.jpg" } })

        assert.are.same({ ["dsc_0001.arw"] = 1, ["\195\169glise.jpg"] = 2 }, r.resolved)
        assert.are.same({ "nope.jpg" }, r.missing)
        assert.is_nil(r.ambiguous)
        assert.are.equal(0, catalog.getReadAccessCount())
    end)

    it("reports a name several photos share as ambiguous, and a folder narrows it", function()
        local a, b, c = photo(1, "IMG_1.JPG"), photo(2, "IMG_1.JPG"), photo(3, "IMG_1.JPG")
        local child = helper.fakeFolder("/root/child", { b })
        local root = helper.fakeFolder("/root", { a }, { child })
        local other = helper.fakeFolder("/other", { c })
        local _, handler = setup({ photos = { a, b, c }, folders = { root, other } })

        local all = handler.resolvePhotoIds({ file_names = { "IMG_1.JPG" } })
        assert.is_nil(all.resolved)
        assert.are.same({ ["IMG_1.JPG"] = { 1, 2, 3 } }, all.ambiguous)
        assert.are.same({}, all.missing)

        assert.are.same({ ["IMG_1.JPG"] = 1 },
            handler.resolvePhotoIds({ file_names = { "IMG_1.JPG" }, folder_path = "/root" }).resolved)
        assert.are.same({ ["IMG_1.JPG"] = { 1, 2 } }, handler.resolvePhotoIds({
            file_names = { "IMG_1.JPG" }, folder_path = "/root", include_subfolders = true,
        }).ambiguous)
    end)

    it("skips virtual copies unless asked for", function()
        local master = photo(1, "a.jpg", { isVirtualCopy = false })
        local copy = photo(2, "a.jpg", { isVirtualCopy = true })
        local _, handler = setup({ photos = { master, copy } })

        assert.are.same({ ["a.jpg"] = 1 }, handler.resolvePhotoIds({ file_names = { "a.jpg" } }).resolved)
        assert.are.same({ ["a.jpg"] = { 1, 2 } },
            handler.resolvePhotoIds({ file_names = { "a.jpg" }, include_virtual_copies = true }).ambiguous)
    end)

    it("answers every spelling it was given, once each", function()
        local _, handler = setup({ photos = { photo(1, "A.jpg") } })

        local r = handler.resolvePhotoIds({ file_names = { "a.jpg", "A.JPG", "a.jpg" } })

        assert.are.same({ ["a.jpg"] = 1, ["A.JPG"] = 1 }, r.resolved)
        assert.are.same({}, r.missing)
    end)

    it("validates arguments and refuses an unknown folder", function()
        local many = {}
        for i = 1, 5001 do many[i] = i .. ".jpg" end
        local _, handler = setup({ photos = { photo(1, "a.jpg") }, folders = { helper.fakeFolder("/root") } })

        for _, case in ipairs({
            { {}, "file_names must be an array of 1 to 5000 file names" },
            { { file_names = {} }, "file_names must be an array of 1 to 5000 file names" },
            { { file_names = many }, "file_names must be an array of 1 to 5000 file names" },
            { { file_names = { "" } }, "file_names must hold non-empty strings" },
            { { file_names = { 7 } }, "file_names must hold non-empty strings" },
            { { file_names = { "a.jpg" }, folder_path = "" }, "folder_path must be a non-empty string when given" },
            { { file_names = { "a.jpg" }, folder_path = "/nope" }, "Folder not found: /nope" },
        }) do
            assert.has_error(function() handler.resolvePhotoIds(case[1]) end, case[2])
        end
    end)
end)
