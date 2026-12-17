local helper = require 'spec_helper'

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog(opts)
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.HandlerCollections = nil
    return catalog, require 'HandlerCollections'
end

describe("renaming and moving collections", function()
    local function fixture(smart)
        local root, members = {}, { helper.fakePhoto({ id = 1 }), helper.fakePhoto({ id = 2 }) }
        local trips = helper.fakeCollectionSet("Trips")
        local year = helper.fakeCollectionSet("2026", { parent = trips })
        trips.localIdentifier, year.localIdentifier = 10, 11
        local parent, name = trips, "City"
        local target = helper.fakeCollection(name, members, { smart = smart })
        target.localIdentifier = 12
        target.getName = function() return name end
        target.getParent = function() return parent end
        target.getSearchDescription = function()
            return { combine = "union", { combine = "intersect", { criteria = "rating", value = 4 } } }
        end
        target.getPhotos = function()
            assert.is_false(helper.insideWriteGate == true)
            return members
        end
        target.setName = function(_, value)
            assert.is_true(helper.insideWriteGate)
            name = value
            return true
        end
        local function children(set) return set and set.__childCollections() or root end
        table.insert(children(parent), target)
        target.setParent = function(_, value)
            assert.is_true(helper.insideWriteGate)
            assert.are.equal(target, table.remove(children(parent), 1))
            parent = value
            table.insert(children(parent), target)
        end
        local catalog, handler = setup({ collections = root, collectionSets = { trips } })
        return handler, target, year, catalog, members
    end

    it("renames a unique bare name, including a case-only change, and returns both listed paths", function()
        local handler, target = fixture()
        assert.are.same({ success = true, original_path = "Trips / City", path = "Trips / CITY" },
            handler.renameCollection({ collection_name = "City", new_name = "CITY" }))
        assert.are.equal("CITY", target:getName())
        assert.are.equal(2, #target:getPhotos())
    end)

    it("moves a smart collection through nested sets and back to the root without rebuilding its rules", function()
        local handler, target, year = fixture(true)
        local rules = target:getSearchDescription()
        local moved = handler.moveCollection({ collection_name = "Trips / City", parent = "trips / 2026" })
        assert.are.same({ success = true, original_path = "Trips / City", path = "Trips / 2026 / City" }, moved)
        assert.are.equal(year, target:getParent())
        assert.are.same({ success = true, original_path = moved.path, path = "City" },
            handler.moveCollection({ collection_name = moved.path, to_root = true }))
        assert.is_nil(target:getParent())
        assert.are.same(rules, target:getSearchDescription())
    end)

    it("rejects ambiguous sources, missing sets and sibling collisions before either setter", function()
        local handler, target, year = fixture()
        local other = helper.fakeCollection("City")
        table.insert(year.__childCollections(), other)
        target.setParent, target.setName = function() error("unexpected move") end, function() error("unexpected rename") end
        assert.has_error(function() handler.renameCollection({ collection_name = "City", new_name = "X" }) end,
            "2 collections are named 'City'; use a collection path")
        assert.has_error(function() handler.moveCollection({ collection_name = "Trips / City", parent = "Trips / X" }) end,
            "Collection set not found: Trips / X")
        assert.has_error(function() handler.moveCollection({ collection_name = "Trips / City", parent = "Trips / 2026" }) end,
            "Collection or collection set already exists: Trips / 2026 / City")
        assert.has_error(function() handler.renameCollection({ collection_name = "Trips / City", new_name = "2026" }) end,
            "Collection or collection set already exists: Trips / 2026")
        table.insert(year:getParent().__childCollections(), helper.fakeCollection("Beach"))
        assert.has_error(function() handler.renameCollection({ collection_name = "Trips / City", new_name = "beach" }) end,
            "Collection or collection set already exists: Trips / beach")
    end)

    it("requires a single new name or an explicit destination", function()
        local handler, _, _, catalog = fixture()
        for _, name in ipairs({ "", " ", "A / B", " X", "X/", false }) do
            assert.has_error(function() handler.renameCollection({ collection_name = "City", new_name = name }) end)
        end
        for _, args in ipairs({ {}, { parent = "Trips / " }, { to_root = false }, { parent = "Trips", to_root = true } }) do
            args.collection_name = "City"
            assert.has_error(function() handler.moveCollection(args) end)
        end
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)

    it("does not retarget a replacement collection found at the original path", function()
        local handler, target, year, catalog = fixture()
        local write = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(...)
            local replacement = helper.fakeCollection("City")
            replacement.localIdentifier = 99
            year:getParent().__childCollections()[1] = replacement
            return write(...)
        end
        assert.has_error(function() handler.renameCollection({ collection_name = "City", new_name = "Town" }) end,
            "Collection changed before writing: Trips / City")
        assert.are.equal("City", target:getName())
    end)

    it("refuses false success from Lightroom and checks the resulting path", function()
        local handler, target = fixture()
        target.setName = function() return false end
        target.setParent = function() end
        assert.has_error(function() handler.renameCollection({ collection_name = "City", new_name = "Town" }) end,
            "Lightroom refused to rename collection: Trips / City")
        assert.has_error(function() handler.moveCollection({ collection_name = "City", to_root = true }) end,
            "Could not verify collection at City after changing Trips / City")
    end)

    it("reports the saved path if membership changes before the write gate", function()
        local handler, target, _, catalog, members = fixture()
        local write = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(...)
            table.insert(members, helper.fakePhoto({ id = 3 }))
            return write(...)
        end
        assert.has_error(function() handler.renameCollection({ collection_name = "City", new_name = "Town" }) end,
            "Collection saved at Trips / Town, but rules or membership changed. Check the collection in Lightroom.")
        assert.are.equal("Town", target:getName())
        assert.are.equal(3, #target:getPhotos())
    end)

    it("detects swapped members with the same count and changed nested rules", function()
        for _, smart in ipairs({ false, true }) do
            local handler, target, _, _, members = fixture(smart)
            local rename = target.setName
            target.setName = function(...)
                if smart then
                    target.getSearchDescription = function() return { combine = "union" } end
                else
                    members[2] = helper.fakePhoto({ id = 3 })
                end
                return rename(...)
            end
            assert.has_error(function() handler.renameCollection({ collection_name = "City", new_name = "Town" }) end,
                "Collection saved at Trips / Town, but rules or membership changed. Check the collection in Lightroom.")
        end
    end)
end)

describe("HandlerCollections fractional and smart paths", function()
    it("floors a fractional offset and limit", function()
        local _, Handler = setup({ collections = { helper.fakeCollection("A", {}), helper.fakeCollection("B", {}) } })
        local r = Handler.listCollections({ offset = 0.5, limit = 1.5 })
        assert.are.equal(1, #r.collections)
        assert.are.equal("A", r.collections[1].name)
    end)

    it("reads a collection's photos before opening the write gate to delete it", function()
        local photo = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local collection = helper.fakeCollection("Smart", { photo }, { smart = true })
        local catalog, Handler = setup({ collections = { collection } })
        local inside, insideWrite = nil, false
        local photos = collection.getPhotos
        local withWrite = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(...)
            insideWrite = true
            local result = withWrite(...)
            insideWrite = false
            return result
        end
        collection.getPhotos = function(...)
            inside = insideWrite
            return photos(...)
        end
        local r = Handler.deleteCollection({ collection_name = "Smart" })
        assert.are.equal(1, r.photo_count)
        assert.is_false(inside)
        assert.is_true(collection.isDeleted())
    end)
end)

describe("HandlerCollections.listCollections", function()
    it("lists top-level collections", function()
        local _, Handler = setup({
            collections = {
                helper.fakeCollection("Trip", { 1, 2, 3 }),
                helper.fakeCollection("Family", { 1 }),
            },
        })
        local r = Handler.listCollections({})
        assert.are.equal(2, r.count)
        assert.are.equal("Trip", r.collections[1].name)
        assert.are.equal(3, r.collections[1].photoCount)
        assert.is_false(r.has_more)
    end)

    it("caps and paginates", function()
        local cols = {}
        for i = 1, 150 do
            table.insert(cols, helper.fakeCollection("c" .. i, {}))
        end
        local _, Handler = setup({ collections = cols })

        local r1 = Handler.listCollections({})
        assert.are.equal(150, r1.count)
        assert.are.equal(100, #r1.collections)
        assert.is_true(r1.has_more)

        local r2 = Handler.listCollections({ limit = 50, offset = 100 })
        assert.are.equal(150, r2.count)
        assert.are.equal(50, #r2.collections)
        assert.are.equal("c101", r2.collections[1].name)
        assert.is_false(r2.has_more)
    end)

    it("reads members of the returned page only, outside the read gate", function()
        local cols = {}
        local reads = {}
        local catalog
        for i = 1, 10 do
            local coll = helper.fakeCollection("c" .. i, { i }, { smart = i % 2 == 0 })
            coll.getPhotos = function()
                table.insert(reads, { name = "c" .. i, gated = catalog:isInsideReadAccess() })
                return { i }
            end
            table.insert(cols, coll)
        end
        local Handler
        catalog, Handler = setup({ collections = cols })

        local r = Handler.listCollections({ limit = 2, offset = 4 })

        assert.are.equal(10, r.count)
        assert.are.same({ { name = "c5", gated = false }, { name = "c6", gated = false } }, reads)
        assert.are.same({ name = "c6", type = "LrCollection", isSmartCollection = true, photoCount = 1 }, r.collections[2])
    end)

    it("descends into collection sets and prefixes names", function()
        local nested = helper.fakeCollection("Inside", {})
        local outerSet = {
            getName = function() return "Outer" end,
            getChildCollections = function() return { nested } end,
            getChildCollectionSets = function() return {} end,
        }
        local _, Handler = setup({ collectionSets = { outerSet } })
        local r = Handler.listCollections({})
        assert.are.equal(1, r.count)
        assert.are.equal("Outer / Inside", r.collections[1].name)
        assert.is_nil(r.collections[1].parent)
    end)
end)

describe("HandlerCollections.createCollection", function()
    it("creates a collection with the given name", function()
        local catalog, Handler = setup({})
        local r = Handler.createCollection({ name = "New Album" })
        assert.is_true(r.success)
        assert.is_nil(r.message)
        local created = catalog.getCreatedCollections()
        assert.are.equal(1, #created)
        assert.are.equal("New Album", created[1].getName())
    end)

    it("errors without name", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.createCollection({}) end)
    end)

    it("rejects an empty or whitespace-only name", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.createCollection({ name = "" }) end, "name is required")
        assert.has_error(function() Handler.createCollection({ name = "   " }) end, "name is required")
    end)

    it("rejects a duplicate name that would make lookup ambiguous", function()
        local existing = helper.fakeCollection("Album", {})
        local catalog, Handler = setup({ collections = { existing } })

        assert.has_error(
            function() Handler.createCollection({ name = "Album" }) end,
            "Collection already exists: Album")
        assert.is_nil(catalog.getCreatedCollections()[1])
    end)

    it("creates a top-level collection when parent is omitted", function()
        local catalog, Handler = setup({})
        local r = Handler.createCollection({ name = "Album" })
        assert.are.equal("Album", r.path)
        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(1, #catalog.getChildCollections())
    end)

    it("creates missing collection sets along a parent path", function()
        local catalog, Handler = setup({})

        local r = Handler.createCollection({ name = "City", parent = "Trips / 2026 / Coast" })

        assert.is_true(r.success)
        assert.are.equal("Trips / 2026 / Coast / City", r.path)
        assert.are.equal(3, #catalog.getCreatedCollectionSets())
        assert.are.equal(0, #catalog.getChildCollections())
        local listed = Handler.listCollections({})
        assert.are.equal(1, listed.count)
        assert.are.equal("Trips / 2026 / Coast / City", listed.collections[1].name)
        assert.is_nil(listed.collections[1].parent)
    end)

    it("reuses existing collection sets instead of duplicating them", function()
        local trips = helper.fakeCollectionSet("Trips")
        local year = helper.fakeCollectionSet("2026", { parent = trips })
        local catalog, Handler = setup({ collectionSets = { trips } })

        Handler.createCollection({ name = "One", parent = "Trips / 2026" })
        Handler.createCollection({ name = "Two", parent = "Trips / 2026" })

        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(1, #catalog.getChildCollectionSets())
        assert.are.equal(1, #trips.getChildCollectionSets())
        assert.are.equal(2, #year.getChildCollections())
    end)

    it("rejects a duplicate name within the same set", function()
        local trips = helper.fakeCollectionSet("Trips",
            { collections = { helper.fakeCollection("City", {}) } })
        local catalog, Handler = setup({ collectionSets = { trips } })

        assert.has_error(
            function() Handler.createCollection({ name = "City", parent = "Trips" }) end,
            "Collection already exists: Trips / City")
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("allows the same name in different sets", function()
        local catalog, Handler = setup({ collections = { helper.fakeCollection("City", {}) } })

        Handler.createCollection({ name = "City", parent = "A" })
        Handler.createCollection({ name = "City", parent = "B" })

        assert.are.equal(2, #catalog.getCreatedCollections())
        local names = {}
        for _, c in ipairs(Handler.listCollections({}).collections) do
            table.insert(names, c.name)
        end
        assert.are.same({ "City", "A / City", "B / City" }, names)
    end)

    it("rejects a parent path with an empty set name", function()
        local catalog, Handler = setup({})
        for _, parent in ipairs({ "Trips /  / City", " / Trips", "Trips / " }) do
            assert.has_error(
                function() Handler.createCollection({ name = "X", parent = parent }) end,
                "parent contains an empty collection set name: " .. parent)
        end
        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("rejects a parent that is not a set path instead of ignoring it", function()
        local catalog, Handler = setup({})
        assert.has_error(function() Handler.createCollection({ name = "X", parent = 5 }) end,
            "parent must be a collection set path")
        for _, parent in ipairs({ "", "   " }) do
            assert.has_error(
                function() Handler.createCollection({ name = "X", parent = parent }) end,
                "parent contains an empty collection set name: " .. parent)
        end
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("rejects a set name left over from a malformed separator", function()
        local catalog, Handler = setup({})
        local cases = {
            { "Trips /", "Trips /" },
            { "Trips / /City", "/City" },
            { "Trips/ ", "Trips/ " },
            { "Trips /  City", " City" },
        }
        for _, case in ipairs(cases) do
            assert.has_error(
                function() Handler.createCollection({ name = "X", parent = case[1] }) end,
                string.format(
                    "parent has a malformed collection set name '%s'; separate sets with ' / ': %s",
                    case[2], case[1]))
        end
        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("keeps slashes inside a set name", function()
        local _, Handler = setup({})
        local r = Handler.createCollection({ name = "X", parent = "AC/DC" })
        assert.are.equal("AC/DC / X", r.path)
    end)

    it("reuses an existing set whose name differs only in case", function()
        local trips = helper.fakeCollectionSet("Trips")
        local catalog, Handler = setup({ collectionSets = { trips } })

        local r = Handler.createCollection({ name = "City", parent = "trips / 2026" })

        assert.are.equal("Trips / 2026 / City", r.path)
        assert.are.equal(1, #catalog.getCreatedCollectionSets())
        assert.are.equal(1, #catalog.getChildCollectionSets())
        assert.are.equal(1, #trips.getChildCollectionSets())
    end)

    it("rejects a duplicate that differs only in case", function()
        local trips = helper.fakeCollectionSet("Trips",
            { collections = { helper.fakeCollection("City", {}) } })
        local catalog, Handler = setup({ collections = { helper.fakeCollection("Album", {}) },
            collectionSets = { trips } })

        assert.has_error(
            function() Handler.createCollection({ name = "city", parent = "Trips" }) end,
            "Collection already exists: Trips / city")
        assert.has_error(function() Handler.createCollection({ name = "ALBUM" }) end,
            "Collection already exists: ALBUM")
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("rejects a collection named like a sibling set instead of reporting success", function()
        local inner = helper.fakeCollectionSet("Inner")
        local outer = helper.fakeCollectionSet("Outer", { sets = { inner } })
        local catalog, Handler = setup({ collectionSets = { outer } })

        assert.has_error(
            function() Handler.createCollection({ name = "inner", parent = "Outer" }) end,
            "A collection set named 'Inner' already exists in Outer")
        assert.has_error(function() Handler.createCollection({ name = "Outer" }) end,
            "A collection set named 'Outer' already exists at the top level")
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("rejects a parent level that is a collection", function()
        local catalog, Handler = setup({ collections = { helper.fakeCollection("Album", {}) } })

        assert.has_error(
            function() Handler.createCollection({ name = "X", parent = "album / 2026" }) end,
            "parent 'album' names a collection, not a collection set")
        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("fails when Lightroom returns no collection", function()
        local catalog, Handler = setup({})
        catalog.createCollection = function() return nil end

        assert.has_error(function() Handler.createCollection({ name = "X", parent = "Trips" }) end,
            "Lightroom did not create collection: Trips / X")
    end)

    it("rolls back the new sets when Lightroom returns no set", function()
        local catalog, Handler = setup({})
        local create = catalog.createCollectionSet
        catalog.createCollectionSet = function(self, name, parent, canReturnPrior)
            if name == "2026" then return nil end
            return create(self, name, parent, canReturnPrior)
        end

        assert.has_error(
            function() Handler.createCollection({ name = "X", parent = "Trips / 2026" }) end,
            "Lightroom did not create collection set: 2026")
        assert.are.equal(0, #catalog.getChildCollectionSets())
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    -- Lightroom raises "Can't get collection information after creating
    -- collection inside the same withWriteAccessDo function" when a new set is
    -- read in the transaction that created it, so the handler needs separate
    -- gates. The fake raises the same error.
    it("does not read a new collection set in the gate that created it", function()
        local catalog, Handler = setup({})

        Handler.createCollection({ name = "City", parent = "Trips / 2026" })

        assert.are.equal(2, catalog.getWriteAccessCount())
        local naive = setup({})
        assert.has_error(function()
            naive:withWriteAccessDo("Single gate", function()
                local set = naive:createCollectionSet("Trips", nil, true)
                set:getChildCollections()
            end)
        end, "Can't get collection information after creating collection"
            .. " inside the same withWriteAccessDo function")
    end)
end)

describe("smart collection rules", function()
    local target = { collection_name = "Review" }
    local rating = { criteria = "rating", operation = "==", value = 5 }

    it("round trips all filter families, including exclusive SDK date bounds", function()
        local _, handler = setup()
        handler.createSmartCollection({ name = "Review", rating = 5 })
        for _, filters in ipairs({
            { filename = "abc", keywords = { "Trip", "City" }, rating = 0, flag = "none", color_label = "none",
                camera = "Test", lens = "Zoom", folder = "Images", iso = 100, focal_length = 35.5,
                file_type = "RAW", edited = false, start_date = "2024-03-01" },
            { end_date = "2024-02-29", flag = "reject", color_label = "purple", edited = true },
            { start_date = "2023-12-31", end_date = "2024-01-01", flag = "pick" },
        }) do
            handler.setSmartCollectionRules({ collection_name = "Review", filters = filters })
            local result = handler.getSmartCollectionRules(target)
            assert.is_true(result.editable)
            assert.are.same(filters, result.filters)
        end
    end)

    it("preserves nested groups, unknown terms and their fields across JSON", function()
        local catalog, handler = setup()
        local unknown = { criteria = "future", operation = "within", value = { "a", "b" }, value2 = 4, extra = false }
        catalog:withWriteAccessDo("Setup", function()
            catalog:createSmartCollection("Review", { combine = "intersect", rating,
                { combine = "union", unknown, rating } })
        end)
        local json = require "JSON"
        local result = json:decode(json:encode(handler.getSmartCollectionRules(target)))
        assert.are.same({ editable = false, description = { combine = "intersect",
            rules = { rating, { combine = "union", rules = { unknown, rating } } } } }, result)
        assert.has_error(function()
            handler.setSmartCollectionRules({ collection_name = "Review", filters = { rating = 1 } })
        end)
        assert.are.same(result, handler.getSmartCollectionRules(target))
    end)

    it("refuses lossy replacements even if the collection changed since inspection", function()
        local catalog, handler = setup()
        handler.createSmartCollection({ name = "Review", rating = 5 })
        assert.is_true(handler.getSmartCollectionRules(target).editable)
        local collection = catalog:getCreatedCollections()[1]
        for _, desc in ipairs({
            { combine = "union", rating }, { combine = "intersect", rating, rating },
            { combine = "intersect", rating, extra = true },
            { combine = "intersect", { criteria = "rating", operation = ">=", value = 5 } },
            { combine = "intersect", { criteria = "rating", operation = "==", value = 5, extra = false } },
            { combine = "intersect", { criteria = "captureTime", operation = ">", value = "yesterday" } },
            { combine = "intersect", { criteria = "pick", operation = "==", value = 2 } },
        }) do
            catalog:withWriteAccessDo("Edit", function() collection:setSearchDescription(desc) end)
            assert.is_false(handler.getSmartCollectionRules(target).editable)
            assert.has_error(function()
                handler.setSmartCollectionRules({ collection_name = "Review", filters = { rating = 3 } })
            end, "Cannot replace unsupported smart collection rules without losing information")
            assert.are.equal(desc, collection:getSearchDescription())
        end
    end)

    it("requires a unique smart target and updates only the named path", function()
        local _, handler = setup({ collections = { helper.fakeCollection("Regular") } })
        for _, parent in ipairs({ "A", "B" }) do
            handler.createSmartCollection({ name = "Review", parent = parent, rating = 5 })
        end
        local function set(name)
            return handler.setSmartCollectionRules({ collection_name = name, filters = { rating = 2 } })
        end
        for _, name in ipairs({ "Review", "Regular", "Missing", "" }) do
            assert.has_error(function() handler.getSmartCollectionRules({ collection_name = name }) end)
            assert.has_error(function() set(name) end)
        end
        assert.is_true(set("A / Review").success)
        assert.are.equal(2, handler.getSmartCollectionRules({ collection_name = "A / Review" }).filters.rating)
        assert.are.equal(5, handler.getSmartCollectionRules({ collection_name = "B / Review" }).filters.rating)
    end)

    it("rejects invalid and partially understood input before opening a write gate", function()
        local catalog, handler = setup()
        for _, filters in ipairs({ {}, { rating = 6 }, { rating = 1.5 }, { rating = 1, unknown = true },
            { rating = 2, keywords = {} }, { filename = " " }, { start_date = "2026-02-30" } }) do
            assert.has_error(function() handler.setSmartCollectionRules({ collection_name = "Review", filters = filters }) end)
        end
        assert.are.equal(0, catalog:getWriteAccessCount())
    end)
end)

describe("HandlerCollections.createSmartCollection", function()
    it("saves the same intersecting search description as searchPhotos", function()
        local catalog, Handler = setup()
        local args = { name = "Review", rating = 5, edited = false, focal_length = 35,
            camera = "Test", keywords = { "Trip" }, start_date = "2026-01-01" }
        local r = Handler.createSmartCollection(args)
        local created = catalog:getCreatedCollections()[1]
        assert.is_true(r.success)
        assert.are.equal("Review", r.path)
        assert.is_nil(r.message)
        assert.is_true(created:isSmartCollection())
        assert.are.same(require('HandlerSearch').buildSearchDesc(args), created:getSearchDescription())
        assert.is_true(Handler.listCollections({}).collections[1].isSmartCollection)
    end)

    it("makes the smart collection readable only after its creating gate returns", function()
        local catalog = helper.fakeCatalog()
        local created
        catalog:withWriteAccessDo("Create", function()
            created = catalog:createSmartCollection("Review", { combine = "intersect",
                { criteria = "rating", operation = "==", value = 5 } }, nil, false)
            assert.has_error(function() created:getName() end,
                "Smart collection is unavailable until its write gate returns")
        end)
        assert.are.equal("Review", created:getName())
    end)

    it("creates missing parent sets while reusing existing sets", function()
        local trips = helper.fakeCollectionSet("Trips")
        local catalog, Handler = setup({ collectionSets = { trips } })
        local r = Handler.createSmartCollection({ name = "Review", parent = "Trips / 2026", rating = 5 })
        assert.are.equal("Trips / 2026 / Review", r.path)
        assert.are.equal(1, #catalog:getCreatedCollectionSets())
        assert.is_true(trips:getChildCollectionSets()[1]:getChildCollections()[1]:isSmartCollection())
    end)

    it("rejects a duplicate name without creating anything", function()
        local catalog, Handler = setup({ collections = { helper.fakeCollection("Review") } })
        assert.has_error(function()
            Handler.createSmartCollection({ name = "review", rating = 5 })
        end, "Collection already exists: review")
        assert.are.equal(0, #catalog:getCreatedCollections())
        assert.are.equal(0, #catalog:getCreatedCollectionSets())
    end)

    it("rejects missing and invalid filters before creating parent sets", function()
        local catalog, Handler = setup()
        for _, args in ipairs({
            { name = "Review", parent = "Trips / 2026" },
            { name = "Review", parent = "Trips / 2026", keywords = {} },
            { name = "Review", parent = "Trips / 2026", focal_length = 0 },
            { name = "Review", parent = "Trips / 2026", edited = "false" },
            { name = "Review", parent = "Trips / 2026", start_date = "2026-02-30" },
        }) do
            assert.has_error(function() Handler.createSmartCollection(args) end)
        end
        assert.are.equal(0, #catalog:getCreatedCollections())
        assert.are.equal(0, #catalog:getCreatedCollectionSets())
        assert.are.equal(0, catalog:getWriteAccessCount())
    end)

    it("accepts false and zero valued filters", function()
        local catalog, Handler = setup()
        Handler.createSmartCollection({ name = "Unedited", edited = false })
        Handler.createSmartCollection({ name = "Unrated", rating = 0 })
        assert.are.equal(2, #catalog:getCreatedCollections())
    end)

    it("reports an SDK creation failure", function()
        local _, Handler = setup()
        local catalog = import('LrApplication').activeCatalog()
        catalog.createSmartCollection = function() return nil end
        assert.has_error(function() Handler.createSmartCollection({ name = "Review", rating = 5 }) end,
            "Lightroom did not create collection: Review")
    end)
end)

describe("HandlerCollections.addToCollection", function()
    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local target = helper.fakeCollection("Target", {})
        local catalog, Handler = setup({ photos = { p1 }, collections = { target } })

        Handler.addToCollection({ collection_name = "Target", photo_ids = { "1" } })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("adds matching photos to the named collection", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Target", {})
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target } })

        local r = Handler.addToCollection({
            collection_name = "Target",
            photo_ids = { "1", "2" },
        })

        assert.is_true(r.success)
        assert.are.equal(2, r.added)
        assert.are.equal(2, #target.getAddedPhotos())
    end)

    it("errors when collection not found", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.addToCollection({ collection_name = "Nope", photo_ids = { "1" } })
        end)
    end)

    -- Resolving ids scans the whole catalog, which on a large library outruns
    -- the server's request timeout. Paying that before noticing a typo'd
    -- collection name turns a clear "Collection not found" into no answer.
    it("rejects an unknown collection without scanning the catalog", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ photos = { p1 } })

        assert.has_error(function()
            Handler.addToCollection({ collection_name = "Nope", photo_ids = { "/missing.raw" } })
        end)

        assert.are.equal(0, catalog.getQueryCount())
    end)

    it("reports ids that matched no photo", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local target = helper.fakeCollection("Target", {})
        local _, Handler = setup({ photos = { p1 }, collections = { target } })

        local r = Handler.addToCollection({
            collection_name = "Target",
            photo_ids = { "1", "ghost" },
        })

        assert.are.equal(1, r.added)
        assert.are.same({ "ghost" }, r.missing)
        assert.is_nil(r.message)
    end)

    it("adds to a nested collection addressed by its listed path", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local top = helper.fakeCollection("Shared", {})
        local nested = helper.fakeCollection("Shared", {})
        local outer = helper.fakeCollectionSet("Outer", { collections = { nested } })
        local _, Handler = setup({ photos = { p1 }, collections = { top }, collectionSets = { outer } })

        local r = Handler.addToCollection({ collection_name = "Outer / Shared", photo_ids = { "1" } })

        assert.are.equal(1, r.added)
        assert.are.same({ p1 }, nested.getAddedPhotos())
        assert.are.same({}, top.getAddedPhotos())
    end)

    it("rejects an ambiguous name without adding to either collection", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local first = helper.fakeCollection("Shared", {})
        local second = helper.fakeCollection("Shared", {})
        local a = helper.fakeCollectionSet("A", { collections = { first } })
        local b = helper.fakeCollectionSet("B", { collections = { second } })
        local catalog, Handler = setup({ photos = { p1 }, collectionSets = { a, b } })

        assert.has_error(function()
            Handler.addToCollection({ collection_name = "Shared", photo_ids = { "1" } })
        end, "2 collections are named 'Shared'; use a collection path")

        assert.are.same({}, first.getAddedPhotos())
        assert.are.same({}, second.getAddedPhotos())
        assert.are.equal(0, catalog.getQueryCount())
    end)

    -- A top-level collection's listed path is its bare name, so it must win
    -- over nested namesakes or no name would reach it.
    it("adds to a top-level collection by name beside a nested namesake", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local top = helper.fakeCollection("Shared", {})
        local nested = helper.fakeCollection("Shared", {})
        local outer = helper.fakeCollectionSet("Outer", { collections = { nested } })
        local _, Handler = setup({ photos = { p1 }, collections = { top },
            collectionSets = { outer } })

        local r = Handler.addToCollection({ collection_name = "Shared", photo_ids = { "1" } })

        assert.are.equal(1, r.added)
        assert.are.same({ p1 }, top.getAddedPhotos())
        assert.are.same({}, nested.getAddedPhotos())
    end)

    it("errors without required args", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.addToCollection({ photo_ids = { "1" } }) end)
        assert.has_error(function() Handler.addToCollection({ collection_name = "X" }) end)
    end)
end)

describe("HandlerCollections.removeFromCollection", function()
    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local target = helper.fakeCollection("Target", { p1 })
        local catalog, Handler = setup({ photos = { p1 }, collections = { target } })

        Handler.removeFromCollection({ collection_name = "Target", photo_ids = { "1" } })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("removes member photos and leaves the rest of the collection", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local p3 = helper.fakePhoto({ id = "3", path = "/c.jpg" })
        local target = helper.fakeCollection("Target", { p1, p2, p3 })
        local _, Handler = setup({ photos = { p1, p2, p3 }, collections = { target } })

        local r = Handler.removeFromCollection({ collection_name = "Target", photo_ids = { "1", "3" } })

        assert.is_true(r.success)
        assert.are.equal(2, r.removed)
        assert.are.same({ p2 }, target.getPhotos())
    end)

    it("counts photos that were not in the collection instead of claiming them removed", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Target", { p1 })
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target } })

        local r = Handler.removeFromCollection({ collection_name = "Target", photo_ids = { "1", "2" } })

        assert.are.equal(1, r.removed)
        assert.are.equal(1, r.not_in_collection)
        assert.are.same({ p1 }, target.getRemovedPhotos())
    end)

    it("counts a photo once when its id and path are repeated", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Target", { p1, p2 })
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target } })

        local r = Handler.removeFromCollection({
            collection_name = "Target",
            photo_ids = { "1", "/a.jpg", "1" },
        })

        assert.are.equal(1, r.removed)
        assert.are.equal(0, r.not_in_collection)
        assert.are.same({ p2 }, target.getPhotos())
    end)

    it("finds a collection inside a collection set", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local nested = helper.fakeCollection("Inside", { p1 })
        local outerSet = {
            getName = function() return "Outer" end,
            getChildCollections = function() return { nested } end,
            getChildCollectionSets = function() return {} end,
        }
        local _, Handler = setup({ photos = { p1 }, collectionSets = { outerSet } })

        local r = Handler.removeFromCollection({ collection_name = "Inside", photo_ids = { "1" } })

        assert.are.equal(1, r.removed)
    end)

    it("accepts a nested collection path returned by listing", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local nested = helper.fakeCollection("Inside", { p1 })
        local outerSet = {
            getName = function() return "Outer" end,
            getChildCollections = function() return { nested } end,
            getChildCollectionSets = function() return {} end,
        }
        local _, Handler = setup({ photos = { p1 }, collectionSets = { outerSet } })
        local listed = Handler.listCollections({})

        local r = Handler.removeFromCollection({
            collection_name = listed.collections[1].name,
            photo_ids = { "1" },
        })

        assert.are.equal(1, r.removed)
        assert.are.same({}, nested.getPhotos())
    end)

    it("rejects an ambiguous name without changing either collection", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local first = helper.fakeCollection("Shared", { p1 })
        local second = helper.fakeCollection("Shared", { p1 })
        local a = helper.fakeCollectionSet("A", { collections = { first } })
        local b = helper.fakeCollectionSet("B", { collections = { second } })
        local catalog, Handler = setup({ photos = { p1 }, collectionSets = { a, b } })

        assert.has_error(function()
            Handler.removeFromCollection({ collection_name = "Shared", photo_ids = { "1" } })
        end, "2 collections are named 'Shared'; use a collection path")

        assert.are.same({ p1 }, first.getPhotos())
        assert.are.same({ p1 }, second.getPhotos())
        assert.are.equal(0, catalog.getQueryCount())
    end)

    it("removes from a top-level collection by name beside a nested namesake", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local top = helper.fakeCollection("Shared", { p1 })
        local nested = helper.fakeCollection("Shared", { p1 })
        local outer = helper.fakeCollectionSet("Outer", { collections = { nested } })
        local _, Handler = setup({ photos = { p1 }, collections = { top },
            collectionSets = { outer } })

        local r = Handler.removeFromCollection({ collection_name = "Shared", photo_ids = { "1" } })

        assert.are.equal(1, r.removed)
        assert.are.same({}, top.getPhotos())
        assert.are.same({ p1 }, nested.getPhotos())
    end)

    it("reports ids that matched no photo", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local target = helper.fakeCollection("Target", { p1 })
        local _, Handler = setup({ photos = { p1 }, collections = { target } })

        local r = Handler.removeFromCollection({ collection_name = "Target", photo_ids = { "1", "ghost" } })

        assert.are.equal(1, r.removed)
        assert.are.same({ "ghost" }, r.missing)
        assert.is_nil(r.message)
    end)

    it("rejects an unknown or smart collection without scanning the catalog", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local smart = helper.fakeCollection("Five Stars", { p1 }, { smart = true })
        local catalog, Handler = setup({ photos = { p1 }, collections = { smart } })

        assert.has_error(function()
            Handler.removeFromCollection({ collection_name = "Nope", photo_ids = { "1" } })
        end, "Collection not found: Nope")
        assert.has_error(function()
            Handler.removeFromCollection({ collection_name = "Five Stars", photo_ids = { "1" } })
        end, "Cannot remove photos from a smart collection: Five Stars")

        assert.are.equal(0, catalog.getQueryCount())
        assert.are.same({}, smart.getRemovedPhotos())
    end)

    it("errors without required args", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.removeFromCollection({ photo_ids = { "1" } }) end,
            "collection_name is required")
        assert.has_error(function() Handler.removeFromCollection({ collection_name = "X" }) end,
            "photo_ids is required")
    end)
end)

describe("HandlerCollections.deleteCollection", function()
    it("deletes the named collection and reports how many photos it held", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Temp", { p1, p2 })
        local other = helper.fakeCollection("Keep", { p1 })
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target, other } })

        local r = Handler.deleteCollection({ collection_name = "Temp" })

        assert.is_true(r.success)
        assert.are.equal(2, r.photo_count)
        assert.are.equal("Photos stay in the catalog.", r.message)
        assert.is_true(target.isDeleted())
        assert.is_false(other.isDeleted())
    end)

    it("refuses to guess when several nested collections share the name", function()
        local first = helper.fakeCollection("Temp", {})
        local second = helper.fakeCollection("Temp", {})
        local a = helper.fakeCollectionSet("A", { collections = { first } })
        local b = helper.fakeCollectionSet("B", { collections = { second } })
        local _, Handler = setup({ collectionSets = { a, b } })

        assert.has_error(function() Handler.deleteCollection({ collection_name = "Temp" }) end,
            "2 collections are named 'Temp'; use a collection path")
        assert.is_false(first.isDeleted())
        assert.is_false(second.isDeleted())
    end)

    it("deletes the top-level collection by name beside a nested namesake", function()
        local top = helper.fakeCollection("Temp", {})
        local nested = helper.fakeCollection("Temp", {})
        local outer = helper.fakeCollectionSet("Outer", { collections = { nested } })
        local _, Handler = setup({ collections = { top }, collectionSets = { outer } })

        Handler.deleteCollection({ collection_name = "Temp" })

        assert.is_true(top.isDeleted())
        assert.is_false(nested.isDeleted())
    end)

    it("deletes the nested collection selected by its listed path", function()
        local top = helper.fakeCollection("Temp", {})
        local nested = helper.fakeCollection("Temp", {})
        local outerSet = {
            getName = function() return "Outer" end,
            getChildCollections = function() return { nested } end,
            getChildCollectionSets = function() return {} end,
        }
        local _, Handler = setup({ collections = { top }, collectionSets = { outerSet } })

        local r = Handler.deleteCollection({ collection_name = "Outer / Temp" })

        assert.is_true(r.success)
        assert.is_false(top.isDeleted())
        assert.is_true(nested.isDeleted())
    end)

    it("errors on an unknown collection or a missing name", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.deleteCollection({ collection_name = "Nope" }) end,
            "Collection not found: Nope")
        assert.has_error(function() Handler.deleteCollection({}) end, "collection_name is required")
        assert.has_error(function() Handler.deleteCollection({ collection_name = "" }) end,
            "collection_name is required")
    end)
end)

describe("HandlerCollections.getCollectionPhotos", function()
    local function photos(n)
        local out = {}
        for i = 1, n do
            out[i] = helper.fakePhoto({
                id = tostring(i), path = "/p" .. i .. ".jpg", fileName = "p" .. i .. ".jpg",
                rating = i % 5, dateTimeOriginal = "2026-01-0" .. (i % 9 + 1),
            })
        end
        return out
    end

    local function set(name, collections, childSets)
        return {
            getName = function() return name end,
            getChildCollections = function() return collections or {} end,
            getChildCollectionSets = function() return childSets or {} end,
        }
    end

    it("includes revision metadata only on requested pages without revealing paths", function()
        local ps = photos(3)
        ps[2]:setRawMetadata("lastEditTime", 1234.5)
        ps[2]:setRawMetadata("editCount", 0)
        local _, Handler = setup({ photos = ps, collections = { helper.fakeCollection("Trip", ps) } })
        local args = { collection_name = "Trip", offset = 1, limit = 2, include_revision = true }
        local page = Handler.getCollectionPhotos(args)
        assert.are.equal("uuid-2", page.photos[1].uuid)
        assert.are.equal(1234.5, page.photos[1].lastEditTime)
        assert.are.equal(0, page.photos[1].editCount)
        assert.is_nil(page.photos[1].path)
        assert.are.equal("uuid-3", page.photos[2].uuid)
        assert.is_nil(page.photos[2].lastEditTime)
        args.include_revision = false
        local plain = Handler.getCollectionPhotos(args).photos[1]
        assert.is_nil(plain.uuid)
        assert.is_nil(plain.editCount)
        assert.is_nil(plain.lastEditTime)
    end)

    it("returns a regular collection's photos in the search_photos shape", function()
        local ps = photos(2)
        local _, Handler = setup({ photos = ps, collections = { helper.fakeCollection("Trip", ps) } })

        local r = Handler.getCollectionPhotos({ collection_name = "Trip" })

        assert.are.equal(2, r.count)
        assert.is_false(r.has_more)
        assert.are.same({
            id = "1", filename = "p1.jpg", rating = 1, dateTimeOriginal = "2026-01-02",
        }, r.photos[1])
        assert.are.equal("2", r.photos[2].id)
        assert.are.same(r, Handler.getCollectionPhotos({ collection_name = "Trip", include_path = false }))
        local full = Handler.getCollectionPhotos({ collection_name = "Trip", include_path = true })
        assert.are.equal("/p1.jpg", full.photos[1].path)
        assert.are.equal("/p2.jpg", full.photos[2].path)
        full.photos[1].path = nil
        full.photos[2].path = nil
        assert.are.same(r, full)
    end)

    it("finds a collection nested two sets deep, by bare name or listed path", function()
        local ps = photos(1)
        local deep = helper.fakeCollection("Deep", ps)
        local _, Handler = setup({ photos = ps,
            collectionSets = { set("Outer", {}, { set("Inner", { deep }) }) } })

        assert.are.equal(1, Handler.getCollectionPhotos({ collection_name = "Deep" }).count)
        local row = Handler.listCollections({}).collections[1]
        assert.are.same({ name = "Outer / Inner / Deep", type = "LrCollection",
            isSmartCollection = false, photoCount = 1 }, row)
        local listed = row.name
        assert.are.equal("Outer / Inner / Deep", listed)
        assert.are.equal("1", Handler.getCollectionPhotos({ collection_name = listed }).photos[1].id)
    end)

    it("returns a smart collection's photos, querying outside the read gate", function()
        local ps = photos(3)
        local smart = helper.fakeCollection("Five stars", ps, { smart = true })
        local catalog, Handler = setup({ photos = ps, collections = { smart } })
        local insideGate = nil
        smart.getPhotos = function()
            insideGate = catalog:isInsideReadAccess()
            return ps
        end

        local r = Handler.getCollectionPhotos({ collection_name = "Five stars" })

        assert.are.equal(3, r.count)
        assert.is_false(insideGate)
    end)

    it("pages with limit and offset, flooring fractions", function()
        local ps = photos(5)
        local _, Handler = setup({ photos = ps, collections = { helper.fakeCollection("Trip", ps) } })

        local r = Handler.getCollectionPhotos({ collection_name = "Trip", limit = 2, offset = 1.7 })
        assert.are.equal(5, r.count)
        assert.are.same({ "2", "3" }, { r.photos[1].id, r.photos[2].id })
        assert.is_true(r.has_more)

        local last = Handler.getCollectionPhotos({ collection_name = "Trip", limit = 2, offset = 4 })
        assert.are.equal(1, #last.photos)
        assert.is_false(last.has_more)

        local defaults = Handler.getCollectionPhotos({ collection_name = "Trip" })
        assert.are.equal(5, #defaults.photos)
    end)

    it("rejects an ambiguous bare name but accepts its path", function()
        local ps = photos(2)
        local first = helper.fakeCollection("Shared", { ps[1] })
        local second = helper.fakeCollection("Shared", { ps[2] })
        local _, Handler = setup({ photos = ps,
            collectionSets = { set("A", { first }), set("B", { second }) } })

        assert.has_error(function() Handler.getCollectionPhotos({ collection_name = "Shared" }) end,
            "2 collections are named 'Shared'; use a collection path")
        assert.are.equal("2", Handler.getCollectionPhotos({ collection_name = "B / Shared" }).photos[1].id)
    end)

    it("reads a top-level collection by name beside a nested namesake", function()
        local ps = photos(2)
        local top = helper.fakeCollection("Shared", { ps[1] })
        local nested = helper.fakeCollection("Shared", { ps[2] })
        local _, Handler = setup({ photos = ps, collections = { top },
            collectionSets = { set("Outer", { nested }) } })

        assert.are.equal("1", Handler.getCollectionPhotos({ collection_name = "Shared" }).photos[1].id)
        assert.are.equal("2", Handler.getCollectionPhotos({ collection_name = "Outer / Shared" }).photos[1].id)
    end)

    it("errors on an unknown collection or a missing name", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.getCollectionPhotos({ collection_name = "Nope" }) end,
            "Collection not found: Nope")
        assert.has_error(function() Handler.getCollectionPhotos({}) end, "collection_name is required")
        assert.has_error(function() Handler.getCollectionPhotos({ collection_name = "" }) end,
            "collection_name is required")
    end)
end)

describe("HandlerCollections.deleteCollectionSet", function()
    it("deletes an empty collection set found ignoring case and reports its stored path", function()
        local outer = helper.fakeCollectionSet("Culling")
        local empty = helper.fakeCollectionSet("Done", { parent = outer })
        local keep = helper.fakeCollectionSet("Keep", { parent = outer })
        local catalog, Handler = setup({ collectionSets = { outer } })

        local r = Handler.deleteCollectionSet({ collection_set = "culling / done" })

        assert.is_true(r.success)
        assert.are.equal("Culling / Done", r.path)
        assert.are.same({}, r.deleted_collections)
        assert.are.equal(0, r.deleted_sets)
        assert.are.equal("Photos stay in the catalog.", r.message)
        assert.is_true(empty.isDeleted())
        assert.is_false(keep.isDeleted())
        assert.is_false(outer.isDeleted())
        assert.are.same({ keep }, outer:getChildCollectionSets())
        assert.are.same({ outer }, catalog:getChildCollectionSets())
    end)

    it("refuses a set with contents unless delete_contents is true, deleting nothing", function()
        local photo = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local batch = helper.fakeCollection("Batch 1", { photo })
        local outer = helper.fakeCollectionSet("Culling", { collections = { batch } })
        local inner = helper.fakeCollectionSet("Old", { parent = outer })
        local catalog, Handler = setup({ photos = { photo }, collectionSets = { outer } })
        local writes = catalog:getWriteAccessCount()

        assert.has_error(function() Handler.deleteCollectionSet({ collection_set = "Culling" }) end,
            "Collection set 'Culling' contains 1 collections and 1 collection sets; "
                .. "pass delete_contents: true to delete them too (photos stay in the catalog)")
        assert.are.equal(writes, catalog:getWriteAccessCount())
        assert.is_false(batch.isDeleted())
        assert.is_false(inner.isDeleted())
        assert.is_false(outer.isDeleted())
    end)

    it("with delete_contents deletes every collection and set inside it, then the set", function()
        local order = {}
        local function tracked(item, label)
            local delete = item.delete
            item.delete = function(...)
                order[#order + 1] = label
                return delete(...)
            end
            return item
        end
        local top = tracked(helper.fakeCollection("Top", {}), "Top")
        local deep = tracked(helper.fakeCollection("Deep", {}), "Deep")
        local outer = tracked(helper.fakeCollectionSet("Outer", { collections = { top } }), "Outer")
        local inner = tracked(helper.fakeCollectionSet("Inner", { parent = outer, collections = { deep } }), "Inner")
        local leaf = tracked(helper.fakeCollectionSet("Leaf", { parent = inner }), "Leaf")
        local other = helper.fakeCollection("Other", {})
        local catalog, Handler = setup({ collections = { other }, collectionSets = { outer } })

        local r = Handler.deleteCollectionSet({ collection_set = "Outer", delete_contents = true })

        assert.are.same({ "Outer / Top", "Outer / Inner / Deep" }, r.deleted_collections)
        assert.are.equal(2, r.deleted_sets)
        assert.are.same({ "Top", "Deep", "Leaf", "Inner", "Outer" }, order)
        for _, item in ipairs({ top, deep, outer, inner, leaf }) do
            assert.is_true(item.isDeleted())
        end
        assert.is_false(other.isDeleted())
        assert.are.same({}, catalog:getChildCollectionSets())
    end)

    it("fails when Lightroom keeps the set", function()
        local outer = helper.fakeCollectionSet("Outer")
        outer.delete = function() end
        local _, Handler = setup({ collectionSets = { outer } })

        assert.has_error(function() Handler.deleteCollectionSet({ collection_set = "Outer" }) end,
            "Lightroom did not delete collection set 'Outer'")
    end)

    it("refuses when the set changed between the check and the delete", function()
        local outer = helper.fakeCollectionSet("Outer")
        local catalog, Handler = setup({ collectionSets = { outer } })
        local withWrite = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(...)
            helper.fakeCollectionSet("Sneaked in", { parent = outer })
            return withWrite(...)
        end

        assert.has_error(function() Handler.deleteCollectionSet({ collection_set = "Outer" }) end,
            "Collection set 'Outer' changed while deleting; nothing was deleted")
        assert.is_false(outer.isDeleted())
    end)

    it("refuses when a collection was swapped for another between the check and the delete", function()
        local keepers = helper.fakeCollection("Keepers", {})
        local picks = helper.fakeCollection("Client Picks", {})
        local members = { keepers }
        local outer = helper.fakeCollectionSet("Outer", { collections = members })
        local catalog, Handler = setup({ collectionSets = { outer } })
        local withWrite = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(...)
            keepers.isDeleted = function() return true end
            members[#members + 1] = picks
            return withWrite(...)
        end

        assert.has_error(function()
            Handler.deleteCollectionSet({ collection_set = "Outer", delete_contents = true })
        end, "Collection set 'Outer' changed while deleting; nothing was deleted")
        assert.is_false(picks.isDeleted())
        assert.is_false(outer.isDeleted())
    end)

    it("refuses a path that also names a set with ' / ' in its own name", function()
        local literal = helper.fakeCollectionSet("Trips / 2026")
        local trips = helper.fakeCollectionSet("Trips")
        local nested = helper.fakeCollectionSet("2026", { parent = trips })
        local _, Handler = setup({ collectionSets = { literal, trips } })

        assert.has_error(function()
            Handler.deleteCollectionSet({ collection_set = "trips / 2026", delete_contents = true })
        end, "Collection set path 'trips / 2026' is ambiguous: the set 'Trips / 2026' has ' / ' in its name; "
            .. "rename it in Lightroom first")
        assert.is_false(literal.isDeleted())
        assert.is_false(nested.isDeleted())
    end)

    it("names the deleted contents when Lightroom keeps the set itself", function()
        local top = helper.fakeCollection("Top", {})
        local outer = helper.fakeCollectionSet("Outer", { collections = { top } })
        outer.delete = function() end
        local _, Handler = setup({ collectionSets = { outer } })

        assert.has_error(function()
            Handler.deleteCollectionSet({ collection_set = "Outer", delete_contents = true })
        end, "Lightroom did not delete collection set 'Outer', but its contents were deleted: "
            .. "1 collections (Outer / Top) and 0 collection sets")
        assert.is_true(top.isDeleted())
    end)

    it("deletes only inside the write gate", function()
        local outer = helper.fakeCollectionSet("Outer")
        assert.has_error(function() outer:delete() end, "LrCollectionSet:delete outside withWriteAccessDo")
        assert.has_error(function() helper.fakeCollection("C", {}).delete() end,
            "LrCollection:delete outside withWriteAccessDo")
    end)

    it("reports a missing set, a collection given as a set, and bad arguments", function()
        local outer = helper.fakeCollectionSet("Outer", { collections = { helper.fakeCollection("Coll", {}) } })
        local _, Handler = setup({ collectionSets = { outer } })

        assert.has_error(function() Handler.deleteCollectionSet({ collection_set = "Nope" }) end,
            "Collection set not found: Nope")
        assert.has_error(function() Handler.deleteCollectionSet({ collection_set = "Outer / Coll" }) end,
            "Collection set not found: Outer / Coll")
        assert.has_error(function() Handler.deleteCollectionSet({}) end, "collection_set is required")
        assert.has_error(function()
            Handler.deleteCollectionSet({ collection_set = "Outer", delete_contents = "yes" })
        end, "delete_contents must be a boolean")
        assert.has_error(function() Handler.deleteCollectionSet({ collection_set = "Outer /" }) end,
            "collection_set has a malformed collection set name 'Outer /'; separate sets with ' / ': Outer /")
    end)
end)
