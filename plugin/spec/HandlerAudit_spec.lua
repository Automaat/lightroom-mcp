local helper = require 'spec_helper'
local JSON = require 'JSON'

local function denied()
    error("permission denied /private/provider")
end

local function fixture(id, attrs)
    local meta = {
        id = id, fileName = id .. ".jpg", fileFormat = "JPEG", path = "/private/online",
        smartPreviewInfo = { smartPreviewPath = "/private/preview" },
        altTextAccessibility = "Scene", copyright = "Photographer",
    }
    for key, value in pairs(attrs or {}) do meta[key] = value end
    return helper.fakePhoto(meta)
end

local function setup(photos)
    local clock = { now = 0, yields = 0, scans = 0 }
    local catalog = helper.fakeCatalog({ photos = photos })
    catalog.getPublishServices = function() return {} end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrTasks = { pcall = pcall, yield = function() clock.yields = clock.yields + 1 end },
        LrDate = { currentTime = function() return clock.now end },
        LrUUID = { generateUUID = function()
            clock.scans = clock.scans + 1
            return "scan-" .. clock.scans
        end },
        LrFileUtils = { exists = function(path)
            if path == "/private/denied" then denied() end
            if path == "/private/offline" then return false end
            return "file"
        end },
        LrLogger = helper.defaultLrLogger(),
    })
    for _, name in ipairs({ "HandlerAudit", "HandlerSmartPreviews", "HandlerPublish", "HandlerCollections" }) do
        package.loaded[name] = nil
    end
    return require 'HandlerAudit'.auditCatalog, catalog, clock
end

describe("audit_catalog", function()
    it("reports evidence without leaking metadata, editing or contacting a provider", function()
        local photos = {
            fixture(1, {
                path = "/private/offline", fileName = "Secret.jpg", smartPreviewInfo = {},
                gps = { latitude = 52.762, longitude = 4.718 }, copyright = " ", altTextAccessibility = "",
                developSettings = { MaskGroupBasedCorrections = {
                    { CorrectionMasks = { { What = "Mask/Image" } } },
                } },
            }),
            fixture(2), fixture(3, { fileName = "SECRET.jpg" }),
        }
        local audit, catalog = setup(photos)
        local function member(id, count, edited)
            return {
                getPhoto = function() return photos[id] end,
                getPublishCount = function() return count end,
                getEditedFlag = function() return edited end,
            }
        end
        local collection = { getPublishedPhotos = function()
            return { member(1, 1, true), member(2, 0, true), member(3, 5, false) }
        end }
        local function empty() return {} end
        local folder = { getChildCollections = function() return { collection } end, getChildCollectionSets = empty }
        catalog.getPublishServices = function()
            return { { getChildCollections = empty, getChildCollectionSets = function() return { folder } end } }
        end
        local page = audit({ limit = 1 })
        assert.same({ 1 }, page.affected_ids)
        assert.same({ { photo_id = 1, evidence = {
            unavailable_original = "file_absent", missing_smart_preview = "absent", pending_ai = "pending",
            missing_rights = "no_notice_or_usage_terms", missing_accessibility = "no_alt_text",
            gps = "present", duplicate_filename = { count = 2, first_id = 1 },
            unpublished_edits = "edited_after_publication",
        } } }, page.findings)
        assert.same({}, page.unsupported)
        local encoded = JSON:encode(page)
        for _, secret in ipairs({ "/private", "Secret", "52.762", "4.718", "Photographer" }) do
            assert.is_nil(encoded:find(secret, 1, true))
        end
        catalog.getPublishServices = denied
        catalog.getAllPhotos = denied
        local rest = audit({ scan_id = page.scan_id, offset = page.next_offset })
        assert.same({ 3 }, rest.affected_ids)
        assert.is_false(rest.has_more)
        assert.is_true(rest.coverage.publish.complete)
        assert.equals(0, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("keeps denied reads and unsupported video separate from confirmed findings", function()
        local deniedPhoto = fixture(1, { path = "/private/denied" })
        deniedPhoto.getDevelopSettings = denied
        local audit, catalog = setup({ deniedPhoto, fixture(2, { fileFormat = "VIDEO" }) })
        catalog.getPublishServices = denied
        local read = catalog.batchGetRawMetadata
        function catalog:batchGetRawMetadata(photos, keys)
            if keys[1] == "altTextAccessibility" then denied() end
            return read(self, photos, keys)
        end
        local page = audit()
        assert.same({}, page.findings)
        assert.same({}, page.affected_ids)
        assert.same({
            { photo_id = 1, checks = { "unpublished_edits", "accessibility", "original", "pending_ai" } },
            { photo_id = 2, checks = { "unpublished_edits", "accessibility", "smart_preview", "pending_ai" } },
        }, page.unsupported)
        assert.is_nil(JSON:encode(page):find("private"))
        catalog.getAllPhotos = denied
        assert.has_error(function() audit() end, "Catalog audit unavailable")
    end)

    it("bounds indexing and reads Develop only for the requested page", function()
        local photos, reads = {}, 0
        for i = 1, 10001 do
            photos[i] = { localIdentifier = i, getFormattedMetadata = function() return i .. ".jpg" end }
        end
        photos[10001] = fixture(10001, { fileName = "1.jpg" })
        photos[10001].getDevelopSettings = function() reads = reads + 1 return {} end
        local audit, catalog, clock = setup(photos)
        local largest, batch = 0, catalog.batchGetFormattedMetadata
        function catalog:batchGetFormattedMetadata(items, keys)
            largest = math.max(largest, #items)
            return batch(self, items, keys)
        end
        local page = audit({ offset = 10000 })
        assert.equals(10001, page.total)
        assert.equals(10001, page.coverage.filenames.checked)
        assert.equals(500, largest)
        assert.equals(1, page.scanned)
        assert.equals(1, reads)
        assert.equals(1, page.findings[1].evidence.duplicate_filename.first_id)
        assert.is_true(clock.yields >= 20)
        assert.equals(0, catalog.getWriteAccessCount())
    end)

    it("marks incomplete filename coverage and does not infer a duplicate from unread names", function()
        local photos = {}
        for i = 1, 501 do photos[i] = fixture(i) end
        photos[501] = fixture(501, { fileName = "1.jpg" })
        local audit, catalog, clock = setup(photos)
        local batch = catalog.batchGetFormattedMetadata
        function catalog:batchGetFormattedMetadata(items, keys)
            if keys[1] == "fileName" then clock.now = 7 end
            return batch(self, items, keys)
        end
        local page = audit({ limit = 1 })
        assert.equals(500, page.coverage.filenames.checked)
        assert.is_false(page.coverage.filenames.complete)
        assert.same({ "duplicate_filename" }, page.unsupported[1].checks)
        assert.same({}, page.affected_ids)
    end)

    it("stops a cancelled page at a resumable photo boundary", function()
        local audit, catalog = setup({ fixture(1), fixture(2), fixture(3) })
        local context = { done = 0 }
        function context:isCanceled() return self.done == 1 end
        function context:report(done) self.done = done end
        local page = audit({}, context)
        assert.is_true(page.cancelled)
        assert.equals(1, page.scanned)
        assert.equals(1, page.next_offset)
        assert.equals(0, catalog.getWriteAccessCount())
        local cancelled = audit({}, context)
        assert.equals(0, cancelled.scanned)
        assert.equals(0, cancelled.coverage.filenames.checked)
        assert.is_false(cancelled.coverage.publish.complete)
    end)

    local stale = "Audit scan expired, evicted or catalog changed. Start a new scan."

    it("lets clients interleave pages and evicts the least recently used of four scans", function()
        local audit = setup({ fixture(1), fixture(2, { smartPreviewInfo = {} }) })
        local first = audit({ limit = 1 })
        local second = audit({ limit = 1 })
        local function resume(page)
            return audit({ scan_id = page.scan_id, offset = page.next_offset })
        end
        assert.same({ 2 }, resume(first).affected_ids)
        assert.same({ 2 }, resume(second).affected_ids)
        audit()
        audit()
        assert.same({ 2 }, resume(first).affected_ids)
        audit()
        assert.has_error(function() resume(second) end, stale)
        assert.same({ 2 }, resume(first).affected_ids)
    end)

    it("rejects stale indexes and cross-catalog offsets", function()
        local audit, catalog, clock = setup({ fixture(1) })
        local first = audit()
        local function resume() audit({ scan_id = first.scan_id }) end
        clock.now = 601
        assert.has_error(resume, stale)
        first = audit()
        catalog.getPath = function() return "/other.lrcat" end
        assert.has_error(resume, stale)
    end)

    it("creates a review collection only with separate explicit guarded writes", function()
        local audit, catalog = setup({ fixture(1), fixture(2, { smartPreviewInfo = {} }) })
        local page = audit()
        assert.equals(0, catalog.getWriteAccessCount())
        local collections = require 'HandlerCollections'
        local created = collections.createCollection({ name = "Review" })
        local result = collections.addToCollection({ collection_name = created.path, photo_ids = page.affected_ids })
        assert.equals(1, result.added)
        assert.equals(2, catalog:getChildCollections()[1]:getPhotos()[1].localIdentifier)
        assert.equals(2, catalog.getWriteAccessCount())
    end)
end)
