local helper = require 'spec_helper'

local function restricted()
    error("private provider details")
end

local function member(id, count, edited)
    return {
        getPhoto = function() return { localIdentifier = id } end,
        getPublishCount = function() return count end,
        getEditedFlag = function() return edited end,
    }
end

local function container(id, name, collections, sets)
    return {
        localIdentifier = id,
        getName = function() return name end,
        getChildCollections = function() return collections or {} end,
        getChildCollectionSets = function() return sets or {} end,
    }
end

describe("get_publish_status", function()
    local get, catalog, service, collection, members, reads, forbidden
    local query = { service_id = 1, collection_id = 11 }

    before_each(function()
        reads, forbidden = 0, 0
        members = { member(10, 0, true), member(20, 2, true), member(30, 1, false) }
        collection = container(11, "Finals")
        service = container(1, "Gallery", {}, { container(5, "Jobs", { collection }) })
        local other = container(2, "Gallery", { container(22, "Finals") })
        collection.getService = function() return service end
        collection.getPublishedPhotos = function()
            reads = reads + 1
            return members
        end
        catalog = {
            getPublishServices = function() return { service, other } end,
            getPublishedCollectionByLocalIdentifier = function(_, id)
                if id == 11 then return collection end
            end,
        }
        local function unexpected()
            forbidden = forbidden + 1
            restricted()
        end
        for _, object in ipairs({ catalog, service, other, collection, members[1], members[2], members[3] }) do
            setmetatable(object, { __index = unexpected })
        end
        helper.installImport({ LrApplication = { activeCatalog = function() return catalog end } })
        package.loaded.HandlerPublish = nil
        get = require 'HandlerPublish'.getPublishStatus
    end)

    after_each(function()
        -- Includes attempts swallowed by a protected SDK call.
        assert.equals(0, forbidden)
    end)

    it("scopes duplicate names by local IDs and lists nested paths without reading members", function()
        assert.same({ { service_id = 1, name = "Gallery" }, { service_id = 2, name = "Gallery" } },
            get().services)
        assert.same({ { collection_id = 11, path = "Jobs / Finals" } }, get({ service_id = 1 }).collections)
        assert.same({ { collection_id = 22, path = "Finals" } }, get({ service_id = 2 }).collections)
        assert.same({ status = "unavailable" }, get({ service_id = 2, collection_id = 11 }))
        assert.same({ status = "unavailable" }, get({ service_id = 1, collection_id = 99 }))
        assert.has_error(function() get({ collection_id = 11 }) end, "collection_id requires service_id")
        assert.equals(0, reads)
    end)

    it("uses the count before the flag and preserves false", function()
        assert.same({ count = 3, has_more = false, photos = {
            { photo_id = 10, publish_count = 0, edited = true, status = "never_published" },
            { photo_id = 20, publish_count = 2, edited = true, status = "edited" },
            { photo_id = 30, publish_count = 1, edited = false, status = "unchanged" },
        } }, get(query))
    end)

    it("keeps accessible collections alongside a restricted subtree", function()
        local hidden = container(6, "Restricted")
        hidden.getChildCollections = restricted
        service.getChildCollectionSets = function() return { hidden } end
        service.getChildCollections = function() return { collection } end
        assert.same({
            { collection_id = 11, path = "Finals" },
            { status = "unavailable", path = "Restricted / " },
        }, get({ service_id = 1 }).collections)
    end)

    it("does not read off-page flags", function()
        local calls = 0
        members[1].getEditedFlag = function() calls = calls + 1 end
        members[3].getEditedFlag = members[1].getEditedFlag
        local result = get({ service_id = 1, collection_id = 11, offset = 1, limit = 1 })
        assert.equals(3, result.count)
        assert.is_true(result.has_more)
        assert.equals(1, #result.photos)
        assert.equals(20, result.photos[1].photo_id)
        assert.equals(0, calls)
    end)

    it("keeps readable fields without turning missing data into a clean result", function()
        members[1].getPublishCount = restricted
        members[2].getEditedFlag = restricted
        members[3].getPhoto = restricted
        members[4] = member(40, nil, false)
        members[5] = member(50, 1, nil)
        members[6] = member(60, 0, nil)
        assert.same({
            { photo_id = 10, edited = true, status = "unavailable" },
            { photo_id = 20, publish_count = 2, status = "unavailable" },
            { publish_count = 1, edited = false, status = "unavailable" },
            { photo_id = 40, edited = false, status = "unavailable" },
            { photo_id = 50, publish_count = 1, status = "unavailable" },
            { photo_id = 60, publish_count = 0, status = "never_published" },
        }, get(query).photos)
    end)

    it("distinguishes empty services and collections from missing access", function()
        members = {}
        assert.same({ photos = {}, count = 0, has_more = false }, get(query))
        collection.getPublishedPhotos = restricted
        assert.same({ status = "unavailable" }, get(query))
        service.getChildCollectionSets = function() return {} end
        assert.same({ collections = {}, count = 0, has_more = false }, get({ service_id = 1 }))
        service.getChildCollections, service.getChildCollectionSets = restricted, restricted
        assert.same({ status = "unavailable" }, get({ service_id = 1 }))
        service.getName = restricted
        assert.same({ service_id = 1, status = "unavailable" }, get().services[1])
        assert.equals("Gallery", get().services[2].name)
        catalog.getPublishServices = function() return {} end
        assert.same({ services = {}, count = 0, has_more = false }, get())
        catalog.getPublishServices = restricted
        assert.same({ status = "unavailable" }, get())
    end)
end)
