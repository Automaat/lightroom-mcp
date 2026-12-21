local helper = require 'spec_helper'

-- thumbnail(photo, w, h, callback) stands in for Lightroom's renderer: it may
-- call back at once, keep the callback for later, or never call it.
local function previewPhoto(meta, thumbnail)
    local photo = helper.fakePhoto(meta)
    photo.requestJpegThumbnail = function(self, w, h, callback)
        meta.__requested = { w, h }
        thumbnail(self, w, h, callback)
        return { request = true }
    end
    return photo
end

-- SOI, an APP0 segment to skip, then SOF0 for a width x height image
-- (855x570 by default).
local function fakeJpeg(width, height)
    width, height = width or 855, height or 570
    local app0 = string.char(0xFF, 0xE0, 0x00, 0x10) .. string.rep("\0", 14)
    local sof0 = string.char(0xFF, 0xC0, 0x00, 0x11, 0x08,
        math.floor(height / 256), height % 256, math.floor(width / 256), width % 256) .. string.rep("\0", 10)
    return string.char(0xFF, 0xD8) .. app0 .. sof0
end

local function setup(photos, onSleep)
    local catalog = helper.fakeCatalog({ photos = photos or {} })
    -- now is a fake clock: each sleep advances it, and tests can jump it.
    local sleeps = { count = 0, now = 0 }
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrDate = { currentTime = function() return sleeps.now end },
        LrLogger = helper.defaultLrLogger(),
        LrStringUtils = { encodeBase64 = function(s) return "b64(" .. s .. ")" end },
        LrTasks = {
            pcall = pcall,
            sleep = function(seconds)
                sleeps.count = sleeps.count + 1
                sleeps.now = sleeps.now + seconds
                if onSleep then onSleep(sleeps.count) end
            end,
        },
    })
    package.loaded.HandlerPreview = nil
    return catalog, require 'HandlerPreview', sleeps
end

describe("HandlerPreview.getPhotoPreview", function()
    it("maps the stored crop to the displayed frame once, including rotated and mirrored orientations", function()
        local meta = { id = 42, lastEditTime = 3, croppedDimensions = { width = 3000, height = 2000 }, developSettings = {
            CropLeft = 0.125, CropTop = 0.25, CropRight = 0.75, CropBottom = 0.625,
            PerspectiveScale = 100, LensProfileEnable = 0,
        } }
        local reads = 0
        local photo = previewPhoto(meta, function(_, w, _, cb)
            assert.are.equal(1024, w)
            reads = reads + 1
            cb(fakeJpeg())
        end)
        local catalog, Handler = setup({ photo })
        catalog.withWriteAccessDo = function() error("inspection must not write") end
        local args = { uuid = "uuid-42", catalog_id = string.rep("a", 64) }
        assert.has_error(function() Handler.correctionPreview(args) end)
        args.allow_processing, args.catalog_id = true, string.rep("b", 64)
        assert.has_error(function() Handler.correctionPreview(args) end)
        args.catalog_id = string.rep("a", 64)
        assert.are.equal(0, reads)
        for orientation, bounds in pairs({
            AB = { 0.125, 0.25, 0.75, 0.625 }, BA = { 0.25, 0.25, 0.875, 0.625 },
            DA = { 0.25, 0.25, 0.625, 0.875 }, AD = { 0.375, 0.25, 0.75, 0.875 },
        }) do
            meta.orientation = orientation
            local result = Handler.correctionPreview(args)
            assert.are.same({ args.uuid, args.catalog_id, 3, "cache" },
                { result.uuid, result.catalog_id, result.lastEditTime, result.rendered_by })
            local crop = result.displayed_crop
            assert.are.same({ 3000, 2000 }, { result.cropped_width, result.cropped_height })
            assert.are.same(bounds, { crop.left, crop.top, crop.right, crop.bottom })
        end
        assert.is_false(catalog:getQueriedInsideReadAccess())
    end)

    it("withholds mapping for unknown frames and refuses changes during rendering", function()
        local meta = { id = 42, orientation = "AB", lastEditTime = 2 }
        local change = false
        local photo = previewPhoto(meta, function(_, _, _, cb)
            if change then meta.lastEditTime = 3 end
            cb(fakeJpeg())
        end)
        local _, Handler = setup({ photo })
        local args = { uuid = "uuid-42", catalog_id = string.rep("a", 64), allow_processing = true }
        for _, settings in ipairs({ { CropAngle = 5 }, { PerspectiveVertical = 2 }, { PerspectiveUpright = 5 },
            { LensProfileEnable = 1 }, { LensProfileIsEmbedded = true }, { LensManualDistortionAmount = 3 } }) do
            meta.developSettings = settings
            local result = Handler.correctionPreview(args)
            assert.is_nil(result.displayed_crop)
            assert.is_string(result.mapping_error)
        end
        meta.developSettings, meta.orientation = {}, "??"
        assert.is_nil(Handler.correctionPreview(args).displayed_crop)
        change = true
        assert.has_error(function() Handler.correctionPreview(args) end)
    end)

    it("renders only an approved UUID in the matching catalog for indexing", function()
        local reads = 0
        local photo = previewPhoto({ id = 42 }, function(_, w, _, cb)
            assert.are.equal(256, w)
            reads = reads + 1
            cb(fakeJpeg())
        end)
        local catalog, Handler = setup({ photo })
        local args = { action = "refresh", uuids = { "uuid-42" }, catalog_id = string.rep("a", 64) }
        assert.has_error(function() Handler.indexPreview(args) end)
        args.allow_processing = true
        local result = Handler.indexPreview(args)
        assert.are.same({ args.catalog_id, "uuid-42", 42, "cache" },
            { result.catalog_id, result.uuid, result.photo_id, result.rendered_by })
        args.catalog_id = string.rep("b", 64)
        assert.has_error(function() Handler.indexPreview(args) end)
        assert.are.equal(1, reads)
        assert.is_false(catalog:getQueriedInsideReadAccess())
    end)

    it("requests a focus preview only for the approved catalog", function()
        local reads = 0
        local photo = previewPhoto({ id = 42, dateTimeOriginal = 123 }, function(_, w, _, cb)
            assert.are.equal(1024, w)
            reads = reads + 1
            cb(fakeJpeg(1024, 1536))
        end)
        local catalog, Handler = setup({ photo })
        local focus = { catalog_id = string.rep("a", 64) }
        local args = { photo_ids = { 42 }, local_focus = focus }
        assert.has_error(function() Handler.findDuplicateGroups(args) end)
        focus.allow_processing = true
        local result = Handler.findDuplicateGroups(args)
        assert.are.same({ focus.catalog_id, 42, 123, "cache" },
            { result.catalog_id, result.photo_id, result.capture_time, result.rendered_by })
        focus.catalog_id = string.rep("b", 64)
        assert.has_error(function() Handler.findDuplicateGroups(args) end)
        assert.are.equal(1, reads)
        assert.is_false(catalog:getQueriedInsideReadAccess())
    end)

    it("reads duplicate capture seconds raw and opens no write gate", function()
        local photo = previewPhoto({ id = "1", path = "/a.nef", dateTimeOriginal = 12345 },
            function(_, _, _, cb) cb("JPEGDATA") end)
        photo.getFormattedMetadata = function() error("formatted capture time must not be read") end
        local catalog, Handler = setup({ photo })
        catalog.withWriteAccessDo = function() error("duplicate grouping must not write") end
        local first = Handler.findDuplicateGroups({ photo_ids = { "1" } })
        photo.getRawMetadata = function(_, key)
            if key == "dateTimeOriginal" then return 12346 end
            if key == "uuid" then return "uuid-1" end
        end
        local second = Handler.findDuplicateGroups({ photo_ids = { "1" } })
        assert.are.equal(1, second.capture_time - first.capture_time)
        assert.are.equal(64, first.requested_size)
    end)

    it("supplies a statistics preview without changing the catalog", function()
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb) cb("JPEGDATA") end)
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoStats({ photo_ids = { "1" } })

        assert.are.equal("1", r.photo_id)
        assert.are.equal(512, r.requested_size)
        assert.are.equal("cache", r.rendered_by)
        assert.are.equal("unknown", r.freshness)
        assert.are.same({ mime_type = "image/jpeg", data = "b64(JPEGDATA)" }, r.image)
    end)

    it("returns the rendered JPEG base64-encoded with its mime type", function()
        local meta = { id = "1", path = "/a.nef" }
        local photo = previewPhoto(meta, function(_, _, _, cb) cb("JPEGDATA") end)
        local _, Handler, sleeps = setup({ photo })

        local r = Handler.getPhotoPreview({ photo_id = "1" })

        assert.are.equal("1", r.photo_id)
        assert.are.equal(8, r.bytes)
        assert.are.same({ mime_type = "image/jpeg", data = "b64(JPEGDATA)" }, r.image)
        assert.are.same({ 512, 512 }, meta.__requested)
        assert.are.equal(0, sleeps.count)
    end)

    it("reports the dimensions Lightroom actually returned", function()
        local jpeg = fakeJpeg()
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb) cb(jpeg) end)
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoPreview({ photo_id = "1", size = 512 })

        assert.are.equal(512, r.requested_size)
        assert.are.equal(855, r.width)
        assert.are.equal(570, r.height)
        assert.is_false(r.undersized)
    end)

    it("leaves dimensions out when the data has no readable JPEG header", function()
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb) cb("NOTAJPEG") end)
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoPreview({ photo_id = "1" })

        assert.is_nil(r.width)
        assert.is_nil(r.height)
        assert.is_nil(r.undersized)
        assert.are.equal(8, r.bytes)
    end)

    it("waits for a callback that arrives after the request returns", function()
        local pending
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb) pending = cb end)
        local _, Handler, sleeps = setup({ photo }, function(n)
            if n == 3 then pending("LATE") end
        end)

        local r = Handler.getPhotoPreview({ photo_id = "1" })

        assert.are.equal("b64(LATE)", r.image.data)
        assert.are.equal(3, sleeps.count)
    end)

    it("keeps the first image when Lightroom calls back twice", function()
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb)
            cb("FIRST")
            cb("SECOND")
        end)
        local _, Handler = setup({ photo })

        assert.are.equal("b64(FIRST)", Handler.getPhotoPreview({ photo_id = "1" }).image.data)
    end)

    it("passes the requested size, rounded down, to Lightroom", function()
        local meta = { id = "1", path = "/a.nef" }
        local photo = previewPhoto(meta, function(_, _, _, cb) cb("J") end)
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoPreview({ photo_id = "1", size = 700.7 })

        assert.are.equal(700, r.requested_size)
        assert.are.same({ 700, 700 }, meta.__requested)
    end)

    it("asks for smaller previews until the image fits the size limit", function()
        local big = string.rep("x", 3.5 * 1024 * 1024 + 1)
        local edges = {}
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, w, _, cb)
            edges[#edges + 1] = w
            cb(w > 500 and big or "SMALL")
        end)
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoPreview({ photo_id = "1", size = 2048 })

        assert.are.same({ 2048, 1024, 512, 256 }, edges)
        assert.are.equal("b64(SMALL)", r.image.data)
        assert.are.equal(2048, r.requested_size)
    end)

    it("asks for smaller previews while the longest edge is over 2000px", function()
        local edges = {}
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, w, _, cb)
            edges[#edges + 1] = w
            cb(w > 1500 and fakeJpeg(3420, 2280) or fakeJpeg(1710, 1140))
        end)
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoPreview({ photo_id = "1", size = 2048 })

        assert.are.same({ 2048, 1024 }, edges)
        assert.are.equal(1710, r.width)
        assert.are.equal(1140, r.height)
    end)

    it("returns an image over 2000px when even the smallest preview is that big", function()
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb)
            cb(fakeJpeg(6000, 4000))
        end)
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoPreview({ photo_id = "1", size = 64 })

        assert.are.equal(6000, r.width)
    end)

    it("refuses an image over the 8000px Claude accepts when even the smallest preview is that big", function()
        local edges = {}
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, w, _, cb)
            edges[#edges + 1] = w
            cb(fakeJpeg(9504, 6336))
        end)
        local _, Handler = setup({ photo })

        assert.has_error(function() Handler.getPhotoPreview({ photo_id = "1", size = 2048 }) end,
            "Lightroom has only a 9504x6336 preview of this photo right now, over 8000 px even at size 64; call again"
                .. ' with render "export" for a fresh render through an export (about 2 s; Lightroom lists it in the'
                .. " photo's History)")
        assert.are.same({ 2048, 1024, 512, 256, 128, 64 }, edges)
    end)

    it("does not point a photo with AI masks to the export render it would refuse", function()
        local photo = previewPhoto({ id = "1", developSettings = { MaskGroupBasedCorrections = {
            { CorrectionID = "m1", CorrectionMasks = { { What = "Mask/Image", MaskSubType = 2, MaskDigest = "d" } } },
        } } }, function(_, _, _, cb) cb(fakeJpeg(9504, 6336)) end)
        local _, Handler = setup({ photo })

        assert.has_error(function() Handler.getPhotoPreview({ photo_id = "1", size = 2048 }) end,
            "Lightroom has only a 9504x6336 preview of this photo right now, over 8000 px even at size 64;"
                .. ' render "export" is refused for photos with AI masks, so call again once Lightroom has rebuilt'
                .. " its standard preview")
    end)

    it("gives up when even the smallest preview is over the size limit", function()
        local big = string.rep("x", 3.5 * 1024 * 1024 + 1)
        local edges = {}
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, w, _, cb)
            edges[#edges + 1] = w
            cb(big)
        end)
        local _, Handler = setup({ photo })

        assert.has_error(function() Handler.getPhotoPreview({ photo_id = "1", size = 300 }) end,
            "Preview is 3670017 bytes, over the 3670016 byte limit even at size 64; call again with render"
                .. ' "export" for a fresh render through an export (about 2 s; Lightroom lists it in the photo\'s History)')
        assert.are.same({ 300, 150, 75, 64 }, edges)
    end)

    it("reports the renderer's error instead of an empty image", function()
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb)
            cb(nil, "file is offline")
        end)
        local _, Handler = setup({ photo })

        assert.has_error(function() Handler.getPhotoPreview({ photo_id = "1" }) end,
            "Preview failed: file is offline")
    end)

    it("gives up when Lightroom never calls back", function()
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function() end)
        local _, Handler, sleeps = setup({ photo })

        assert.has_error(function() Handler.getPhotoPreview({ photo_id = "1" }) end,
            "Preview not ready after 20s")
        assert.is_true(sleeps.count >= 400)
    end)

    it("counts time outside the sleeps against the deadline", function()
        local sleeps
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function()
            sleeps.now = sleeps.now + 19.99
        end)
        local _, Handler
        _, Handler, sleeps = setup({ photo })

        assert.has_error(function() Handler.getPhotoPreview({ photo_id = "1" }) end,
            "Preview not ready after 20s")
        assert.is_true(sleeps.count <= 1)
    end)

    it("reports an unknown photo", function()
        local _, Handler = setup({})

        assert.has_error(function() Handler.getPhotoPreview({ photo_id = "missing" }) end,
            "Photo not found: missing")
    end)

    it("rejects a missing id or an out-of-range size before scanning", function()
        local meta = { id = "1", path = "/a.nef" }
        local photo = previewPhoto(meta, function(_, _, _, cb) cb("J") end)
        local catalog, Handler = setup({ photo })

        assert.has_error(function() Handler.getPhotoPreview({}) end, "photo_id is required")
        for _, size in ipairs({ 63, 2049, "big" }) do
            assert.has_error(function() Handler.getPhotoPreview({ photo_id = "1", size = size }) end,
                "size must be a number between 64 and 2048")
        end

        assert.are.equal(0, catalog.getQueryCount())
        assert.is_nil(meta.__requested)
    end)
end)


describe("HandlerPreview export render", function()
    local renders

    before_each(function()
        renders = {}
        package.loaded.HandlerExport = {
            renderJpeg = function(photo, edge)
                renders[#renders + 1] = { id = photo.localIdentifier, edge = edge }
                return fakeJpeg(edge, math.floor(edge * 2 / 3))
            end,
        }
    end)

    after_each(function() package.loaded.HandlerExport = nil end)

    it("never exports on its own: a failed cached preview names the opt-in instead", function()
        local photo = previewPhoto({ id = "1" }, function(_, _, _, cb) cb(nil, "error loading thumb") end)
        local _, Handler = setup({ photo })
        local ok, err = pcall(Handler.getPhotoPreview, { photo_id = "1", size = 1024 })
        assert.is_false(ok)
        assert.truthy(tostring(err):find("error loading thumb", 1, true))
        assert.truthy(tostring(err):find('render "export"', 1, true))
        assert.are.equal(0, #renders)
    end)

    it("never certifies the same stale JPEG after a long wait or a settings read-back", function()
        local meta = { id = "1", developSettings = { Exposure2012 = 0 } }
        local photo = previewPhoto(meta, function(_, _, _, cb) cb(fakeJpeg()) end)
        local _, Handler, clock = setup({ photo })
        local before = Handler.getPhotoPreview({ photo_id = "1" })
        meta.developSettings.Exposure2012 = 2
        assert.are.equal(2, photo:getDevelopSettings().Exposure2012)
        clock.now = clock.now + 900
        local after = Handler.getPhotoPreview({ photo_id = "1" })
        assert.are.same(before.image, after.image)
        assert.are.equal("cache", after.rendered_by)
        assert.are.equal("unknown", after.freshness)
        assert.is_false(after.undersized)
        assert.are.equal(0, #renders)
    end)

    it("keeps a cached preview smaller than asked", function()
        local photo = previewPhoto({ id = "1", croppedDimensions = { width = 9504, height = 6336 } },
            function(_, _, _, cb) cb(fakeJpeg(1728, 1152)) end)
        local _, Handler = setup({ photo })
        local result = Handler.getPhotoPreview({ photo_id = "1", size = 2048 })
        assert.are.equal("cache", result.rendered_by)
        assert.are.equal("unknown", result.freshness)
        assert.are.equal(2048, result.requested_size)
        assert.is_true(result.undersized)
        assert.are.same({ 1728, 1152 }, { result.width, result.height })
        assert.are.equal(0, #renders)
    end)

    it("renders through export when asked, capped at the 2000px edge", function()
        local photo = previewPhoto({ id = "1" }, function() error("the cache must not be asked") end)
        local _, Handler = setup({ photo })
        local result = Handler.getPhotoPreview({ photo_id = "1", size = 2048, render = "export" })
        assert.are.equal("export", result.rendered_by)
        assert.are.equal("at_render", result.freshness)
        assert.are.equal(2048, result.requested_size)
        assert.are.equal(2000, result.width)
        assert.is_true(result.undersized)
        assert.are.same({ { id = "1", edge = 2000 } }, renders)
    end)

    it("refuses an export render for a video", function()
        local photo = previewPhoto({ id = "1", fileFormat = "VIDEO" }, function(_, _, _, cb) cb(fakeJpeg()) end)
        local _, Handler = setup({ photo })
        assert.has_error(function() Handler.getPhotoPreview({ photo_id = "1", render = "export" }) end,
            'render "export" is refused for videos')
        assert.are.equal(0, #renders)
    end)

    it("names the export render only on get_photo_preview, which takes it", function()
        local photo = previewPhoto({ id = "1" }, function(_, _, _, cb) cb(nil, "error loading thumb") end)
        local _, Handler = setup({ photo })
        local batch = Handler.getPhotoPreviews({ photo_ids = { "1" } })
        assert.truthy(batch.previews[1].error:find("error loading thumb", 1, true))
        assert.is_nil(batch.previews[1].error:find('render "export"', 1, true))
        local ok, err = pcall(Handler.getPhotoStats, { photo_ids = { "1" } })
        assert.is_false(ok)
        assert.is_nil(tostring(err):find('render "export"', 1, true))
    end)

    it("refuses an export render for a photo with AI masks, whose export can open a blocking dialog", function()
        local photo = previewPhoto({ id = "1", developSettings = { MaskGroupBasedCorrections = {
            { CorrectionID = "m1", CorrectionMasks = { { What = "Mask/Image", MaskSubType = 1, MaskDigest = "d" } } },
        } } }, function(_, _, _, cb) cb(fakeJpeg()) end)
        local _, Handler = setup({ photo })
        assert.has_error(function() Handler.getPhotoPreview({ photo_id = "1", render = "export" }) end,
            'render "export" is refused for photos with AI masks: exporting one with outdated AI settings opens'
                .. " Lightroom's AI Updates dialog, which blocks until dismissed")
        assert.are.equal(0, #renders)
    end)
end)

describe("HandlerPreview batch preview", function()
    it("binds suggestions and flag revisions to resolved photos on the board only", function()
        local photo = previewPhoto({ id = "17", localIdentifier = 17, path = "/bird.nef", pickStatus = -1 },
            function(_, _, _, cb) cb(fakeJpeg()) end)
        local catalog, Handler = setup({ photo })
        local args = { photo_ids = { "/bird.nef", 21 }, suggested_keeper_ids = { 17, 21 } }
        local result = Handler.getCullingBoard(args)
        local first = result.previews[1]
        assert.are.equal(17, first.photo_id)
        assert.is_true(first.suggested_keeper)
        assert.are.equal(-1, first.pickStatus)
        assert.are.equal(string.rep("a", 64) .. ":17:uuid-17:-1", first.flag_revision)
        assert.is_nil(result.previews[2].flag_revision)
        assert.is_nil(Handler.getPhotoPreviews(args).previews[1].flag_revision)
        assert.are.equal(0, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("renders in order and isolates missing photos", function()
        local one = previewPhoto({ id = "1" }, function(_, _, _, cb) cb(fakeJpeg()) end)
        local three = previewPhoto({ id = "3" }, function(_, _, _, cb) cb(fakeJpeg(400, 300)) end)
        local _, Handler = setup({ one, three })
        local result = Handler.getPhotoPreviews({ photo_ids = { "1", "2", "3" } })
        assert.is_true(result.complete)
        assert.are.equal(3, #result.previews)
        assert.are.equal("1", result.previews[1].requested_id)
        assert.matches("Photo not found", result.previews[2].error)
        assert.are.equal("3", result.previews[3].requested_id)
        assert.are.equal(256, result.previews[1].requested_size)
        assert.are.equal("cache", result.previews[1].rendered_by)
        assert.are.equal("unknown", result.previews[3].freshness)
        assert.is_nil(result.previews[2].freshness)
    end)

    it("batch preview timeout returns rendered photos and the in-flight tail", function()
        local one = previewPhoto({ id = "1" }, function(_, _, _, cb) cb(fakeJpeg()) end)
        local two = previewPhoto({ id = "2" }, function() end)
        local _, Handler = setup({ one, two })
        local result = Handler.getPhotoPreviews({ photo_ids = { "1", "2", "3" } })
        assert.is_false(result.complete)
        assert.are.equal(1, #result.previews)
        assert.are.equal("unknown", result.previews[1].freshness)
        assert.are.same({ "2", "3" }, result.remaining_ids)
    end)

    it("batch preview limit refuses oversized images even at minimum size", function()
        local photo = previewPhoto({ id = "1" }, function(_, _, _, cb) cb(fakeJpeg(2001, 100)) end)
        local _, Handler = setup({ photo })
        local result = Handler.getPhotoPreviews({ photo_ids = { "1" } })
        assert.is_true(result.complete)
        assert.is_nil(result.previews[1].image)
        assert.matches("2000", result.previews[1].error)
    end)

    it("batch preview limit rejects 21 ids", function()
        local _, Handler = setup()
        local ids = {}
        for i = 1, 21 do ids[i] = tostring(i) end
        assert.has_error(function() Handler.getPhotoPreviews({ photo_ids = ids }) end,
            "photo_ids must contain between 1 and 20 photo IDs")
    end)

    it("batch preview limit preserves the 3.5 MiB per-image cap", function()
        local photo = previewPhoto({ id = "1" }, function(_, edge, _, cb)
            cb(fakeJpeg() .. string.rep("x", edge > 64 and 4 * 1024 * 1024 or 100))
        end)
        local _, Handler = setup({ photo })
        local result = Handler.getPhotoPreviews({ photo_ids = { "1" } })
        assert.is_true(result.complete)
        assert.is_nil(result.previews[1].error)
        assert.is_true(result.previews[1].bytes <= 3.5 * 1024 * 1024)
        assert.are.equal(#fakeJpeg() + 100, result.previews[1].bytes)
    end)

    it("keeps the combined JPEG bytes within 8 MiB", function()
        local photos = {}
        for i = 1, 4 do
            photos[i] = previewPhoto({ id = tostring(i) }, function(_, edge, _, cb)
                cb(fakeJpeg() .. string.rep("x", edge > 64 and 3 * 1024 * 1024 or 100))
            end)
        end
        local _, Handler = setup(photos)
        local result = Handler.getPhotoPreviews({ photo_ids = { "1", "2", "3", "4" } })
        assert.is_true(result.complete)
        assert.are.equal(4, #result.previews)
        assert.is_true(result.bytes <= 8 * 1024 * 1024)
    end)
end)
