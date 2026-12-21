local helper = require 'spec_helper'

describe("HandlerSelection.getSelectedPhotos", function()
    local Handler

    local lastCatalog

    local function setup(opts)
        local catalog = helper.fakeCatalog(opts)
        lastCatalog = catalog
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrLogger = helper.defaultLrLogger(),
        })
        package.loaded.HandlerSelection = nil
        Handler = require 'HandlerSelection'
    end

    it("adds revisions only for the selected page without exposing paths", function()
        setup({ targetPhotos = { helper.fakePhoto({ id = 7 }), helper.fakePhoto({
            id = 3, path = "/private/3.jpg", editCount = 2, lastEditTime = 0,
        }) } })
        local plain = Handler.getSelectedPhotos({})
        assert.is_nil(plain.catalog_id)
        assert.is_nil(plain.photos[2].uuid)
        local page = Handler.getSelectedPhotos({ include_revision = true, offset = 1 })
        assert.are.equal(string.rep("a", 64), page.catalog_id)
        assert.are.same({ { id = 3, uuid = "uuid-3", editCount = 2, lastEditTime = 0 } }, page.photos)
        assert.is_false(lastCatalog:getQueriedInsideReadAccess())
    end)

    it("returns selected photos when selection is non-empty", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg", rating = 5 })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", fileName = "b.jpg", rating = 3 })
        local p3 = helper.fakePhoto({ id = "3", path = "/c.jpg", fileName = "c.jpg", rating = 0 })
        setup({ photos = { p1, p2, p3 }, targetPhotos = { p1, p3 }, targetPhoto = p3 })

        local r = Handler.getSelectedPhotos({})
        assert.are.equal("selection", r.scope)
        assert.are.equal("3", r.active_photo_id)
        assert.is_nil(r.active_sources)
        assert.is_nil(r.view_filter)
        assert.are.equal(2, r.count)
        assert.are.equal("1", r.photos[1].id)
        assert.are.equal("3", r.photos[2].id)
        assert.is_false(r.has_more)
    end)

    it("falls back to filmstrip when no selection (targetPhotos defaults to all)", function()
        setup({
            photos = {
                helper.fakePhoto({ id = "1", fileName = "a.jpg" }),
                helper.fakePhoto({ id = "2", fileName = "b.jpg" }),
            },
        })
        local r = Handler.getSelectedPhotos({})
        assert.are.equal("filmstrip", r.scope)
        assert.is_nil(r.active_photo_id)
        assert.are.equal(2, r.count)
        assert.are.equal(2, #r.photos)
    end)

    it("inspects a single selection without fetching a page or changing the view", function()
        local photo = helper.fakePhoto({ id = 42 })
        setup({
            targetPhoto = photo, targetPhotos = { photo },
            activeSources = { {
                type = function() return "LrCollection" end,
                getName = function() return "Trips" end,
                localIdentifier = 18,
            } },
            viewFilter = {
                filtersActive = true, minRating = 0, ratingOp = "==", pick = "flagged",
                label1 = false, edit = "edited", whichCopies = "masterImages",
                searchStringActive = true, searchTarget = "filename", searchOp = "all", searchString = "Paris",
                columnBrowserActive = true, columnBrowserDesc = { { criteria = "camera", extra = {} } },
            },
            viewPreset = "Travel",
        })
        local r = Handler.getSelectedPhotos({ include_view = true, limit = 0 })
        assert.are.equal("selection", r.scope)
        assert.are.equal(42, r.active_photo_id)
        assert.are.equal(1, r.count)
        assert.are.same({}, r.photos)
        assert.are.same({ { type = "LrCollection", name = "Trips", id = 18 } }, r.active_sources)
        assert.are.same({
            available = true, preset = "Travel",
            filtersActive = true, minRating = 0, ratingOp = "==", pick = "flagged",
            label1 = false, edit = "edited", whichCopies = "masterImages",
            searchStringActive = true, searchTarget = "filename", searchOp = "all", searchString = "Paris",
            columnBrowserActive = true, columnBrowserDesc = { { criteria = "camera" } },
        }, r.view_filter)
        assert.is_nil(lastCatalog.getSelectionCall())
        assert.is_false(lastCatalog.getQueriedInsideReadAccess())
    end)

    it("reports the filtered filmstrip and omits unsupported filter values and folder paths", function()
        local function folder(name)
            return {
                type = function() return "LrFolder" end,
                getName = function() return name end,
                getPath = function() return "/private/" .. name end,
            }
        end
        local visible = helper.fakePhoto({ id = 9 })
        setup({
            photos = { visible, helper.fakePhoto({ id = 8 }) }, targetPhotos = { visible },
            activeSources = { folder("A"), folder("B") },
            viewFilter = {
                filtersActive = false, unknown = "private", label2 = {}, searchString = function() end,
                minRating = math.huge, columnBrowserDesc = { 7, { criteria = {} }, { criteria = "date" } },
            },
        })
        local r = Handler.getSelectedPhotos({ include_view = true })
        assert.are.equal("filmstrip", r.scope)
        assert.are.equal(1, r.count)
        assert.are.same({ { type = "LrFolder", name = "A" }, { type = "LrFolder", name = "B" } }, r.active_sources)
        assert.are.same({
            available = true, filtersActive = false, columnBrowserDesc = { { criteria = "date" } },
        }, r.view_filter)
        local paths = Handler.getSelectedPhotos({ include_view = true, include_path = true })
        assert.are.equal("/private/B", paths.active_sources[2].path)
    end)

    it("keeps the catalog source when filter inspection is unavailable", function()
        setup({ activeSources = { "previous_import" } })
        lastCatalog.getCurrentViewFilter = function() error("unsupported") end
        local r = Handler.getSelectedPhotos({ include_view = true })
        assert.are.same({ { type = "catalog", name = "previous_import" } }, r.active_sources)
        assert.are.same({ available = false }, r.view_filter)
    end)

    it("refuses a filmstrip that became a selection during the query", function()
        local photo = helper.fakePhoto({ id = 1 })
        setup({})
        lastCatalog.getTargetPhotos = function()
            lastCatalog.getTargetPhoto = function() return photo end
            return { photo }
        end
        assert.has_error(function() Handler.getSelectedPhotos({}) end,
            "The active photo changed while reading the selection. Retry the request.")
    end)

    it("returns serialized photo fields", function()
        setup({
            photos = { helper.fakePhoto({
                id = "42", path = "/x.jpg", fileName = "x.jpg",
                rating = 4, dateTimeOriginal = "2026-05-06",
            }) },
        })
        local r = Handler.getSelectedPhotos({})
        local p = r.photos[1]
        assert.are.equal("42", p.id)
        assert.is_nil(p.path)
        assert.are.equal("x.jpg", p.filename)
        assert.are.equal(4, p.rating)
        assert.are.equal("2026-05-06", p.dateTimeOriginal)
        assert.are.same(r, Handler.getSelectedPhotos({ include_path = false }))
        local full = Handler.getSelectedPhotos({ include_path = true })
        assert.are.equal("/x.jpg", full.photos[1].path)
        full.photos[1].path = nil
        assert.are.same(r, full)
    end)

    it("paginates via limit and offset", function()
        local photos = {}
        for i = 1, 250 do
            table.insert(photos, helper.fakePhoto({ id = tostring(i), fileName = "p" .. i .. ".jpg" }))
        end
        setup({ photos = photos })

        local r = Handler.getSelectedPhotos({ limit = 50, offset = 100 })
        assert.are.equal(250, r.count)
        assert.are.equal(50, #r.photos)
        assert.are.equal("101", r.photos[1].id)
        assert.is_true(r.has_more)
    end)

    it("caps to 100 by default", function()
        local photos = {}
        for i = 1, 150 do
            table.insert(photos, helper.fakePhoto({ id = tostring(i), fileName = "p.jpg" }))
        end
        setup({ photos = photos })

        local r = Handler.getSelectedPhotos({})
        assert.are.equal(150, r.count)
        assert.are.equal(100, #r.photos)
        assert.is_true(r.has_more)
    end)

    it("returns empty when nothing is targeted", function()
        setup({ photos = {}, targetPhotos = {} })
        local r = Handler.getSelectedPhotos({})
        assert.are.equal(0, r.count)
        assert.are.equal("filmstrip", r.scope)
        assert.is_nil(r.active_photo_id)
        assert.are.same({}, r.photos)
        assert.is_false(r.has_more)
    end)

    it("calls getTargetPhotos OUTSIDE the read-access gate (#134 deadlock guard)", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg", rating = 5 })
        setup({ photos = { p1 }, targetPhotos = { p1 } })
        Handler.getSelectedPhotos({})
        assert.is_false(lastCatalog.getQueriedInsideReadAccess())
    end)

    describe("setSelection", function()
        local function threePhotos()
            return
                helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg" }),
                helper.fakePhoto({ id = "2", path = "/b.jpg", fileName = "b.jpg" }),
                helper.fakePhoto({ id = "3", path = "/c.jpg", fileName = "c.jpg" })
        end

        it("selects the resolved photos and makes the first one active", function()
            local p1, p2, p3 = threePhotos()
            setup({ photos = { p1, p2, p3 }, targetPhotos = { p3, p1 } })

            local r = Handler.setSelection({ photo_ids = { "3", "1" } })

            assert.are.equal(2, r.selected)
            assert.is_nil(r.warning)
            assert.are.equal("3", r.active)
            assert.are.same({}, r.missing)
            local call = lastCatalog.getSelectionCall()
            assert.are.equal(p3, call.active)
            assert.are.same({ p3, p1 }, call.photos)
        end)

        it("resolves by file path as well as local identifier", function()
            local p1, p2 = threePhotos()
            setup({ photos = { p1, p2 }, targetPhotos = { p2 } })

            local r = Handler.setSelection({ photo_ids = { "/b.jpg" } })

            assert.are.equal(1, r.selected)
            assert.are.equal(p2, lastCatalog.getSelectionCall().active)
        end)

        it("warns when Lightroom ignores photos outside the current view source", function()
            local p1, p2, p3 = threePhotos()
            setup({ photos = { p1, p2, p3 }, targetPhotos = { p2 } })

            local r = Handler.setSelection({ photo_ids = { "1", "3" } })

            assert.are.equal(0, r.selected)
            assert.are.equal(2, r.requested)
            assert.is_not_nil(r.warning)
            assert.is_not_nil(r.warning:find("current view source", 1, true))
        end)

        it("reports ids that matched no photo", function()
            local p1 = threePhotos()
            setup({ photos = { p1 } })

            local r = Handler.setSelection({ photo_ids = { "1", "999" } })

            assert.are.equal(1, r.selected)
            assert.are.same({ "999" }, r.missing)
        end)

        it("errors when photo_ids is missing or empty", function()
            setup({ photos = { threePhotos() } })
            assert.has_error(function() Handler.setSelection({}) end, "photo_ids is required")
            assert.has_error(function() Handler.setSelection({ photo_ids = {} }) end,
                "photo_ids is required")
        end)

        it("errors when no id resolves, leaving the selection untouched", function()
            setup({ photos = { threePhotos() } })

            assert.has_error(function() Handler.setSelection({ photo_ids = { "999" } }) end,
                "No photos matched photo_ids")
            assert.is_nil(lastCatalog.getSelectionCall())
        end)

        it("calls setSelectedPhotos OUTSIDE the read-access gate (#134 deadlock guard)", function()
            local p1 = threePhotos()
            setup({ photos = { p1 } })
            Handler.setSelection({ photo_ids = { "1" } })
            assert.is_false(lastCatalog.getQueriedInsideReadAccess())
        end)
    end)
end)
