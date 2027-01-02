local helper = require 'spec_helper'
local Store = require 'fake_mask_store'

local function errorOf(fn)
    local ok, err = pcall(fn)
    assert.is_false(ok)
    return tostring(err)
end

local DIGEST = "ABCDEF0123456789ABCDEF0123456789"

local function computeEveryEntry(opts)
    return function(state)
        for _, entry in ipairs(state.entries) do
            for _, component in ipairs(entry.CorrectionMasks) do
                if component.What == "Mask/Image" and component.MaskDigest == nil then
                    local category = component.MaskSubCategoryID
                    if opts.absentCategories and opts.absentCategories[category] then
                        component.ErrorReason = 1
                    elseif not opts.neverCompute then
                        component.MaskDigest = DIGEST
                        component.InputDigest = DIGEST
                        component.LocalInputDigest = DIGEST
                    end
                end
            end
        end
    end
end

local function existingGradient()
    return Store.correction("Sky gradient", { Store.linearComponent({ MaskID = "C1T1" }) }, { CorrectionID = "C1" })
end

local function setup(opts)
    opts = opts or {}
    local photo = helper.fakePhoto({ id = "1", path = "/1.jpg" })
    -- Live on 16.0.1: a written AI correction reads back without CorrectionID until updateAISettings.
    local pendingIds = {}
    local store
    store = Store.attach(photo, {
        entries = opts.entries,
        processVersion = opts.processVersion,
        transformWrite = function(stored, writeNumber)
            for index, entry in ipairs(stored) do
                if store.writes[writeNumber][index].CorrectionID == nil then
                    pendingIds[entry] = entry.CorrectionID
                    entry.CorrectionID = nil
                end
            end
            return stored
        end,
    })
    local calls = { updateAI = 0, modules = {}, catalogs = 0, photo = photo }
    if not opts.withoutUpdateAi then
        photo.updateAISettings = function()
            calls.updateAI = calls.updateAI + 1
            if opts.updateFails then error("AI update failed") end
            for _, entry in ipairs(store.entries) do
                if pendingIds[entry] then entry.CorrectionID, pendingIds[entry] = pendingIds[entry], nil end
            end
            computeEveryEntry(opts)(store)
            if opts.afterCompute then opts.afterCompute(store.entries) end
            if opts.dropLastEntry then store.entries[#store.entries] = nil end
        end
    end
    local catalog = helper.fakeCatalog({ photos = { photo } })
    Store.trackGates(store, catalog)

    helper.installImport({
        LrApplication = {
            activeCatalog = function() calls.catalogs = calls.catalogs + 1; return catalog end,
            versionTable = function() return opts.version or { major = 15, minor = 6 } end,
        },
        LrApplicationView = {
            getCurrentModuleName = function() return "library" end,
            switchToModule = function(name) calls.modules[#calls.modules + 1] = name end,
        },
        LrDevelopController = {},
        LrSelection = {},
        LrTasks = { pcall = pcall, sleep = function() end },
        LrLogger = helper.defaultLrLogger(),
    })
    for _, name in ipairs({
        "HandlerMaskCreate", "HandlerAiMasks", "AiMaskParts", "GuardedMaskWrite", "DevelopSession", "Log",
    }) do
        package.loaded[name] = nil
    end
    return require 'HandlerMaskCreate', store, calls
end

describe("HandlerMaskCreate.createMask people", function()
    local function combined()
        return { type = "people", photo_id = "1", parts = { "face_skin", "body_skin" }, combine_parts = true }
    end

    it("puts both parts in one additive mask and reports one id even after reordering", function()
        local Handler, store, calls = setup({ entries = { existingGradient() }, afterCompute = function(entries)
            local parts = entries[2].CorrectionMasks
            parts[1], parts[2] = parts[2], parts[1]
        end })
        local result = Handler.createMask(combined())
        assert.are.equal(2, #store.entries)
        assert.are.equal("Sky gradient", store.entries[1].CorrectionName)
        local components = store.writes[1][2].CorrectionMasks
        assert.are.equal(2, #components)
        assert.are.equal(2, components[1].MaskSubCategoryID)
        assert.are.equal(4, components[2].MaskSubCategoryID)
        for _, component in ipairs(components) do
            assert.are.equal(3, component.MaskSubType)
            assert.are.equal(0, component.MaskBlendMode)
            assert.is_false(component.MaskInverted)
            assert.is_nil(component.MaskDigest)
        end
        assert.are.equal(1, calls.updateAI)
        assert.are.equal("C2", result.mask_id)
        assert.are.same({ { mask_id = "C2", parts = { "face_skin", "body_skin" } } }, result.masks)
    end)

    it("removes only the combined mask and names the missing part after computation", function()
        local Handler, store = setup({ entries = { existingGradient() }, absentCategories = { [4] = true } })
        local message = errorOf(function() Handler.createMask(combined()) end)
        assert.matches("found no body_skin", message, 1, true)
        assert.are.same({ existingGradient() }, store.entries)
    end)

    it("never writes again on pending, missing, duplicate or replaced combined components", function()
        for _, change in ipairs({
            function(e) e.CorrectionMasks[2].MaskDigest = nil end,
            function(e) e.CorrectionMasks[1].ErrorReason = 1; e.CorrectionMasks[2].MaskDigest = "" end,
            function(e) e.CorrectionMasks[2] = nil end,
            function(e) e.CorrectionMasks[2].MaskSubCategoryID = 2 end,
            function(e) e.CorrectionMasks[2].MaskSubType = 0 end,
            function(e) e.CorrectionMasks[2].MaskActive = false end,
            function(e) e.CorrectionMasks[2].MaskInverted = true end,
        }) do
            local Handler, store = setup({ afterCompute = function(entries) change(entries[1]) end })
            assert.has_error(function() Handler.createMask(combined()) end)
            assert.are.equal(1, #store.writes)
        end
    end)

    it("never writes again when the combined mask's id changes while it computes", function()
        local Handler, store, calls = setup({ afterCompute = function(entries)
            entries[1].CorrectionMasks[2].MaskDigest = nil
        end })
        local read, reads = calls.photo.getDevelopSettings, 0
        calls.photo.getDevelopSettings = function(...)
            if calls.updateAI > 0 then
                reads = reads + 1
                if reads == 2 then
                    store.entries[1].CorrectionID = "another"
                    store.entries[1].CorrectionMasks[2].MaskDigest = DIGEST
                end
            end
            return read(...)
        end
        local message = errorOf(function() Handler.createMask(combined()) end)
        assert.matches("Could not verify every combined People part", message, 1, true)
        assert.are.equal(1, #store.writes)
    end)

    it("never writes again when another correction appears while the combined mask computes", function()
        local Handler, store = setup({ afterCompute = function(entries)
            entries[#entries + 1] = existingGradient()
        end })
        local message = errorOf(function() Handler.createMask(combined()) end)
        assert.matches("Could not verify every combined People part", message, 1, true)
        assert.are.equal(1, #store.writes)
        assert.are.equal(2, #store.entries)
    end)

    it("keeps a combined mask untouched if the SDK throws during compute", function()
        local Handler, store = setup({ updateFails = true })
        assert.has_error(function() Handler.createMask(combined()) end)
        assert.are.equal(1, #store.writes)
    end)

    it("writes one all-people mask per part and returns the ids", function()
        local Handler, store, calls = setup()

        local result = Handler.createMask({ type = "people", photo_id = "1", parts = { "hair", "face_skin" } })

        local written = store.writes[1]
        assert.are.equal(2, #written)
        local hair = written[1].CorrectionMasks[1]
        assert.are.equal("Mask/Image", hair.What)
        assert.are.equal(3, hair.MaskSubType)
        assert.are.equal(5, hair.MaskSubCategoryID)
        assert.is_nil(hair.InstanceIDs)
        assert.is_nil(hair.MaskDigest)
        assert.are.equal(2, written[2].CorrectionMasks[1].MaskSubCategoryID)
        assert.are.equal(1, calls.updateAI)
        assert.is_true(result.success)
        assert.are.equal("people", result.type)
        assert.is_nil(result.person)
        assert.are.equal("C1", result.mask_id)
        assert.are.same({
            { mask_id = "C1", part = "hair" },
            { mask_id = "C2", part = "face_skin" },
        }, result.masks)
        assert.are.equal(0, #calls.modules)
    end)

    it("writes entire_person as an all-people part and keeps the masks already on the photo", function()
        local Handler, store = setup({ entries = { existingGradient() } })

        local result = Handler.createMask({ type = "people", photo_id = "1", parts = { "face_skin", "entire_person" } })

        local written = store.writes[1]
        assert.are.equal(3, #written)
        assert.are.equal("Sky gradient", written[1].CorrectionName)
        assert.are.equal(3, written[2].CorrectionMasks[1].MaskSubType)
        assert.are.equal(3, written[3].CorrectionMasks[1].MaskSubType)
        assert.are.equal(13, written[3].CorrectionMasks[1].MaskSubCategoryID)
        assert.are.equal(3, #store.entries)
        assert.are.equal("C2", result.masks[1].mask_id)
    end)

    it("removes the new masks and reports it when the photo has no such part", function()
        local Handler, store = setup({ entries = { existingGradient() }, absentCategories = { [5] = true } })

        local message = errorOf(function()
            Handler.createMask({ type = "people", photo_id = "1", parts = { "face_skin", "hair" } })
        end)

        assert.matches("found no hair on any person in photo 1", message, 1, true)
        assert.matches("no mask was left", message, 1, true)
        assert.are.equal(1, #store.entries)
        assert.are.equal("Sky gradient", store.entries[1].CorrectionName)
    end)

    it("rejects unknown and duplicate parts and a single person before any write", function()
        local Handler, store, calls = setup()

        for _, case in ipairs({
            { { photo_id = "1", parts = { "ears" } }, "Unknown part ears" },
            { { photo_id = "1", parts = { "hair", "hair" } }, "Duplicate part hair" },
            { { photo_id = "1", parts = {} }, "part must be a non-empty list" },
            { { photo_id = "1" }, "part must be a non-empty list" },
            { { photo_id = "1", parts = { "hair" }, person = 2 }, "person is not supported" },
            { { parts = { "hair" } }, "photo_id is required" },
        }) do
            assert.matches(case[2], errorOf(function() case[1].type = "people"; Handler.createMask(case[1]) end), 1, true)
        end
        assert.are.equal(0, store.attempts)
        assert.are.equal(0, store.reads)
        assert.are.equal(0, calls.updateAI)
    end)

    it("fails on a photo that is not found without writing", function()
        local Handler, store = setup()

        assert.matches("Photo not found: 99",
            errorOf(function() Handler.createMask({ type = "people", photo_id = "99", parts = { "hair" } }) end), 1, true)
        assert.are.equal(0, store.attempts)
    end)

    it("refuses on a Lightroom without the AI update call", function()
        local Handler, store = setup({ withoutUpdateAi = true })

        assert.matches("needs Lightroom Classic 13.3 or later",
            errorOf(function() Handler.createMask({ type = "people", photo_id = "1", parts = { "hair" } }) end), 1, true)
        assert.are.equal(0, store.attempts)
    end)

    it("refuses on an untested Lightroom version without writing", function()
        local Handler, store = setup({ version = { major = 14, minor = 5 } })

        assert.matches("not a version this tool has been tested on",
            errorOf(function() Handler.createMask({ type = "people", photo_id = "1", parts = { "hair" } }) end), 1, true)
        assert.are.equal(0, store.attempts)
    end)

    it("removes the new masks when the AI update call fails", function()
        local Handler, store = setup({ updateFails = true })

        local message = errorOf(function() Handler.createMask({ type = "people", photo_id = "1", parts = { "hair" } }) end)

        assert.matches("Lightroom could not compute the masks", message, 1, true)
        assert.are.equal(0, #store.entries)
    end)

    it("leaves the masks alone and says so when Lightroom never finishes computing", function()
        local Handler, store, calls = setup({ neverCompute = true })

        local message = errorOf(function() Handler.createMask({ type = "people", photo_id = "1", parts = { "hair" } }) end)

        assert.matches("has not finished computing", message, 1, true)
        assert.matches("can freeze Lightroom", message, 1, true)
        assert.are.equal(1, #store.writes)
        assert.are.equal(1, #store.entries)
        assert.are.equal(1, calls.updateAI)
    end)

    it("removes the new masks when Lightroom drops one of them", function()
        local Handler, store = setup({ dropLastEntry = true })

        local message = errorOf(function()
            Handler.createMask({ type = "people", photo_id = "1", parts = { "hair", "lips" } })
        end)

        assert.matches("Lightroom kept 1 of the 2 requested masks", message, 1, true)
        assert.are.equal(0, #store.entries)
    end)

    it("does the catalog reads and writes only inside their gates", function()
        local Handler, store = setup()

        Handler.createMask({ type = "people", photo_id = "1", parts = { "hair" } })

        assert.are.equal(0, store.readsOutsideGate)
        assert.are.equal(0, store.writesOutsideGate)
    end)

    it("rejects a second Develop-driving call while one runs", function()
        local Handler, _, _ = setup()
        local DevelopSession = require 'DevelopSession'
        local message
        DevelopSession.run("other_tool", nil, false, function()
            message = errorOf(function() Handler.createMask({ type = "people", photo_id = "1", parts = { "hair" } }) end)
        end)

        assert.matches("other_tool is already running", message, 1, true)
    end)
end)

describe("HandlerMaskCreate.createMask landscape", function()
    it("refuses Landscape other than Sky alone on the verified 16.1 Mac build, including cleanup", function()
        local mac = _G.MAC_ENV
        finally(function() _G.MAC_ENV = mac end)
        _G.MAC_ENV = true
        local version = { major = 16, minor = 1, revision = 0, build = 202612111216 }
        local Handler, store = setup({ version = version })
        for _, args in ipairs({
            { type = "landscape", categories = { "water" } },
            { type = "landscape", categories = { "sky", "water" } },
        }) do
            args.photo_id = "1"
            assert.matches("not verified", errorOf(function() Handler.createMask(args) end))
        end
        assert.are.equal(0, #store.writes)
        local sky = { type = "landscape", photo_id = "1", categories = { "sky" } }
        assert.are.equal("C1", Handler.createMask(sky).mask_id)
        local previous = Store.correction("Sky", { { What = "Mask/Image", MaskSubType = 2, MaskDigest = DIGEST } },
            { CorrectionID = "Existing" })
        Handler, store = setup({ version = version, entries = { previous }, absentCategories = { [50006] = true } })
        assert.matches("found no sky", errorOf(function() Handler.createMask(sky) end))
        assert.are.equal(1, #store.entries)
        assert.are.equal("Existing", store.entries[1].CorrectionID)
        assert.are.equal(DIGEST, store.entries[1].CorrectionMasks[1].MaskDigest)
    end)

    it("creates People beside an existing Subject on 16.1 and keeps the Subject digests", function()
        local mac = _G.MAC_ENV
        finally(function() _G.MAC_ENV = mac end)
        _G.MAC_ENV = true
        local version = { major = 16, minor = 1, revision = 0, build = 202612111216 }
        local subject = Store.correction("Subject", { { What = "Mask/Image", MaskSubType = 1, MaskDigest = "S",
            InputDigest = "SI", LocalInputDigest = "SL" } }, { CorrectionID = "Existing" })
        local Handler, store = setup({ version = version, entries = { subject } })
        local result = Handler.createMask({ type = "people", photo_id = "1", parts = { "face_skin", "body_skin" },
            combine_parts = true })
        assert.is_truthy(result.mask_id)
        assert.are.equal(2, #store.entries)
        assert.are.equal("S", store.entries[1].CorrectionMasks[1].MaskDigest)
        assert.are.equal(2, #store.entries[2].CorrectionMasks)

        Handler, store = setup({ version = version, entries = { subject }, absentCategories = { [7] = true } })
        assert.matches("found no facial_hair", errorOf(function()
            Handler.createMask({ type = "people", photo_id = "1", parts = { "facial_hair" } })
        end))
        assert.are.equal(1, #store.entries)
        assert.are.equal("SI", store.entries[1].CorrectionMasks[1].InputDigest)
    end)

    it("writes one landscape mask per category and returns the ids", function()
        local Handler, store, calls = setup()

        local result = Handler.createMask({ type = "landscape", photo_id = "1", categories = { "sky", "water", "vegetation" } })

        local written = store.writes[1]
        assert.are.equal(3, #written)
        local sky = written[1].CorrectionMasks[1]
        assert.are.equal("Mask/Image", sky.What)
        assert.are.equal(0, sky.MaskSubType)
        assert.are.equal(50006, sky.MaskSubCategoryID)
        assert.are.equal(50007, written[2].CorrectionMasks[1].MaskSubCategoryID)
        assert.are.equal(50005, written[3].CorrectionMasks[1].MaskSubCategoryID)
        assert.are.equal("Sky", written[1].CorrectionName)
        assert.are.equal(1, calls.updateAI)
        assert.are.equal("landscape", result.type)
        assert.are.equal("C1", result.mask_id)
        assert.are.same({
            { mask_id = "C1", category = "sky" },
            { mask_id = "C2", category = "water" },
            { mask_id = "C3", category = "vegetation" },
        }, result.masks)
    end)

    it("removes every new mask when one category is absent", function()
        local Handler, store = setup({ entries = { existingGradient() }, absentCategories = { [50007] = true } })

        local message = errorOf(function()
            Handler.createMask({ type = "landscape", photo_id = "1", categories = { "sky", "water" } })
        end)

        assert.matches("found no water in photo 1", message, 1, true)
        assert.are.equal(1, #store.entries)
        assert.are.equal("Sky gradient", store.entries[1].CorrectionName)
    end)

    it("rejects unknown and duplicate categories before any write", function()
        local Handler, store = setup()

        for _, case in ipairs({
            { { photo_id = "1", categories = { "lava" } }, "Unknown category lava" },
            { { photo_id = "1", categories = { "sky", "sky" } }, "Duplicate category sky" },
            { { photo_id = "1", categories = {} }, "category must be a non-empty list" },
            { { photo_id = "1" }, "category must be a non-empty list" },
        }) do
            assert.matches(case[2], errorOf(function() case[1].type = "landscape"; Handler.createMask(case[1]) end), 1, true)
        end
        assert.are.equal(0, store.attempts)
        assert.are.equal(0, store.reads)
    end)
end)

describe("HandlerMaskCreate.createMask AI selectors", function()
    it("rejects selectors for another type and unsupported adjustments before catalog access", function()
        local Handler, store, calls = setup()
        for _, case in ipairs({
            { { type = "people", parts = { "hair" }, combine_parts = "true" }, "combine_parts" },
            { { type = "sky", combine_parts = true }, "combine_parts" },
            { { type = "landscape", categories = { "water" }, combine_parts = false }, "combine_parts" },
            { { type = "sky", parts = { "hair" } }, "parts" },
            { { type = "subject", categories = { "sky" } }, "categories" },
            { { type = "background", parts = {} }, "parts" },
            { { type = "people", parts = { "hair" }, categories = { "sky" } }, "categories" },
            { { type = "landscape", categories = { "sky" }, parts = { "hair" } }, "parts" },
            { { type = "people", parts = { "hair" }, adjustments = {} }, "adjustments" },
            { { type = "landscape", categories = { "sky" }, adjustments = { exposure = 1 } }, "adjustments" },
        }) do
            case[1].photo_id = "1"
            assert.matches(case[2], errorOf(function() Handler.createMask(case[1]) end), 1, true)
        end
        assert.are.equal(0, calls.catalogs)
        assert.are.equal(0, calls.updateAI)
        assert.are.equal(0, store.reads)
        assert.are.equal(0, store.attempts)
    end)

    it("keeps both guarded types off untested process versions without writing", function()
        for _, typeName in ipairs({ "people", "landscape" }) do
            local Handler, store, calls = setup({ processVersion = "11.0" })
            local args = { photo_id = "1", type = typeName }
            if typeName == "people" then args.parts = { "hair" } else args.categories = { "sky" } end
            assert.matches("process version", errorOf(function() Handler.createMask(args) end), 1, true)
            assert.are.equal(0, store.attempts)
            assert.are.equal(0, calls.updateAI)
        end
    end)

    it("keeps both guarded types off untested Lightroom versions without writing", function()
        for _, typeName in ipairs({ "people", "landscape" }) do
            local Handler, store, calls = setup({ version = { major = 14, minor = 5 } })
            local args = { photo_id = "1", type = typeName }
            if typeName == "people" then args.parts = { "hair" } else args.categories = { "sky" } end
            assert.matches("not a version this tool has been tested on",
                errorOf(function() Handler.createMask(args) end), 1, true)
            assert.are.equal(0, store.attempts)
            assert.are.equal(0, calls.updateAI)
        end
    end)
end)
