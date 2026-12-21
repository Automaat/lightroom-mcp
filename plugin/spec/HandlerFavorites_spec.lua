local helper = require 'spec_helper'
local Names = require 'FavoriteNames'
local catalogId = string.rep("a", 64)

local function proof(id, path)
    return { status = "exported", uuid = "uuid-" .. id, path = path, id = "999" }
end

local function setup()
    local photos = {
        helper.fakePhoto({ id = 1, fileName = "IMG.ARW", rating = 4, path = "/shoot/IMG.ARW" }),
        helper.fakePhoto({ id = 2, fileName = "IMG.ARW", isVirtualCopy = true }),
        helper.fakePhoto({ id = 3, fileName = "Cafe\204\129.NEF" }),
        helper.fakePhoto({ id = 4, fileName = "proof.jpg" }),
        helper.fakePhoto({ id = 5, fileName = "dupe.jpg" }),
        helper.fakePhoto({ id = 6, fileName = "DUPE.JPG" }),
        helper.fakePhoto({ id = 7, fileName = "other.jpg" }),
    }
    local folder = helper.fakeFolder("/shoot", { photos[1], photos[2], photos[3], photos[4], photos[5], photos[6] })
    local catalog = helper.fakeCatalog({ photos = photos, folders = { folder } })
    local seq = 0
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrUUID = { generateUUID = function() seq = seq + 1 return "preview-" .. seq end },
    })
    for _, name in ipairs({ "HandlerFolders", "HandlerSearch", "HandlerFavorites" }) do package.loaded[name] = nil end
    return require 'HandlerFavorites', catalog, photos
end

local function request(names, manifest)
    return { name = "Picks", catalog_id = catalogId, filenames = names, manifest = manifest, folder_path = "/shoot" }
end

local function approval(result, ids)
    return { name = result.name, catalog_id = result.catalog_id, preview_id = result.preview_id, approved_photo_ids = ids }
end

describe("favorites input", function()
    it("reads a copied list with a BOM, repeated fields, quotes and Unicode", function()
        assert.same({ "A, B.jpg", 'c"d', "Łódź", "Łódź" },
            Names.parse('\239\187\191"A, B.jpg", "c""d", Łódź\r\n\r\nŁódź\n'))
    end)

    it("selects just the named column, even with embedded newlines", function()
        assert.same({ "A, B.jpg" }, Names.parse('Note,Filename\r\n"Other.jpg,\nclient","A, B.jpg"', "Filename"))
        for _, input in ipairs({ "Other\nA", "Name,Name\nA,B", "Name,Note\nA" }) do
            assert.has_error(function() Names.parse(input, "Name") end)
        end
    end)

    it("refuses malformed, oversized and path input", function()
        for _, input in ipairs({ "", '"bad', 'x"y', '"a"x', "a,,b", "../test", "C:\\test",
            string.rep("x,", 100) .. "x", string.rep("x", 65537) }) do
            assert.has_error(function() Names.parse(input) end)
        end
    end)
end)

describe("client favorites", function()
    it("matches changed extensions and virtual copies by UUID first, preserving order and scope", function()
        local handler, catalog = setup()
        local plan = handler.preview(request('proof.jpg,Proof,proof.NEF, IMG.ARW, café.nef,dupe.jpg,other.jpg,unknown',
            { proof(2, "C:\\proofs\\proof.JPG") }))
        assert.same({ 2, 3 }, plan.photo_ids)
        assert.equal(8, #plan.rows)
        for i = 1, 3 do
            assert.equal(2, plan.rows[i].id)
            assert.is_true(plan.rows[i].isVirtualCopy)
            assert.equal("manifest", plan.rows[i].source)
        end
        assert.equal("ambiguous", plan.rows[4].status)
        assert.equal("folder", plan.rows[5].source)
        assert.equal("ambiguous", plan.rows[6].status)
        assert.equal("missing", plan.rows[7].status)
        assert.equal("unknown", plan.rows[8].filename)
        assert.equal("missing", plan.rows[8].status)
        assert.equal(0, catalog:getWriteAccessCount())
        assert.is_false(catalog:getQueriedInsideReadAccess())
    end)

    it("keeps a dotted number or unknown suffix as part of the name", function()
        local handler = setup()
        local args = request("proof.2,proof.xyz,proof.1", { proof(1, "/proof.jpg"), proof(2, "/proof.1.jpg") })
        args.folder_path = nil
        local plan = handler.preview(args)
        assert.same({ 2 }, plan.photo_ids)
        assert.equal("missing", plan.rows[1].status)
        assert.equal("missing", plan.rows[2].status)
        assert.equal(2, plan.rows[3].id)
    end)

    it("never falls through from a manifest collision, missing UUID or uncertain rendition", function()
        local handler = setup()
        local a = proof(1, "/one/Proof.jpg")
        for _, pair in ipairs({
            { { a, proof(2, "/two/proof.JPG") }, "ambiguous" },
            { { a, proof(2, "/two/proof.PNG") }, "ambiguous" },
            { { proof(404, "/proof.jpg") }, "missing" },
            { { { status = "uncertain" } }, "uncertain" },
        }) do
            local plan = handler.preview(request("proof.jpg", pair[1]))
            assert.equal(pair[2], plan.rows[1].status)
            assert.same({}, plan.photo_ids)
            assert.is_nil(plan.preview_id)
        end
    end)

    it("requires scope and refuses wrong catalogs even without a manifest match", function()
        local handler, catalog = setup()
        local args = request("proof.jpg")
        args.folder_path = nil
        assert.has_error(function() handler.preview(args) end)
        args.manifest = { proof(2, "/elsewhere.jpg") }
        args.catalog_id = string.rep("b", 64)
        assert.has_error(function() handler.preview(args) end)
        assert.equal(0, catalog:getWriteAccessCount())
    end)

    it("writes only an approved subset, once, without changing photos", function()
        local handler, catalog, photos = setup()
        local plan = handler.preview(request('proof.jpg,"a, b.jpg",café.NEF', { proof(1, "/a, b.jpg") }))
        assert.same({ 4, 1, 3 }, plan.photo_ids)
        for _, ids in ipairs({ {}, { 2 }, { 1, 1 }, { 1, 5 } }) do
            assert.has_error(function() handler.create(approval(plan, ids)) end)
        end
        local args = approval(plan, { 1 })
        for _, field in ipairs({ "name", "catalog_id", "preview_id" }) do
            args[field] = "changed"
            assert.has_error(function() handler.create(args) end)
            args[field] = plan[field]
        end
        assert.equal(0, catalog:getWriteAccessCount())
        assert.equal(1, handler.create(args).added)
        local created = catalog:getCreatedCollections()[1]
        assert.equal("Picks", created:getName())
        assert.same({ photos[1] }, created:getPhotos())
        assert.equal(4, photos[1]:getRawMetadata("rating"))
        assert.equal("/shoot/IMG.ARW", photos[1]:getRawMetadata("path"))
        assert.has_error(function() handler.create(args) end)
        assert.equal(1, catalog:getWriteAccessCount())
    end)

    it("rejects a catalog switch or reused local ID before entering write access", function()
        for _, switch in ipairs({ true, false }) do
            local handler, catalog, photos = setup()
            local plan = handler.preview(request("proof.jpg"))
            if switch then catalog.getPath = function() return "/other.lrcat" end
            else photos[4]:setRawMetadata("uuid", "replacement") end
            assert.has_error(function() handler.create(approval(plan, { 4 })) end)
            assert.equal(0, catalog:getWriteAccessCount())
        end
    end)

    it("does not reuse a collection, and rolls back if adding fails", function()
        local handler, catalog = setup()
        local function create()
            handler.create(approval(handler.preview(request("proof.jpg")), { 4 }))
        end
        local original = catalog.createCollection
        catalog.createCollection = function(...)
            local created = original(...)
            created.addPhotos = function() error("add failed") end
            return created
        end
        assert.has_error(create)
        assert.equal(0, #catalog:getCreatedCollections())
        catalog.createCollection = original
        create()
        assert.has_error(create)
        assert.equal(1, #catalog:getCreatedCollections())
    end)
end)
