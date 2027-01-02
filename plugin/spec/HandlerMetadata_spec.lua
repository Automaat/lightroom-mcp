local helper = require 'spec_helper'

local function setup(photos)
    local catalog = helper.fakeCatalog({ photos = photos or {} })
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrTasks = { pcall = pcall },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.HandlerMetadata = nil
    return catalog, require 'HandlerMetadata'
end

describe("HandlerMetadata.syncXmpMetadata", function()
    local function fixture(opts)
        opts = opts or {}
        local photo = helper.fakePhoto({ id = 1, path = "/sample.nef", fileFormat = "RAW",
            isVirtualCopy = opts.copy == true, rating = 1 })
        local catalog = helper.fakeCatalog({ photos = { photo } })
        local selected = { photo }
        local calls = { save = 0, read = 0, restored = false, polls = 0 }
        local sidecar = opts.sidecar
        local status = opts.status
        catalog.getTargetPhoto = function() return selected[1] end
        catalog.getTargetPhotos = function() return selected end
        catalog.setSelectedPhotos = function(_, _, values)
            if not opts.changedSelection then selected = values end
        end
        if opts.changedSelection then selected = {} end
        local getRawMetadata = photo.getRawMetadata
        function photo:getRawMetadata(key)
            if key == "metadataStatus" then
                if status == nil then error("Unknown key") end
                return status
            end
            if key == "caption" or key == "title" then
                error('Unknown key: "' .. key .. '"')
            end
            return getRawMetadata(self, key)
        end
        function photo:saveMetadata()
            assert.is_false(helper.insideWriteGate == true)
            assert.is_false(catalog.isInsideReadAccess())
            calls.save = calls.save + 1
        end
        function photo:readMetadata()
            assert.is_false(helper.insideWriteGate == true)
            assert.is_false(catalog.isInsideReadAccess())
            calls.read = calls.read + 1
        end
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrApplicationView = { switchToModule = function() end, gridView = function() end,
                getCurrentModuleName = function() return "library" end },
            LrTasks = { pcall = pcall },
            LrLogger = helper.defaultLrLogger(),
            LrPathUtils = {
                extension = function() return "nef" end,
                replaceExtension = function(_, ext) return "/sample." .. ext end,
            },
            LrFileUtils = {
                exists = function(path)
                    return (path == "/sample.nef" and not opts.missingPhoto or path == "/sample.xmp" and sidecar)
                        and "file" or false
                end,
                fileAttributes = function()
                    return sidecar and { fileSize = 70, fileModificationDate = sidecar } or nil
                end,
            },
        })
        local previous = package.loaded.DevelopSession
        package.loaded.DevelopSession = {
            activate = function() return true end,
            waitFor = function(predicate)
                if predicate() then return true end
                calls.polls = calls.polls + 1
                if opts.delayedSave and calls.save > 0 then sidecar = 2 end
                if opts.delayedRead and calls.read > 0 then
                    photo:setRawMetadata("rating", 3)
                    status = "upToDate"
                end
                return predicate()
            end,
            run = function(_, actual, restore, fn)
                assert.equals(catalog, actual)
                assert.is_true(restore)
                local ok, result = pcall(fn, {})
                calls.restored = true
                if not ok then error(result, 0) end
                return result
            end,
        }
        package.loaded.HandlerMetadata = nil
        local handler = require 'HandlerMetadata'
        local function run(args)
            local ok, result = pcall(handler.syncXmpMetadata, args)
            package.loaded.DevelopSession = previous
            if not ok then error(result, 0) end
            return result
        end
        return run, calls
    end

    it("waits for asynchronous save and reports unknown status honestly", function()
        local run, calls = fixture({ delayedSave = true })
        local result = run({ photo_id = 1, mode = "save" })
        assert.equals("verified", result.state)
        assert.equals("sidecar_changed", result.evidence)
        assert.equals("unknown", result.metadata_status_before)
        assert.equals("unknown", result.metadata_status_after)
        assert.equals(1, calls.save)
        assert.equals(1, calls.polls)
        assert.is_true(calls.restored)
    end)

    it("requires confirmation for reads and verifies the catalog transition", function()
        local run, calls = fixture({ sidecar = 1, delayedRead = true, status = "changedOnDisk" })
        local result = run({ photo_id = 1, mode = "read", confirm = true })
        assert.equals("verified", result.state)
        assert.equals("disk_changed", result.metadata_status_before)
        assert.equals("up_to_date", result.metadata_status_after)
        assert.equals(1, calls.read)
        assert.is_true(calls.restored)
    end)

    it("does not claim success on an unchanged file even after SDK return", function()
        local run, calls = fixture({ sidecar = 1 })
        local result = run({ photo_id = 1, mode = "save", confirm = true })
        assert.equals("unverified", result.state)
        assert.is_nil(result.evidence)
        assert.equals(1, calls.save)
        assert.is_true(calls.restored)
    end)

    it("rejects unsafe targets and conflicts before either SDK action", function()
        local cases = {
            { { copy = true }, "save", nil, "XMP sync requires an original" },
            { { missingPhoto = true }, "save", nil, "Raw original is missing" },
            { {}, "read", true, "XMP sidecar is missing" },
            { {}, "read", nil, "confirm:true is required to read XMP" },
            { { sidecar = 1 }, "save", nil, "Metadata status unavailable. Inspect XMP before confirming overwrite" },
            { { sidecar = 1, status = "conflict" }, "save", true,
                "Resolve Lightroom's metadata conflict before saving" },
            { { changedSelection = true }, "save", nil, "XMP target selection changed" },
        }
        for _, case in ipairs(cases) do
            local run, calls = fixture(case[1])
            assert.has_error(function() run({ photo_id = 1, mode = case[2], confirm = case[3] }) end, case[4])
            assert.equals(0, calls.save + calls.read)
        end
    end)
end)

describe("HandlerMetadata.getPhotoMetadata", function()
    it("binds single and batch revisions to the catalog and keeps paths opt-in", function()
        local catalog, Handler = setup({
            helper.fakePhoto({ id = 1, path = "/one.jpg", editCount = 0, lastEditTime = 42.5,
                smartPreviewInfo = { smartPreviewPath = "/private/preview.dng" } }),
            helper.fakePhoto({ id = 2, path = "/two.jpg" }),
        })
        local plain = Handler.getPhotoMetadata({ photo_id = 1 })
        assert.is_nil(plain.uuid)
        assert.is_nil(plain.catalog_id)
        assert.are.equal("/one.jpg", plain.path)
        local one = Handler.getPhotoMetadata({ photo_id = 1, include_revision = true, sections = { "availability" } })
        assert.are.equal(string.rep("a", 64), one.catalog_id)
        assert.are.equal("uuid-1", one.uuid)
        assert.are.equal(0, one.editCount)
        assert.are.equal(42.5, one.lastEditTime)
        assert.is_nil(one.path)
        assert.is_nil(one.availability.smartPreviewInfo)
        local batch = Handler.getPhotoMetadata({ photo_ids = { 2, 1, 999, 2 }, include_revision = true, include_path = true })
        assert.are.equal(one.catalog_id, batch.catalog_id)
        assert.are.same({ "999" }, batch.missing)
        assert.are.equal("uuid-2", batch.photos[1].uuid)
        assert.is_nil(batch.photos[1].editCount)
        assert.are.equal(one.uuid, batch.photos[2].uuid)
        assert.are.equal("/one.jpg", batch.photos[2].path)
        assert.are.same(batch.photos[1], batch.photos[3])
        assert.is_false(catalog:getQueriedInsideReadAccess())
    end)

    it("returns ordered single-photo metadata for mixed ids and paths, including repeats", function()
        local first = helper.fakePhoto({ id = 1, path = "/first.jpg", title = "First",
            developSettings = { Exposure2012 = 0.5 } })
        local second = helper.fakePhoto({ id = 2, path = "/second.jpg", rating = 4,
            developSettings = { Contrast2012 = 25 } })
        local catalog, Handler = setup({ first, second })
        for _, sections in ipairs({ {}, { "developSettings" } }) do
            local a = Handler.getPhotoMetadata({ photo_id = 1, sections = sections })
            local b = Handler.getPhotoMetadata({ photo_id = 2, sections = sections })
            local result = Handler.getPhotoMetadata({ photo_ids = { 2, "missing", "/first.jpg", 2, "999999999" },
                sections = sections })
            assert.are.same({ b, a, b }, result.photos)
            assert.are.same({ "missing", "999999999" }, result.missing)
        end
        assert.is_false(catalog:getQueriedInsideReadAccess())
    end)

    it("reads photo fields through batched calls, not one getter per field", function()
        local photos = {}
        for i = 1, 3 do
            photos[i] = helper.fakePhoto({ id = i, title = "T" .. i, rating = i, cameraModel = "ILCE-7RM5",
                aperture = 2.8, altTextAccessibility = "Alt " .. i })
        end
        local catalog, Handler = setup(photos)
        local inBatch, formattedBatches = false, 0
        for _, name in ipairs({ "batchGetRawMetadata", "batchGetFormattedMetadata" }) do
            local batch = catalog[name]
            catalog[name] = function(...)
                if name == "batchGetFormattedMetadata" then formattedBatches = formattedBatches + 1 end
                inBatch = true
                local out = batch(...)
                inBatch = false
                return out
            end
        end
        for _, photo in ipairs(photos) do
            local raw, formatted = photo.getRawMetadata, photo.getFormattedMetadata
            -- Only the per-photo virtual copy read may happen outside a batch.
            photo.getRawMetadata = function(self, key)
                assert(inBatch or key == "virtualCopies", "per-photo read of " .. key)
                return raw(self, key)
            end
            -- Formatted values differ from raw ones, as in Lightroom, so a key
            -- read through the wrong batch shows in the result.
            photo.getFormattedMetadata = function(self, key)
                assert(inBatch, "per-photo read of " .. key)
                local value = formatted(self, key)
                if type(value) == "number" then return "formatted " .. value end
                return value
            end
        end

        local result = Handler.getPhotoMetadata({ photo_ids = { 1, 2, 3 } })

        assert.are.equal(1, formattedBatches)
        assert.are.equal("T2", result.photos[2].title)
        assert.are.equal(3, result.photos[3].rating)
        assert.are.equal("formatted 2.8", result.photos[1].aperture)
        assert.are.equal("ILCE-7RM5", result.photos[1].cameraModel)
        assert.are.same({ alt_text = "Alt 2" }, result.photos[2].accessibility)
    end)

    it("returns only the named develop groups and implies the developSettings section", function()
        local photo = helper.fakePhoto({ id = "1", developSettings = {
            Exposure2012 = 0.5, WhiteBalance = "As Shot", ToneCurvePV2012 = { 0, 0, 255, 255 },
            PerspectiveUpright = 5, CropLeft = 0.1, CropRight = 0.9, CropTop = 0, CropBottom = 1, CropAngle = 0,
            UprightFourSegmentsCount = 2, UprightFourSegments_0 = "0.1,0.1,0.1,0.9", UprightFourSegments_1 = "0.9,0.1,0.9,0.9",
        } })
        local _, Handler = setup({ photo })
        local full = Handler.getPhotoMetadata({ photo_id = "1", sections = { "developSettings" } }).developSettings
        local some = Handler.getPhotoMetadata({ photo_id = "1", develop_groups = { "crop", "upright", "basic" } })
            .developSettings
        assert.are.same({ crop = full.crop, upright = full.upright, exposure = 0.5, whiteBalance = "As Shot" }, some)
        assert.are.same({ toneCurve = { 0, 0, 255, 255 } },
            Handler.getPhotoMetadata({ photo_id = "1", develop_groups = { "toneCurve" } }).developSettings)
        assert.has_error(function() Handler.getPhotoMetadata({ photo_id = "1", develop_groups = { "nope" } }) end,
            "Unknown develop_groups entry: nope")
    end)

    it("returns empty photos for an all-missing batch and empty missing for found photos", function()
        local _, Handler = setup({ helper.fakePhoto({ id = 1 }) })
        assert.are.same({ photos = {}, missing = { "missing" } },
            Handler.getPhotoMetadata({ photo_ids = { "missing" } }))
        assert.are.same({}, Handler.getPhotoMetadata({ photo_ids = { 1 } }).missing)
    end)

    it("accepts the batch cap and never reads unrequested develop settings", function()
        local photos, ids = {}, {}
        for i = 1, 100 do
            photos[i] = helper.fakePhoto({ id = i })
            photos[i].getDevelopSettings = function() error("unrequested develop read") end
            ids[i] = i
        end
        local _, Handler = setup(photos)
        assert.are.equal(100, #Handler.getPhotoMetadata({ photo_ids = ids }).photos)
    end)

    it("rejects missing, conflicting and out-of-bounds batch selectors before catalog queries", function()
        local catalog, Handler = setup({})
        local tooMany = {}
        for i = 1, 101 do tooMany[i] = i end
        for _, args in ipairs({ {}, { photo_id = 1, photo_ids = { 1 } },
            { photo_ids = {} }, { photo_ids = tooMany }, { photo_ids = "1" } }) do
            assert.has_error(function() Handler.getPhotoMetadata(args) end)
        end
        assert.is_false(catalog:getQueriedInsideReadAccess())
    end)

    it("omits develop settings by default and with empty sections without calling the getter", function()
        local photo = helper.fakePhoto({ id = "1", rating = 5, title = "Keep" })
        photo.getDevelopSettings = function() error("unrequested develop read") end
        local _, Handler = setup({ photo })
        local default = Handler.getPhotoMetadata({ photo_id = "1" })
        assert.is_nil(default.developSettings)
        assert.are.equal(5, default.rating)
        assert.are.equal("Keep", default.title)
        assert.are.same(default, Handler.getPhotoMetadata({ photo_id = "1", sections = {} }))
    end)

    it("preserves all other fields and reads duplicate sections only once", function()
        local photo = helper.fakePhoto({ id = "1", rating = 3,
            developSettings = { Exposure2012 = 0.5, Contrast2012 = 42,
                IncrementalTemperature = 12, IncrementalTint = -3 } })
        local reads = 0
        local getDevelopSettings = photo.getDevelopSettings
        photo.getDevelopSettings = function(self)
            reads = reads + 1
            return getDevelopSettings(self)
        end
        local _, Handler = setup({ photo })
        local default = Handler.getPhotoMetadata({ photo_id = "1" })
        local full = Handler.getPhotoMetadata({ photo_id = "1", sections = { "developSettings" } })
        local duplicate = Handler.getPhotoMetadata({ photo_id = "1",
            sections = { "developSettings", "developSettings" } })
        assert.are.same(full, duplicate)
        assert.are.same({ exposure = 0.5, contrast = 42, incrementalTemperature = 12, incrementalTint = -3 },
            full.developSettings)
        full.developSettings = nil
        assert.are.same(default, full)
        assert.are.equal(2, reads)
    end)

    it("adds saved mask state from the same single develop read when masks are requested", function()
        local photo = helper.fakePhoto({ id = "1", developSettings = { Exposure2012 = 0.5,
            MaskGroupBasedCorrections = { { CorrectionID = "g1", CorrectionMasks = {
                { What = "Mask/Image", MaskSubType = 1, MaskDigest = "d" } } } } } })
        local reads = 0
        local getDevelopSettings = photo.getDevelopSettings
        photo.getDevelopSettings = function(self)
            reads = reads + 1
            return getDevelopSettings(self)
        end
        local catalog, Handler = setup({ photo })
        local default = Handler.getPhotoMetadata({ photo_id = "1" })
        assert.is_nil(default.masks)
        assert.are.equal(0, reads)

        local masksOnly = Handler.getPhotoMetadata({ photo_id = "1", sections = { "masks", "masks" } })
        assert.are.equal(1, reads)
        assert.is_nil(masksOnly.developSettings)
        assert.are.equal("computed", masksOnly.masks.state)
        assert.are.equal(1, masksOnly.masks.count)
        assert.are.equal("g1", masksOnly.masks.masks[1].id)

        local both = Handler.getPhotoMetadata({ photo_id = "1", sections = { "developSettings", "masks" } })
        assert.are.equal(2, reads)
        assert.are.equal(0.5, both.developSettings.exposure)
        assert.are.same(masksOnly.masks, both.masks)
        both.developSettings, both.masks = nil, nil
        assert.are.same(default, both)
        assert.is_false(catalog:getQueriedInsideReadAccess())
    end)

    it("reports mask state per photo in a batch and says none for photos without masks", function()
        local masked = helper.fakePhoto({ id = 1, developSettings = { MaskGroupBasedCorrections = {
            { CorrectionID = "g1", CorrectionMasks = { { What = "Mask/Image", MaskSubType = 2 } } } } } })
        local plain = helper.fakePhoto({ id = 2, developSettings = { Exposure2012 = 1 } })
        local _, Handler = setup({ masked, plain })
        local result = Handler.getPhotoMetadata({ photo_ids = { 1, 2, 3 }, sections = { "masks" } })
        assert.are.equal("pending", result.photos[1].masks.state)
        assert.are.same({ count = 0, state = "none" }, result.photos[2].masks)
        assert.are.same({ "3" }, result.missing)
    end)

    it("rejects unknown sections even beside masks", function()
        local _, Handler = setup({ helper.fakePhoto({ id = "1" }) })
        assert.has_error(function()
            Handler.getPhotoMetadata({ photo_id = "1", sections = { "masks", "unknown" } })
        end)
    end)

    it("returns nonempty accessibility text and omits empty fields", function()
        local photo = helper.fakePhoto({ id = "1", altTextAccessibility = "A red barn", extDescrAccessibility = "" })
        local _, Handler = setup({ photo })
        assert.are.same({ alt_text = "A red barn" }, Handler.getPhotoMetadata({ photo_id = "1" }).accessibility)
        photo:setRawMetadata("extDescrAccessibility", "A barn beside a field")
        assert.are.equal("A barn beside a field",
            Handler.getPhotoMetadata({ photo_id = "1" }).accessibility.extended_description)
        photo:setRawMetadata("altTextAccessibility", "")
        photo:setRawMetadata("extDescrAccessibility", "")
        assert.is_nil(Handler.getPhotoMetadata({ photo_id = "1" }).accessibility)
    end)

    it("preserves metadata when older Lightroom rejects accessibility reads", function()
        local photo = helper.fakePhoto({ id = "1", title = "Keep", rating = 5 })
        local getRawMetadata = photo.getRawMetadata
        photo.getRawMetadata = function(self, key)
            if key == "altTextAccessibility" or key == "extDescrAccessibility" then error("unknown key") end
            return getRawMetadata(self, key)
        end
        local _, Handler = setup({ photo })
        local r = Handler.getPhotoMetadata({ photo_id = "1" })
        assert.are.equal("Keep", r.title)
        assert.are.equal(5, r.rating)
        assert.is_nil(r.accessibility)
    end)

    it("keeps the readable accessibility fields when one photo's read throws", function()
        local a = helper.fakePhoto({ id = "1", altTextAccessibility = "Alt A", extDescrAccessibility = "Ext A" })
        local b = helper.fakePhoto({ id = "2", altTextAccessibility = "Alt B", extDescrAccessibility = "Ext B" })
        local getRawMetadata = a.getRawMetadata
        a.getRawMetadata = function(self, key)
            if key == "extDescrAccessibility" then error("unreadable") end
            return getRawMetadata(self, key)
        end
        local _, Handler = setup({ a, b })
        local r = Handler.getPhotoMetadata({ photo_ids = { "1", "2" } })
        assert.are.same({ alt_text = "Alt A" }, r.photos[1].accessibility)
        assert.are.same({ alt_text = "Alt B", extended_description = "Ext B" }, r.photos[2].accessibility)
    end)

    it("identifies a virtual copy and its master's catalog id", function()
        local master = helper.fakePhoto({ id = 7 })
        local copy = helper.fakePhoto({ id = 8, isVirtualCopy = true, masterPhoto = master })
        local _, Handler = setup({ master, copy })

        local r = Handler.getPhotoMetadata({ photo_id = "8" })

        assert.is_true(r.isVirtualCopy)
        assert.are.same({ masterPhotoId = 7 }, r.virtualCopy)
    end)

    it("lists a master's virtual copies by catalog id", function()
        local copies = { helper.fakePhoto({ id = 8 }), helper.fakePhoto({ id = 9 }) }
        local master = helper.fakePhoto({ id = 7, isVirtualCopy = false, virtualCopies = copies })
        local _, Handler = setup({ master })

        local r = Handler.getPhotoMetadata({ photo_id = "7" })

        assert.is_false(r.isVirtualCopy)
        assert.are.same({ copyIds = { 8, 9 } }, r.virtualCopy)
    end)

    it("reports folder stack position, collapse state, top and ordered members", function()
        local top = helper.fakePhoto({ id = 7 })
        local photo = helper.fakePhoto({
            id = 8, isInStackInFolder = true, stackPositionInFolder = 2,
            stackInFolderIsCollapsed = false, topOfStackInFolderContainingPhoto = top,
        })
        photo:setRawMetadata('stackInFolderMembers', { top, photo })
        local _, Handler = setup({ top, photo })

        local r = Handler.getPhotoMetadata({ photo_id = "8" })

        assert.are.same({ position = 2, isCollapsed = false, topPhotoId = 7, memberIds = { 7, 8 } }, r.stack)
        photo:setRawMetadata('stackPositionInFolder', 1)
        photo:setRawMetadata('stackInFolderIsCollapsed', true)
        assert.is_true(Handler.getPhotoMetadata({ photo_id = "8" }).stack.isCollapsed)
    end)

    it("omits copy and stack groups when the photo has neither", function()
        local photo = helper.fakePhoto({ id = 7, isVirtualCopy = false,
            virtualCopies = {}, isInStackInFolder = false })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "7" })

        assert.is_false(r.isVirtualCopy)
        assert.is_nil(r.virtualCopy)
        assert.is_nil(r.stack)
    end)

    it("reads member lists once without reading member metadata", function()
        local members = {}
        for i = 1, 1000 do
            members[i] = { localIdentifier = i, getRawMetadata = function() error("member read") end }
        end
        local meta = { id = 7, virtualCopies = members, isInStackInFolder = true,
            stackInFolderMembers = members, topOfStackInFolderContainingPhoto = members[1] }
        local photo = helper.fakePhoto(meta)
        local reads = {}
        local original = photo.getRawMetadata
        photo.getRawMetadata = function(self, key)
            reads[key] = (reads[key] or 0) + 1
            return original(self, key)
        end
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "7" })

        assert.are.equal(1000, #r.virtualCopy.copyIds)
        assert.are.equal(1000, #r.stack.memberIds)
        assert.are.equal(1, reads.virtualCopies)
        assert.are.equal(1, reads.stackInFolderMembers)
    end)

    it("returns full metadata for a found photo", function()
        local photo = helper.fakePhoto({
            id = "42",
            path = "/p/sunset.jpg",
            fileName = "sunset.jpg",
            rating = 5,
            colorNameForLabel = "red",
            pickStatus = 1,
            keywords = {
                helper.fakeKeyword("summer"),
                helper.fakeKeyword("beach", { parent = helper.fakeKeyword("Places") }),
            },
            cameraMake = "Canon",
            cameraModel = "R5",
            developSettings = {
                Exposure2012 = 0.5,
                WhiteBalance = "Custom",
                ConvertToGrayscale = true,
                ToneCurveName2012 = "Custom",
                ToneCurvePV2012 = { 0, 0, 64, 48, 255, 255 },
                ToneCurvePV2012Red = { 0, 0, 255, 250 },
            },
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "42", sections = { "developSettings" } })

        assert.are.equal("/p/sunset.jpg", r.path)
        assert.are.equal(5, r.rating)
        assert.are.equal("Canon", r.cameraMake)
        assert.are.equal(0.5, r.developSettings.exposure)
        assert.is_true(r.developSettings.convertToGrayscale)
        assert.are.equal("Custom", r.developSettings.toneCurveName)
        assert.are.same({ 0, 0, 64, 48, 255, 255 }, r.developSettings.toneCurve)
        assert.are.same({ 0, 0, 255, 250 }, r.developSettings.toneCurveRed)
        assert.are.same({ "summer", "beach" }, r.keywords)
        assert.are.same({ "summer", "Places|beach" }, r.keywordPaths)
    end)

    it("exposes HSL develop settings with SDK keys", function()
        local photo = helper.fakePhoto({
            id = "43",
            path = "/p/portrait.jpg",
            fileName = "portrait.jpg",
            developSettings = {
                HueAdjustmentRed = -8,
                SaturationAdjustmentOrange = -15,
                LuminanceAdjustmentYellow = 6,
            },
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "43", sections = { "developSettings" } })

        assert.are.equal(-8, r.developSettings.hsl.HueAdjustmentRed)
        assert.are.equal(-15, r.developSettings.hsl.SaturationAdjustmentOrange)
        assert.are.equal(6, r.developSettings.hsl.LuminanceAdjustmentYellow)
    end)

    it("omits HSL group when no HSL develop settings are present", function()
        local photo = helper.fakePhoto({
            id = "44",
            path = "/p/no-hsl.jpg",
            fileName = "no-hsl.jpg",
            developSettings = { Exposure2012 = 0.25 },
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "44", sections = { "developSettings" } })

        assert.is_nil(r.developSettings.hsl)
    end)

    it("reads back lens, transform, crop, detail, effects and parametric splits with SDK keys", function()
        local photo = helper.fakePhoto({
            id = "45",
            path = "/p/landscape.jpg",
            fileName = "landscape.jpg",
            developSettings = {
                LensProfileEnable = 1,
                LensManualDistortionAmount = 12,
                LensProfileSetup = "Custom",
                LensProfileName = "Adobe (Example 35mm F1.8)",
                LensProfileFilename = "Example 35mm F1.8 - RAW.lcp",
                LensProfileDigest = "0123456789ABCDEF0123456789ABCDEF",
                LensProfileIsEmbedded = false,
                LensProfileVignettingScale = 8,
                PerspectiveUpright = 1,
                PerspectiveVertical = -5,
                PerspectiveAspect = 0,
                CropTop = 0.1,
                CropLeft = 0.05,
                CropBottom = 0.9,
                CropRight = 0.95,
                CropAngle = -1.5,
                Sharpness = 40,
                SharpenRadius = 1.2,
                LuminanceSmoothing = 20,
                ColorNoiseReductionSmoothness = 50,
                PostCropVignetteAmount = -20,
                PostCropVignetteStyle = 1,
                GrainAmount = 15,
                ParametricShadowSplit = 25,
                ParametricMidtoneSplit = 50,
                ParametricHighlightSplit = 75,
            },
        })
        local _, Handler = setup({ photo })

        local d = Handler.getPhotoMetadata({ photo_id = "45", sections = { "developSettings" } }).developSettings

        assert.are.same({ LensProfileEnable = 1, LensManualDistortionAmount = 12 }, d.lens)
        assert.are.same({
            LensProfileSetup = "Custom", LensProfileName = "Adobe (Example 35mm F1.8)",
            LensProfileFilename = "Example 35mm F1.8 - RAW.lcp", LensProfileDigest = "0123456789ABCDEF0123456789ABCDEF",
            LensProfileIsEmbedded = false, LensProfileVignettingScale = 8,
        }, d.lensProfile)
        assert.are.same({ PerspectiveUpright = 1, PerspectiveVertical = -5, PerspectiveAspect = 0 }, d.transform)
        assert.are.same(
            { CropTop = 0.1, CropLeft = 0.05, CropBottom = 0.9, CropRight = 0.95, CropAngle = -1.5 },
            d.crop
        )
        assert.are.same(
            { Sharpness = 40, SharpenRadius = 1.2, LuminanceSmoothing = 20, ColorNoiseReductionSmoothness = 50 },
            d.detail
        )
        assert.are.same({ PostCropVignetteAmount = -20, PostCropVignetteStyle = 1, GrainAmount = 15 }, d.effects)
        assert.are.same(
            { ParametricShadowSplit = 25, ParametricMidtoneSplit = 50, ParametricHighlightSplit = 75 },
            d.parametricSplits
        )
    end)

    local EXPECTED_SDK_GROUPS = {
        lens = { "LensProfileEnable", "LensManualDistortionAmount" },
        lensProfile = {
            "LensProfileSetup", "LensProfileName", "LensProfileFilename", "LensProfileDigest",
            "LensProfileIsEmbedded", "LensProfileDistortionScale", "LensProfileVignettingScale", "AutoLateralCA",
        },
        transform = {
            "PerspectiveUpright", "PerspectiveVertical", "PerspectiveHorizontal",
            "PerspectiveRotate", "PerspectiveScale", "PerspectiveAspect",
        },
        crop = { "CropTop", "CropLeft", "CropBottom", "CropRight", "CropAngle" },
        detail = {
            "Sharpness", "SharpenRadius", "SharpenDetail", "SharpenEdgeMasking",
            "LuminanceSmoothing", "LuminanceNoiseReductionDetail",
            "LuminanceNoiseReductionContrast", "ColorNoiseReduction",
            "ColorNoiseReductionDetail", "ColorNoiseReductionSmoothness",
        },
        effects = {
            "PostCropVignetteAmount", "PostCropVignetteMidpoint", "PostCropVignetteRoundness",
            "PostCropVignetteFeather", "PostCropVignetteStyle",
            "GrainAmount", "GrainSize", "GrainFrequency",
        },
        parametricSplits = { "ParametricShadowSplit", "ParametricMidtoneSplit", "ParametricHighlightSplit" },
        extended = { "CameraProfile", "PerspectiveX", "PerspectiveY", "DefringePurpleAmount", "DefringePurpleHueLo", "DefringePurpleHueHi", "DefringeGreenAmount", "DefringeGreenHueLo", "DefringeGreenHueHi", "ColorGradeBlending", "ColorGradeGlobalHue", "ColorGradeGlobalSat", "ColorGradeGlobalLum", "ColorGradeShadowLum", "ColorGradeMidtoneHue", "ColorGradeMidtoneSat", "ColorGradeMidtoneLum", "ColorGradeHighlightLum", "SplitToningShadowHue", "SplitToningShadowSaturation", "SplitToningHighlightHue", "SplitToningHighlightSaturation", "SplitToningBalance", "CurveRefineSaturation", "OverrideLookVignette", "AllowFilters" },
    }

    for field, keys in pairs(EXPECTED_SDK_GROUPS) do
        it("puts exactly the " .. field .. " settings in the " .. field .. " group", function()
            local settings, expected = {}, {}
            for index, key in ipairs(keys) do
                settings[key] = index
                expected[key] = index
            end
            local photo = helper.fakePhoto({
                id = "47",
                path = "/p/group.jpg",
                fileName = "group.jpg",
                developSettings = settings,
            })
            local _, Handler = setup({ photo })

            local d = Handler.getPhotoMetadata({ photo_id = "47", sections = { "developSettings" } }).developSettings

            assert.are.same(expected, d[field])
            for otherField in pairs(EXPECTED_SDK_GROUPS) do
                if otherField ~= field then
                    assert.is_nil(d[otherField])
                end
            end
        end)
    end

    it("omits SDK develop groups when none of their settings are present", function()
        local photo = helper.fakePhoto({
            id = "46",
            path = "/p/plain.jpg",
            fileName = "plain.jpg",
            developSettings = { Exposure2012 = 0.25 },
        })
        local _, Handler = setup({ photo })

        local d = Handler.getPhotoMetadata({ photo_id = "46", sections = { "developSettings" } }).developSettings

        assert.is_nil(d.lens)
        assert.is_nil(d.lensProfile)
        assert.is_nil(d.transform)
        assert.is_nil(d.crop)
        assert.is_nil(d.detail)
        assert.is_nil(d.effects)
        assert.is_nil(d.parametricSplits)
        assert.is_nil(d.upright)
    end)

    it("summarizes the saved Upright guides in the read-only upright group", function()
        local photo = helper.fakePhoto({
            id = "48",
            path = "/p/upright.arw",
            fileName = "upright.arw",
            developSettings = {
                PerspectiveUpright = 5,
                UprightFourSegmentsCount = 2,
                UprightFourSegments_0 = "0.7065,0.1323,0.2547,0.1266",
                UprightFourSegments_1 = "0.7065,0.934,0.2547,0.9474",
                UprightFourSegments_2 = "0.1,0.1,0.1,0.9",
                UprightTransform_5 = "1,0,0,0,1,0,0,0,1",
                UprightVersion = 151388160,
                UprightPreview = false,
            },
        })
        local _, Handler = setup({ photo })

        local d = Handler.getPhotoMetadata({ photo_id = "48", sections = { "developSettings" } }).developSettings

        assert.are.same({
            guideCount = 2,
            guides = { "0.7065,0.1323,0.2547,0.1266", "0.7065,0.934,0.2547,0.9474" },
            guidedCorrection = true,
        }, d.upright)
        assert.are.same({ PerspectiveUpright = 5 }, d.transform)
    end)

    it("omits the upright group for a photo without guides", function()
        local photo = helper.fakePhoto({
            id = "49", path = "/p/plain.arw", fileName = "plain.arw",
            developSettings = { UprightFourSegmentsCount = 0, UprightVersion = 151388160, UprightTransformCount = 6 },
        })
        local _, Handler = setup({ photo })
        local d = Handler.getPhotoMetadata({ photo_id = "49", sections = { "developSettings" } }).developSettings
        assert.is_nil(d.upright)
    end)

    it("exposes IPTC location, GPS, and copyright metadata", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/p/street.jpg",
            fileName = "street.jpg",
            title = "Main Street",
            caption = "Downtown at dusk",
            headline = "Evening commute",
            location = "5th Avenue",
            city = "New York",
            stateProvince = "NY",
            country = "USA",
            isoCountryCode = "US",
            gps = { latitude = 40.7128, longitude = -74.006 },
            gpsAltitude = 10.5,
            creator = "Jane Doe",
            copyright = "© Jane Doe",
            copyrightState = "Copyrighted",
            rightsUsageTerms = "All rights reserved",
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "7", sections = { "developSettings" } })

        assert.are.equal("Main Street", r.title)
        assert.are.equal("Downtown at dusk", r.caption)
        assert.are.equal("5th Avenue", r.location.sublocation)
        assert.are.equal("New York", r.location.city)
        assert.are.equal("US", r.location.isoCountryCode)
        assert.are.equal(40.7128, r.gps.latitude)
        assert.are.equal(-74.006, r.gps.longitude)
        assert.are.equal(10.5, r.gps.altitude)
        assert.are.equal("Jane Doe", r.copyright.creator)
        assert.are.equal("Copyrighted", r.copyright.status)
    end)

    it("omits gps, location, and copyright groups when empty", function()
        local photo = helper.fakePhoto({ id = "8", path = "/p/no-gps.jpg", fileName = "no-gps.jpg" })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "8", sections = { "developSettings" } })
        assert.is_nil(r.gps)
        assert.is_nil(r.location)
        assert.is_nil(r.copyright)
    end)

    it("omits the gps group when the raw table carries no coordinates", function()
        local photo = helper.fakePhoto({ id = "10", fileName = "empty-gps.jpg", gps = {} })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "10", sections = { "developSettings" } })
        assert.is_nil(r.gps)
    end)

    it("reads only valid SDK metadata keys (mock rejects typos)", function()
        -- Guards against a typo'd key that would throw inside withReadAccessDo
        -- in real Lightroom. The mock errors on keys absent from the SDK allowlist.
        local photo = helper.fakePhoto({ id = "9", fileName = "f.jpg" })
        assert.has_error(function() photo:getFormattedMetadata("copyrightStatus") end)
        assert.has_no.errors(function() photo:getFormattedMetadata("copyrightState") end)
    end)

    it("falls back to lookup by path when local id misses", function()
        local photo = helper.fakePhoto({
            id = "99",
            path = "/match-by-path.jpg",
            fileName = "f.jpg",
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "/match-by-path.jpg" })
        assert.are.equal("/match-by-path.jpg", r.path)
    end)

    it("resolves the photo OUTSIDE the read-access gate", function()
        local photo = helper.fakePhoto({ id = "99", path = "/p.jpg", fileName = "p.jpg" })
        local catalog, Handler = setup({ photo })

        Handler.getPhotoMetadata({ photo_id = "/p.jpg" })

        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("errors when photo not found", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.getPhotoMetadata({ photo_id = "missing" })
        end)
    end)

    it("reports an unknown numeric id as not found", function()
        local _, Handler = setup({ helper.fakePhoto({ id = 1, path = "/p.jpg" }) })
        local ok, err = pcall(Handler.getPhotoMetadata, { photo_id = "999999999" })
        assert.is_false(ok)
        assert.is_not_nil(tostring(err):find("Photo not found: 999999999", 1, true))
    end)

    it("errors without photo_id", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.getPhotoMetadata({}) end)
    end)
end)

describe("HandlerMetadata.setGps", function()
    it("writes latitude and longitude to found photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", gps = { latitude = 1, longitude = 2 } })
        local _, Handler = setup({ p1, p2 })

        local r = Handler.setGps({ photo_ids = { "1", "2" }, latitude = 48.5818, longitude = 7.7509 })

        assert.is_true(r.success)
        assert.are.equal(2, r.updated)
        assert.is_nil(r.message)
        assert.are.same({ latitude = 48.5818, longitude = 7.7509 }, p1:getRawMetadata("gps"))
        assert.are.same({ latitude = 48.5818, longitude = 7.7509 }, p2:getRawMetadata("gps"))
    end)

    it("leaves altitude alone unless one is given", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", gpsAltitude = 12 })
        local _, Handler = setup({ p1 })

        Handler.setGps({ photo_ids = { "1" }, latitude = 0, longitude = 0 })
        assert.are.equal(12, p1:getRawMetadata("gpsAltitude"))

        local r = Handler.setGps({ photo_ids = { "1" }, latitude = 0, longitude = 0, altitude = 140.5 })
        assert.are.equal(140.5, p1:getRawMetadata("gpsAltitude"))
        assert.is_nil(r.altitude)
        assert.is_nil(r.latitude)
        assert.is_nil(r.longitude)
        assert.is_nil(r.message)
    end)

    it("clears altitude with clear_altitude", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", gpsAltitude = 3000 })
        local _, Handler = setup({ p1 })

        local r = Handler.setGps({ photo_ids = { "1" }, latitude = 54.4, longitude = 18.6, clear_altitude = true })

        assert.is_nil(p1:getRawMetadata("gpsAltitude"))
        assert.is_nil(r.altitude_cleared)
        assert.is_nil(r.altitude)
    end)

    it("rejects an out-of-range altitude and a conflicting or bad clear_altitude", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", gpsAltitude = 12 })
        local catalog, Handler = setup({ p1 })
        local base = { photo_ids = { "1" }, latitude = 1, longitude = 1 }
        local function with(extra)
            local args = {}
            for k, v in pairs(base) do args[k] = v end
            for k, v in pairs(extra) do args[k] = v end
            return args
        end

        assert.has_error(function() Handler.setGps(with({ altitude = math.huge })) end,
            "altitude must be a number between -20000 and 100000 (metres)")
        assert.has_error(function() Handler.setGps(with({ altitude = -20001 })) end,
            "altitude must be a number between -20000 and 100000 (metres)")
        assert.has_error(function() Handler.setGps(with({ altitude = 5, clear_altitude = true })) end,
            "altitude and clear_altitude cannot be used together")
        assert.has_error(function() Handler.setGps(with({ clear_altitude = "yes" })) end,
            "clear_altitude must be a boolean")

        assert.are.equal(0, catalog.getQueryCount())
        assert.are.equal(12, p1:getRawMetadata("gpsAltitude"))
    end)

    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ p1 })

        Handler.setGps({ photo_ids = { "1" }, latitude = 1, longitude = 1 })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("reports unknown photos instead of claiming a silent success", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ p1 })

        local r = Handler.setGps({ photo_ids = { "1", "missing" }, latitude = 1, longitude = 1 })

        assert.are.equal(1, r.updated)
        assert.are.same({ "missing" }, r.missing)
    end)

    it("rejects missing, non-numeric and out-of-range coordinates before scanning", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ p1 })

        assert.has_error(function() Handler.setGps({ latitude = 1, longitude = 1 }) end)
        assert.has_error(function() Handler.setGps({ photo_ids = { "1" }, longitude = 1 }) end,
            "latitude must be a number between -90 and 90")
        assert.has_error(function() Handler.setGps({ photo_ids = { "1" }, latitude = "1", longitude = 1 }) end,
            "latitude must be a number between -90 and 90")
        assert.has_error(function() Handler.setGps({ photo_ids = { "1" }, latitude = 90.1, longitude = 1 }) end,
            "latitude must be a number between -90 and 90")
        assert.has_error(function() Handler.setGps({ photo_ids = { "1" }, latitude = 1, longitude = -181 }) end,
            "longitude must be a number between -180 and 180")
        assert.has_error(function()
            Handler.setGps({ photo_ids = { "1" }, latitude = 1, longitude = 1, altitude = "high" })
        end, "altitude must be a number between -20000 and 100000 (metres)")

        assert.are.equal(0, catalog.getQueryCount())
        assert.is_nil(p1:getRawMetadata("gps"))
    end)
end)

describe("HandlerMetadata.setLocation", function()
    it("writes the given IPTC location fields to found photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", city = "Paris" })
        local _, Handler = setup({ p1, p2 })

        local r = Handler.setLocation({
            photo_ids = { "1", "2" },
            sublocation = "Nelson-Atkins Museum of Art",
            city = "Kansas City",
            state_province = "Missouri",
            country = "United States",
            iso_country_code = "US",
        })

        assert.is_true(r.success)
        assert.are.equal(2, r.updated)
        assert.are.same({ "sublocation", "city", "state_province", "country", "iso_country_code" }, r.fields)
        assert.is_nil(r.message)
        for _, p in ipairs({ p1, p2 }) do
            assert.are.equal("Nelson-Atkins Museum of Art", p:getRawMetadata("location"))
            assert.are.equal("Kansas City", p:getRawMetadata("city"))
            assert.are.equal("Missouri", p:getRawMetadata("stateProvince"))
            assert.are.equal("United States", p:getRawMetadata("country"))
            assert.are.equal("US", p:getRawMetadata("isoCountryCode"))
        end
    end)

    it("leaves fields that are not given unchanged", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", city = "Sydney", country = "Australia" })
        local _, Handler = setup({ p1 })

        local r = Handler.setLocation({ photo_ids = { "1" }, sublocation = "Bondi Beach" })

        assert.are.same({ "sublocation" }, r.fields)
        assert.are.equal("Bondi Beach", p1:getRawMetadata("location"))
        assert.are.equal("Sydney", p1:getRawMetadata("city"))
        assert.are.equal("Australia", p1:getRawMetadata("country"))
    end)

    it("clears a field given as an empty string", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", location = "Old venue", city = "Berlin" })
        local _, Handler = setup({ p1 })

        Handler.setLocation({ photo_ids = { "1" }, sublocation = "" })

        -- Not nil: Lightroom stores nil on these fields as the text "nil".
        assert.are.equal("", p1:getRawMetadata("location"))
        assert.are.equal("Berlin", p1:getRawMetadata("city"))
    end)

    it("does not touch GPS", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", gps = { latitude = 1, longitude = 2 } })
        local _, Handler = setup({ p1 })

        Handler.setLocation({ photo_ids = { "1" }, city = "Rotorua" })

        assert.are.same({ latitude = 1, longitude = 2 }, p1:getRawMetadata("gps"))
    end)

    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ p1 })

        Handler.setLocation({ photo_ids = { "1" }, city = "Memphis" })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("reports unknown photos instead of claiming a silent success", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ p1 })

        local r = Handler.setLocation({ photo_ids = { "1", "missing" }, city = "Munich" })

        assert.are.equal(1, r.updated)
        assert.are.same({ "missing" }, r.missing)
    end)

    it("rejects missing ids, no fields and non-string values before scanning", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", city = "Salzburg" })
        local catalog, Handler = setup({ p1 })

        assert.has_error(function() Handler.setLocation({ city = "Vienna" }) end, "photo_ids is required")
        assert.has_error(function() Handler.setLocation({ photo_ids = { "1" } }) end,
            "give at least one of sublocation, city, state_province, country, iso_country_code")
        assert.has_error(function() Handler.setLocation({ photo_ids = { "1" }, city = 42 }) end,
            "city must be a string")
        assert.has_error(function() Handler.setLocation({ photo_ids = { "1" }, iso_country_code = true }) end,
            "iso_country_code must be a string")

        assert.are.equal(0, catalog.getQueryCount())
        assert.are.equal("Salzburg", p1:getRawMetadata("city"))
    end)
end)

describe("HandlerMetadata.setMetadata", function()
    it("writes and clears accessibility text on multiple photos", function()
        local photos = { helper.fakePhoto({ id = "1" }), helper.fakePhoto({ id = "2" }) }
        local _, Handler = setup(photos)
        local r = Handler.setMetadata({ photo_ids = { "1", "2" }, alt_text = "A red barn",
            extended_description = "A barn beside a field" })
        assert.are.equal(2, r.updated)
        assert.are.same({ "alt_text", "extended_description" }, r.fields)
        for _, photo in ipairs(photos) do
            assert.are.equal("A red barn", photo:getRawMetadata("altTextAccessibility"))
            assert.are.equal("A barn beside a field", photo:getRawMetadata("extDescrAccessibility"))
        end
        Handler.setMetadata({ photo_ids = { "1", "2" }, title = "New" })
        for _, photo in ipairs(photos) do
            assert.are.equal("A red barn", photo:getRawMetadata("altTextAccessibility"))
        end
        Handler.setMetadata({ photo_ids = { "1", "2" }, alt_text = "", extended_description = "" })
        for _, photo in ipairs(photos) do
            assert.are.equal("", photo:getRawMetadata("altTextAccessibility"))
            assert.are.equal("", photo:getRawMetadata("extDescrAccessibility"))
        end
    end)

    it("rejects unsupported accessibility fields before changing ordinary fields", function()
        local photo = helper.fakePhoto({ id = "1", title = "Keep" })
        local getRawMetadata = photo.getRawMetadata
        photo.getRawMetadata = function(self, key)
            if key == "altTextAccessibility" or key == "extDescrAccessibility" then error("unknown key") end
            return getRawMetadata(self, key)
        end
        photo.setRawMetadata = function() error("unexpected write") end
        local _, Handler = setup({ photo })
        assert.has_error(function()
            Handler.setMetadata({ photo_ids = { "1" }, title = "New", alt_text = "A red barn" })
        end, "Accessibility text requires Lightroom Classic 13.2 or later")
        assert.are.equal("Keep", photo:getRawMetadata("title"))
    end)

    it("explains the Lightroom requirement when an accessibility write fails", function()
        local photo = helper.fakePhoto({ id = "1" })
        photo.setRawMetadata = function() error("unknown key", 0) end
        local _, Handler = setup({ photo })
        assert.has_error(function()
            Handler.setMetadata({ photo_ids = { "1" }, extended_description = "A barn" })
        end, "Accessibility text requires Lightroom Classic 13.2 or later: unknown key")
    end)

    it("writes every given field to found photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", title = "Old" })
        local _, Handler = setup({ p1, p2 })

        local r = Handler.setMetadata({
            photo_ids = { "1", "2" },
            title = "Dunluce Castle",
            caption = "Ruins on the Causeway Coast",
            headline = "Northern Ireland",
            creator = "Matthew Pearon",
            copyright = "© 2025 Matthew Pearon; All rights reserved.",
            rights_usage_terms = "No reuse without permission",
            copyright_info_url = "https://example.com/licensing",
            creator_url = "https://example.com",
        })

        assert.is_true(r.success)
        assert.are.equal(2, r.updated)
        assert.are.same({ "title", "caption", "headline", "creator", "copyright",
            "rights_usage_terms", "copyright_info_url", "creator_url" }, r.fields)
        assert.is_nil(r.message)
        for _, p in ipairs({ p1, p2 }) do
            assert.are.equal("Dunluce Castle", p:getRawMetadata("title"))
            assert.are.equal("Ruins on the Causeway Coast", p:getRawMetadata("caption"))
            assert.are.equal("Northern Ireland", p:getRawMetadata("headline"))
            assert.are.equal("Matthew Pearon", p:getRawMetadata("creator"))
            assert.are.equal("© 2025 Matthew Pearon; All rights reserved.", p:getRawMetadata("copyright"))
            assert.are.equal("No reuse without permission", p:getRawMetadata("rightsUsageTerms"))
            assert.are.equal("https://example.com/licensing", p:getRawMetadata("copyrightInfoUrl"))
            assert.are.equal("https://example.com", p:getRawMetadata("creatorUrl"))
        end
    end)

    it("leaves fields that are not given unchanged", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", title = "Keep", copyright = "© 2024" })
        local _, Handler = setup({ p1 })

        Handler.setMetadata({ photo_ids = { "1" }, creator = "Matthew Pearon" })

        assert.are.equal("Keep", p1:getRawMetadata("title"))
        assert.are.equal("© 2024", p1:getRawMetadata("copyright"))
        assert.are.equal("Matthew Pearon", p1:getRawMetadata("creator"))
    end)

    it("clears a field given as an empty string", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", caption = "Old caption", title = "Keep" })
        local _, Handler = setup({ p1 })

        Handler.setMetadata({ photo_ids = { "1" }, caption = "" })

        -- Not nil: Lightroom stores nil on these fields as the text "nil".
        assert.are.equal("", p1:getRawMetadata("caption"))
        assert.are.equal("Keep", p1:getRawMetadata("title"))
    end)

    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ p1 })

        Handler.setMetadata({ photo_ids = { "1" }, title = "T" })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("reports unknown photos instead of claiming a silent success", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ p1 })

        local r = Handler.setMetadata({ photo_ids = { "1", "missing" }, title = "T" })

        assert.are.equal(1, r.updated)
        assert.are.same({ "missing" }, r.missing)
    end)

    it("rejects missing ids, no fields and bad values before scanning", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", title = "Keep" })
        local catalog, Handler = setup({ p1 })

        assert.has_error(function() Handler.setMetadata({ title = "T" }) end, "photo_ids is required")
        assert.has_error(function() Handler.setMetadata({ photo_ids = { "1" } }) end,
            "give at least one of title, caption, headline, creator, copyright, rights_usage_terms, "
            .. "copyright_info_url, creator_url, alt_text, extended_description")
        assert.has_error(function() Handler.setMetadata({ photo_ids = { "1" }, title = 7 }) end,
            "title must be a string")

        assert.are.equal(0, catalog.getQueryCount())
        assert.are.equal("Keep", p1:getRawMetadata("title"))
    end)
end)

describe("HandlerMetadata bulk calls", function()
    local function photos(n)
        local list = {}
        for i = 1, n do list[i] = helper.fakePhoto({ id = tostring(i), path = "/" .. i .. ".jpg" }) end
        return list
    end
    local function ids(n)
        local list = {}
        for i = 1, n do list[i] = tostring(i) end
        return list
    end

    it("set_location writes 120 photos in three transactions", function()
        local list = photos(120)
        local catalog, Handler = setup(list)
        local r = Handler.setLocation({ photo_ids = ids(120), country = "Greece", iso_country_code = "GR" })
        assert.are.equal(120, r.updated)
        assert.are.equal(3, catalog.getWriteAccessCount())
        assert.are.equal("GR", list[120]:getRawMetadata("isoCountryCode"))
    end)

    it("set_gps and set_metadata are chunked too", function()
        local list = photos(60)
        local catalog, Handler = setup(list)
        Handler.setGps({ photo_ids = ids(60), latitude = 37.1, longitude = 25.4 })
        assert.are.equal(2, catalog.getWriteAccessCount())
        Handler.setMetadata({ photo_ids = ids(60), title = "Naxos" })
        assert.are.equal(4, catalog.getWriteAccessCount())
        assert.are.equal("Naxos", list[60]:getRawMetadata("title"))
    end)

    it("get_photo_metadata reads 100 photos in short read gates, in request order", function()
        local list = photos(100)
        local catalog, Handler = setup(list)
        local before = catalog.getReadAccessCount()
        local r = Handler.getPhotoMetadata({ photo_ids = ids(100) })
        assert.are.equal(100, #r.photos)
        assert.are.equal("1", r.photos[1].id)
        assert.are.equal("100", r.photos[100].id)
        assert.are.equal(5, catalog.getReadAccessCount() - before)
    end)
end)
