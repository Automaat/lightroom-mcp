local helper = require 'spec_helper'

local Store = require 'fake_mask_store'

local linearComponent = Store.linearComponent
local radialComponent = Store.radialComponent
local correction = Store.correction

local function errorOf(fn)
    local ok, err = pcall(fn)
    assert.is_false(ok)
    return tostring(err)
end

local function setup(opts)
    opts = opts or {}
    local photo = { localIdentifier = 1 }
    local state = Store.attach(photo, opts)
    state.sleeps = 0
    local version = opts.version or { major = 15, minor = 6, revision = 0 }
    local catalog = {
        withReadAccessDo = function(_, fn) fn() end,
        withWriteAccessDo = function(_, _, fn) fn() end,
    }
    Store.trackGates(state, catalog)
    helper.installImport({
        LrApplication = { versionTable = function() return version end },
        LrTasks = {
            pcall = pcall,
            sleep = function() state.sleeps = state.sleeps + 1 end,
        },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.GuardedMaskWrite = nil
    package.loaded.Log = nil
    local Guard = require 'GuardedMaskWrite'
    return Guard, catalog, photo, state
end

local function appendGradient(component)
    return function(entries)
        entries[#entries + 1] = correction("New", { component })
        return entries
    end
end

describe("GuardedMaskWrite.preflight", function()
    it("returns the existing entries on a tested Lightroom and process version", function()
        local Guard, catalog, photo = setup({ entries = { correction("A", { linearComponent() }) } })

        local entries = Guard.preflight(catalog, photo)

        assert.are.equal(1, #entries)
        assert.are.equal("A", entries[1].CorrectionName)
    end)

    it("returns an empty list for a photo without masks", function()
        local Guard, catalog, photo = setup()

        assert.are.same({}, Guard.preflight(catalog, photo))
    end)

    it("reads settings inside the read gate", function()
        local Guard, catalog, photo, state = setup()

        Guard.preflight(catalog, photo)

        assert.are.equal(0, state.readsOutsideGate)
        assert.are.equal(1, state.reads)
    end)

    it("refuses an untested Lightroom version and names it", function()
        local Guard, catalog, photo = setup({ version = { major = 15, minor = 7 } })

        local message = errorOf(function() Guard.preflight(catalog, photo) end)

        assert.is_truthy(message:find("15.7", 1, true))
        assert.is_truthy(message:find("tested: 15.6", 1, true))
        assert.is_truthy(message:find("Nothing was changed", 1, true))
    end)

    it("allows depth range writes only where a missing depth sample marks a photo without depth", function()
        local Guard = setup()
        Guard.requireDepthRangeVersion()

        local Guard16 = setup({ version = { major = 16, minor = 0 } })
        local message = errorOf(function() Guard16.requireDepthRangeVersion() end)

        assert.is_truthy(message:find("Lightroom Classic 16.0", 1, true))
        assert.is_truthy(message:find("depth range masks", 1, true))
        assert.is_truthy(message:find("tested: 15.6", 1, true))
        assert.is_truthy(message:find("Nothing was changed", 1, true))
    end)

    it("refuses an untested process version", function()
        local Guard, catalog, photo = setup({ processVersion = "11.0" })

        local message = errorOf(function() Guard.preflight(catalog, photo) end)

        assert.is_truthy(message:find("process version (11.0)", 1, true))
    end)

    it("refuses a photo that reports no process version", function()
        local Guard, catalog, photo = setup({ noProcessVersion = true })

        local message = errorOf(function() Guard.preflight(catalog, photo) end)

        assert.is_truthy(message:find("process version (nil)", 1, true))
    end)

    it("refuses when an existing component lost a pinned field to a rename", function()
        local renamed = linearComponent()
        renamed.FullY = nil
        renamed.FullYY = 0.2
        local Guard, catalog, photo = setup({ entries = { correction("A", { renamed }) } })

        local message = errorOf(function() Guard.preflight(catalog, photo) end)

        assert.is_truthy(message:find("15.6", 1, true))
        assert.is_truthy(message:find("missing FullY", 1, true))
        assert.is_truthy(message:find("unexpected field FullYY", 1, true))
    end)

    it("refuses when an existing entry has an unknown field", function()
        local entry = correction("A", { linearComponent() }, { CorrectionSomethingNew = 1 })
        local Guard, catalog, photo = setup({ entries = { entry } })

        local message = errorOf(function() Guard.preflight(catalog, photo) end)

        assert.is_truthy(message:find("unexpected field CorrectionSomethingNew", 1, true))
    end)

    it("accepts any Local adjustment slider on an existing entry", function()
        local entry = correction("A", { linearComponent() }, { LocalShadows2012 = 0.1, LocalTexture = 0.2 })
        local Guard, catalog, photo = setup({ entries = { entry } })

        assert.are.equal(1, #Guard.preflight(catalog, photo))
    end)

    it("accepts the local tone curve of every channel on an existing entry", function()
        local curves = {
            MainCurve = { "0,0", "64,30", "192,225", "255,255" },
            RedCurve = { "0,0", "255,255" },
            GreenCurve = { "0,0", "255,255" },
            BlueCurve = { "0,0", "255,255" },
        }
        local Guard, catalog, photo = setup({ entries = { correction("A", { linearComponent() }, curves) } })

        assert.are.equal(1, #Guard.preflight(catalog, photo))
    end)

    it("refuses a local tone curve that is not a table", function()
        local entry = correction("A", { linearComponent() }, { MainCurve = "0,0 255,255" })
        local Guard, catalog, photo = setup({ entries = { entry } })

        local message = errorOf(function() Guard.preflight(catalog, photo) end)

        assert.is_truthy(message:find("MainCurve must be a table", 1, true))
    end)

    it("refuses an existing component with an unknown mask type", function()
        local Guard, catalog, photo = setup({
            entries = { correction("A", { { What = "Mask/Teleport", MaskActive = true } }) },
        })

        local message = errorOf(function() Guard.preflight(catalog, photo) end)

        assert.is_truthy(message:find("unknown mask type Mask/Teleport", 1, true))
    end)

    it("treats an AI mask component as opaque", function()
        local ai = { What = "Mask/Image", MaskActive = true, SomethingOpaque = { 1, 2, 3 }, Whatever = "x" }
        local Guard, catalog, photo = setup({ entries = { correction("AI", { ai }) } })

        assert.are.equal(1, #Guard.preflight(catalog, photo))
    end)

    it("accepts existing brush and luminance range masks", function()
        local brush = {
            What = "Mask/Aggregate",
            MaskActive = true,
            Masks = {
                { What = "Mask/Paint", Dabs = { "d 0.1 0.2" }, Radius = 0.1, Flow = 1, CenterWeight = 0 },
            },
        }
        local range = {
            What = "Mask/RangeMask",
            MaskActive = true,
            CorrectionRangeMask = { Type = 2, Version = 3, SampleType = 0, LumRange = "0.1 0.2 0.3 0.4" },
        }
        local Guard, catalog, photo = setup({ entries = { correction("B", { brush }), correction("R", { range }) } })

        assert.are.equal(2, #Guard.preflight(catalog, photo))
    end)

    it("refuses an existing depth range mask", function()
        local range = {
            What = "Mask/RangeMask",
            CorrectionRangeMask = { Type = 3, DepthRange = "0 0 1 1" },
        }
        local Guard, catalog, photo = setup({ entries = { correction("D", { range }) } })

        local message = errorOf(function() Guard.preflight(catalog, photo) end)

        assert.is_truthy(message:find("unsupported range Type 3", 1, true))
    end)

    it("refuses an existing color range with two samples", function()
        local range = {
            What = "Mask/RangeMask",
            CorrectionRangeMask = { Type = 1, ColorAmount = 0.5, PointModels = { "a", "b" } },
        }
        local Guard, catalog, photo = setup({ entries = { correction("C", { range }) } })

        local message = errorOf(function() Guard.preflight(catalog, photo) end)

        assert.is_truthy(message:find("exactly one PointModels entry", 1, true))
    end)
end)

describe("GuardedMaskWrite.apply", function()
    local function applyAppend(Guard, catalog, photo, component, extra)
        local spec = {
            description = "Test write",
            build = appendGradient(component),
        }
        for key, value in pairs(extra or {}) do spec[key] = value end
        return Guard.apply(catalog, photo, spec)
    end

    it("writes the whole array, reads it back and returns the stored entries", function()
        local existing = correction("Old", { radialComponent({ MaskID = "OLDT1" }) }, { CorrectionID = "OLD" })
        local Guard, catalog, photo, state = setup({ entries = { existing } })

        local result = applyAppend(Guard, catalog, photo, linearComponent())

        assert.are.equal(1, #state.writes)
        assert.are.equal(2, #state.writes[1])
        assert.are.equal("OLD", state.writes[1][1].CorrectionID)
        assert.is_nil(state.writes[1][2].CorrectionID)
        assert.are.equal(2, #result.entries)
        assert.are.equal("C1", result.entries[2].CorrectionID)
        assert.are.equal("C1T1", result.entries[2].CorrectionMasks[1].MaskID)
        assert.are.equal(1, #result.previous)
        assert.are.equal(0, state.writesOutsideGate)
        assert.are.equal(0, state.readsOutsideGate)
    end)

    it("writes past an existing mask that holds a local tone curve and keeps the curve", function()
        local curved = correction("Old", { radialComponent({ MaskID = "OLDT1" }) }, {
            CorrectionID = "OLD",
            MainCurve = { "0,0", "64,30", "192,225", "255,255" },
            RedCurve = { "0,0", "128,170", "255,255" },
        })
        local Guard, catalog, photo, state = setup({ entries = { curved } })

        local result = applyAppend(Guard, catalog, photo, linearComponent())

        assert.are.equal(2, #result.entries)
        assert.are.same({ "0,0", "64,30", "192,225", "255,255" }, state.writes[1][1].MainCurve)
        assert.are.same({ "0,0", "128,170", "255,255" }, result.entries[1].RedCurve)
    end)

    it("writes into a photo that has no masks yet", function()
        local Guard, catalog, photo, state = setup()

        local result = applyAppend(Guard, catalog, photo, linearComponent())

        assert.are.equal(1, #state.writes[1])
        assert.are.equal(1, #result.entries)
    end)

    it("hands build a copy so a failed build leaves the previous list intact", function()
        local Guard, catalog, photo, state = setup({ entries = { correction("A", { linearComponent() }) } })

        local message = errorOf(function()
            Guard.apply(catalog, photo, {
                description = "x",
                build = function(entries)
                    entries[1].CorrectionName = "changed"
                    error("build failed", 0)
                end,
            })
        end)

        assert.are.equal("build failed", message)
        assert.are.equal(0, #state.writes)
        assert.are.equal("A", state.entries[1].CorrectionName)
    end)

    it("accepts values Lightroom normalizes to six decimals and fills derived fields", function()
        local Guard, catalog, photo = setup({
            transformWrite = function(stored)
                for _, entry in ipairs(stored) do
                    for _, component in ipairs(entry.CorrectionMasks) do
                        if component.FullY then component.FullY = math.floor(component.FullY * 1e6 + 0.5) / 1e6 end
                        component.MaskValue = 0.5
                    end
                end
                return stored
            end,
        })

        local result = applyAppend(Guard, catalog, photo, linearComponent({ FullY = 0.2000004 }))

        assert.are.equal(1, #result.entries)
    end)

    it("waits for a read-back that lags behind the write", function()
        local Guard, catalog, photo, state = setup({ lagReadsAfterWrite = 3 })

        applyAppend(Guard, catalog, photo, linearComponent())

        assert.is_true(state.sleeps >= 3)
        assert.are.equal(1, #state.writes)
    end)

    it("keeps 16.1 geometry and depth unavailable without the exact build and platform", function()
        local version = { major = 16, minor = 1, revision = 0 }
        local Guard, catalog, photo, state = setup({
            version = version, processVersion = "15.4", entries = { correction("Existing", { linearComponent() }) },
        })
        for _, depth in ipairs({ false, true }) do
            local capability = Guard.capability(version, { available = true }, depth)
            assert.is_false(capability.available)
            assert.are.equal("untested_version", capability.reason)
        end
        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)
        assert.is_truthy(message:find("Lightroom Classic 16.1", 1, true))
        assert.is_truthy(errorOf(Guard.requireDepthRangeVersion):find("depth range masks", 1, true))
        assert.are.equal("Existing", state.entries[1].CorrectionName)
        assert.are.equal(0, #state.writes)
    end)

    describe("16.1 macOS certification", function()
        local mac, win
        local version = { major = 16, minor = 1, revision = 0, build = 202612111216 }
        before_each(function()
            mac, win = _G.MAC_ENV, _G.WIN_ENV
            _G.MAC_ENV, _G.WIN_ENV = true, false
        end)
        after_each(function() _G.MAC_ENV, _G.WIN_ENV = mac, win end)

        it("refuses to rewrite unsupported AI and depth masks anywhere in the array", function()
            local person = { What = "Mask/Image", MaskSubType = 3, MaskSubCategoryID = 13 }
            local water = { What = "Mask/Image", MaskSubType = 0, MaskSubCategoryID = 50007 }
            local depth = { What = "Mask/RangeMask", MaskActive = true,
                CorrectionRangeMask = { Type = -1, DepthRange = "0 0 1 1" } }
            for _, components in ipairs({
                { water }, { { What = "Mask/Image" } }, { { What = "Mask/Image", MaskSubType = 1, MaskSubCategoryID = 22 } },
                { { What = "Mask/Image", MaskSubType = 3, MaskSubCategoryID = 10 } },
                { { What = "Mask/Image", MaskSubType = 0, MaskSubCategoryID = 50001 } },
                { { What = "Mask/Image", MaskSubType = 5 } },
                { { What = "Mask/Image", MaskSubType = 2, MaskSubCategoryID = 50006 } },
                { Store.brushComponent({}, { person }) }, { person, linearComponent() }, { depth },
            }) do
                local Guard, catalog, photo, state = setup({
                    version = version, entries = { correction("Existing", components) },
                })
                assert.matches("not verified", errorOf(function() Guard.preflight(catalog, photo, "batch_sky") end))
                local message = errorOf(function()
                    Guard.apply(catalog, photo, {
                        operation = "gradient",
                        build = function(entries)
                            entries[1].CorrectionMasks[2] = linearComponent()
                            return entries
                        end,
                    })
                end)
                assert.matches("not verified", message)
                assert.are.equal(0, #state.writes)
            end
        end)

        it("leaves existing opaque AI masks supported on 15.6 and 16.0", function()
            local person = { What = "Mask/Image", MaskSubType = 3, MaskSubCategoryID = 13 }
            for _, host in ipairs({ { major = 15, minor = 6 }, { major = 16, minor = 0 } }) do
                local Guard, catalog, photo = setup({
                    version = host, entries = { correction("Existing", { person }) },
                })
                assert.are.equal(1, #Guard.preflight(catalog, photo, "gradient"))
            end
        end)

        local function ai(subtype, category, digest)
            return { What = "Mask/Image", MaskSubType = subtype, MaskSubCategoryID = category,
                MaskDigest = digest, InputDigest = digest .. "-in", LocalInputDigest = digest .. "-local" }
        end

        it("keeps Subject, Background, People and combined skin corrections beside a new mask", function()
            local existing = {
                correction("Subject", { ai(1, nil, "subject") }),
                correction("Background", { ai(0, 22, "background") }),
                correction("Person", { ai(3, 13, "person") }),
                correction("Skin", { ai(3, 2, "face"), ai(3, 4, "body"), ai(3, 6, "lips"), ai(3, 9, "brows") }),
                correction("Named skin", { ai(0, 2, "face0"), ai(0, 4, "body0") }),
                correction("Sky", { ai(2, nil, "sky") }),
                correction("Landscape sky", { ai(0, 50006, "landscape") }),
            }
            for _, operation in ipairs({ "gradient", "brush", "people" }) do
                local Guard, catalog, photo, state = setup({ version = version, entries = existing })
                local component = operation == "brush" and Store.brushComponent() or linearComponent()
                applyAppend(Guard, catalog, photo, component, { operation = operation })
                assert.are.equal(#existing + 1, #state.entries)
                assert.are.equal("lips", state.entries[4].CorrectionMasks[3].MaskDigest)
                assert.are.equal("background-in", state.entries[2].CorrectionMasks[1].InputDigest)
                assert.are.equal(1, #state.writes)
            end
        end)

        it("rolls back when a carried AI mask loses or changes a digest", function()
            for _, change in ipairs({
                function(component) component.MaskDigest = nil end,
                function(component) component.InputDigest = "recomputed" end,
                function(component) component.LocalInputDigest = "recomputed" end,
                function(component) component.MaskSubCategoryID = 50007 end,
            }) do
                local Guard, catalog, photo, state = setup({
                    version = version,
                    entries = { correction("Background", { ai(0, 22, "background") }) },
                    transformWrite = function(stored, writeNumber)
                        if writeNumber == 1 then change(stored[1].CorrectionMasks[1]) end
                        return stored
                    end,
                })
                local message = errorOf(function()
                    applyAppend(Guard, catalog, photo, linearComponent(), { operation = "gradient" })
                end)
                assert.matches("changed after the write", message)
                assert.matches("previous masks were restored", message)
                assert.are.equal(1, #state.entries)
                assert.are.equal("background", state.entries[1].CorrectionMasks[1].MaskDigest)
                assert.are.equal("background-in", state.entries[1].CorrectionMasks[1].InputDigest)
            end
        end)

        it("rolls back when a carried Subject comes back with a category", function()
            local Guard, catalog, photo, state = setup({
                version = version,
                entries = { correction("Subject", { ai(1, nil, "subject") }) },
                transformWrite = function(stored, writeNumber)
                    if writeNumber == 1 then stored[1].CorrectionMasks[1].MaskSubCategoryID = 22 end
                    return stored
                end,
            })
            assert.matches("MaskSubCategoryID: changed after the write", errorOf(function()
                applyAppend(Guard, catalog, photo, linearComponent(), { operation = "gradient" })
            end))
            assert.are.equal(1, #state.entries)
            assert.is_nil(state.entries[1].CorrectionMasks[1].MaskSubCategoryID)
        end)

        it("refuses subtracted, inverted and mixed-kind AI corrections", function()
            local subtracted = ai(1, nil, "subject")
            subtracted.MaskBlendMode = 1
            local inverted = ai(2, nil, "sky")
            inverted.MaskInverted = true
            for _, components in ipairs({
                { subtracted }, { inverted },
                { ai(1, nil, "subject"), ai(2, nil, "sky") },
                { ai(2, nil, "sky"), ai(0, 50006, "landscape") },
                { ai(3, 2, "face"), ai(1, nil, "subject") },
            }) do
                local Guard, catalog, photo, state = setup({
                    version = version, entries = { correction("Existing", components) },
                })
                assert.matches("not verified", errorOf(function()
                    applyAppend(Guard, catalog, photo, linearComponent(), { operation = "gradient" })
                end))
                assert.are.equal(0, #state.writes)
            end
        end)

        it("refuses unverified AI kinds standing alone in their own correction", function()
            for _, component in ipairs({
                { What = "Mask/Image", MaskSubType = 1, MaskSubCategoryID = 22 },
                { What = "Mask/Image", MaskSubType = 0, MaskSubCategoryID = 50007 },
                { What = "Mask/Image", MaskSubType = 3, MaskSubCategoryID = 10 },
                { What = "Mask/Image", MaskSubType = 0, MaskSubCategoryID = 14 },
            }) do
                local Guard, catalog, photo = setup({ version = version, entries = { correction("AI", { component }) } })
                assert.matches("not verified", errorOf(function() Guard.preflight(catalog, photo, "gradient") end))
            end
        end)

        it("admits only a standalone Sky beside a Landscape Sky or Sky batch", function()
            for _, operation in ipairs({ "batch_sky", "landscape_sky" }) do
                local Guard, catalog, photo = setup({
                    version = version, entries = { correction("Subject", { ai(1, nil, "subject") }) },
                })
                assert.are.equal(1, #Guard.preflight(catalog, photo, "gradient"))
                assert.matches("not verified", errorOf(function() Guard.preflight(catalog, photo, operation) end))
                for _, sky in ipairs({ ai(2, nil, "sky"), ai(0, 50006, "landscape") }) do
                    Guard, catalog, photo = setup({ version = version, entries = { correction("Sky", { sky }) } })
                    assert.are.equal(1, #Guard.preflight(catalog, photo, operation))
                end
                Guard, catalog, photo = setup({
                    version = version, entries = { correction("Sky", { ai(2, nil, "sky"), ai(2, nil, "sky2") }) },
                })
                assert.matches("not verified", errorOf(function() Guard.preflight(catalog, photo, operation) end))
            end
        end)

        it("refuses to rewrite a carried AI mask that has not been computed", function()
            local function pendingPeople()
                return correction("People", { { What = "Mask/Image", MaskSubType = 3, MaskSubCategoryID = 13,
                    MaskID = "pending-person" } })
            end
            local Guard, catalog, photo, state = setup({ version = version, entries = { pendingPeople() } })
            assert.matches("not been computed", errorOf(function()
                applyAppend(Guard, catalog, photo, linearComponent(), { operation = "gradient" })
            end))
            assert.are.equal(0, #state.writes)

            -- A pending mask that Lightroom has not given an id yet is refused too.
            local unnamed = pendingPeople()
            unnamed.CorrectionMasks[1].MaskID = nil
            unnamed.CorrectionMasks[1].ErrorReason = 0
            Guard, catalog, photo, state = setup({ version = version, entries = { unnamed } })
            assert.matches("not been computed", errorOf(function()
                applyAppend(Guard, catalog, photo, linearComponent(), { operation = "gradient" })
            end))
            assert.are.equal(0, #state.writes)

            -- A cleanup that drops the pending mask still runs.
            Guard, catalog, photo, state = setup({ version = version, entries = { pendingPeople() } })
            Guard.apply(catalog, photo, { operation = "people", build = function() return {} end })
            assert.are.equal(1, #state.writes)

            -- A mask Lightroom failed to compute is not pending.
            local failed = pendingPeople()
            failed.CorrectionMasks[1].ErrorReason = 3
            Guard, catalog, photo, state = setup({ version = version, entries = { failed } })
            applyAppend(Guard, catalog, photo, linearComponent(), { operation = "gradient" })
            assert.are.equal(2, #state.entries)

            -- 15.6 and 16.0 keep their rules.
            Guard, catalog, photo, state = setup({ version = { major = 16, minor = 0 }, entries = { pendingPeople() } })
            applyAppend(Guard, catalog, photo, linearComponent())
            assert.are.equal(2, #state.entries)
        end)

        it("checks carried digests when it restores after Lightroom rejects the write", function()
            local Guard, catalog, photo = setup({
                version = version,
                entries = { correction("Background", { ai(0, 22, "background") }) },
                rejectWrite = function(attempt) return attempt == 1 end,
                transformWrite = function(stored, writeNumber)
                    if writeNumber == 1 then stored[1].CorrectionMasks[1].MaskDigest = nil end
                    return stored
                end,
            })
            local message = errorOf(function()
                applyAppend(Guard, catalog, photo, linearComponent(), { operation = "gradient" })
            end)
            assert.matches("could not be confirmed restored", message)
        end)

        local function appendPeople(entries)
            entries[#entries + 1] = correction("People", { { What = "Mask/Image", MaskSubType = 3,
                MaskSubCategoryID = 13 } })
            return entries
        end

        it("checks only the kind of a new component written without digests", function()
            local Guard, catalog, photo, state = setup({ version = version })
            Guard.apply(catalog, photo, { operation = "people", build = appendPeople })
            assert.are.equal(1, #state.writes)

            Guard, catalog, photo, state = setup({
                version = version,
                transformWrite = function(stored, writeNumber)
                    if writeNumber == 1 then stored[1].CorrectionMasks[1].MaskSubType = 0 end
                    return stored
                end,
            })
            assert.matches("MaskSubType: changed after the write",
                errorOf(function() Guard.apply(catalog, photo, { operation = "people", build = appendPeople }) end))
            assert.are.equal(0, #state.entries)
        end)

        it("checks carried digests when it confirms the restore", function()
            local Guard, catalog, photo = setup({
                version = version,
                entries = { correction("Background", { ai(0, 22, "background") }) },
                transformWrite = function(stored, writeNumber)
                    if writeNumber == 1 then stored[1].CorrectionMasks[1].MaskDigest = nil end
                    if writeNumber == 2 then stored[1].CorrectionMasks[1].InputDigest = "recomputed" end
                    return stored
                end,
            })
            local message = errorOf(function()
                applyAppend(Guard, catalog, photo, linearComponent(), { operation = "gradient" })
            end)
            assert.matches("could not be confirmed restored", message)
        end)

        it("leaves the digest check off on 15.6 and 16.0", function()
            for _, host in ipairs({ { major = 15, minor = 6 }, { major = 16, minor = 0 } }) do
                local Guard, catalog, photo, state = setup({
                    version = host,
                    entries = { correction("Subject", { ai(1, nil, "subject") }) },
                    transformWrite = function(stored)
                        stored[1].CorrectionMasks[1].MaskDigest = "other"
                        return stored
                    end,
                })
                applyAppend(Guard, catalog, photo, linearComponent())
                assert.are.equal(2, #state.entries)
            end
        end)

        it("preserves a standalone SDK Sky but refuses a component added to it", function()
            local sky = { What = "Mask/Image", MaskSubType = 2, MaskDigest = "sky" }
            local Guard, catalog, photo, state = setup({
                version = version, entries = { correction("Sky", { sky }) },
            })
            applyAppend(Guard, catalog, photo, linearComponent(), { operation = "gradient" })
            assert.are.equal("sky", state.entries[1].CorrectionMasks[1].MaskDigest)
            assert.matches("not verified", errorOf(function()
                Guard.apply(catalog, photo, {
                    operation = "brush",
                    build = function(entries)
                        entries[1].CorrectionMasks[2] = Store.brushComponent()
                        return entries
                    end,
                })
            end))
            assert.are.equal(1, #state.writes)
        end)

        it("advertises and accepts only the verified operations", function()
            local Guard, catalog, photo, state = setup({ version = version })
            local api = { available = true }
            local cap = Guard.capability(version, api)
            assert.is_true(cap.available)
            assert.are.same({ "batch_sky", "brush", "color", "gradient", "landscape_sky", "luminance", "people" },
                cap.verified_operations)
            for _, operation in ipairs(cap.verified_operations) do
                assert.are.same({}, Guard.preflight(catalog, photo, operation))
            end
            assert.is_false(Guard.capability(version, api, true).available)
            assert.is_false(Guard.capability(version, { available = false }).available)
            assert.matches("depth range masks", errorOf(Guard.requireDepthRangeVersion))
            assert.matches("not verified", errorOf(function() Guard.preflight(catalog, photo, "depth") end))
            assert.matches("not verified", errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end))
            assert.are.equal(0, #state.writes)
            Guard.apply(catalog, photo, { operation = "gradient", build = appendGradient(linearComponent()) })
            assert.are.equal(1, #state.writes)
        end)

        it("refuses other revisions, builds, Windows and unknown hosts", function()
            local function refused(host)
                local Guard, catalog, photo = setup({ version = host })
                assert.is_false(Guard.capability(host, { available = true }).available)
                assert.matches("not a version", errorOf(function() Guard.preflight(catalog, photo, "gradient") end))
            end
            refused({ major = 16, minor = 1, revision = 1, build = version.build })
            refused({ major = 16, minor = 1, revision = 0, build = version.build + 1 })
            _G.MAC_ENV, _G.WIN_ENV = false, true
            refused(version)
            _G.MAC_ENV, _G.WIN_ENV = nil, nil
            refused(version)
        end)

        it("still checks process version and existing mask schema before writing", function()
            for _, opts in ipairs({
                { version = version, processVersion = "11.0" },
                { version = version, entries = { correction("Odd", { { What = "Mask/Mystery" } }) } },
            }) do
                local Guard, catalog, photo, state = setup(opts)
                assert.has_error(function() Guard.preflight(catalog, photo, "gradient") end)
                assert.are.equal(0, #state.writes)
            end
        end)
    end)

    it("allows 16.0.1 geometry without admitting depth or another process version", function()
        local version = { major = 16, minor = 0, revision = 1 }
        local Guard, catalog, photo, state = setup({ version = version })

        applyAppend(Guard, catalog, photo, linearComponent())

        assert.are.equal(1, #state.writes)
        assert.is_false(Guard.capability(version, { available = true }, true).available)
        assert.is_truthy(errorOf(Guard.requireDepthRangeVersion):find("depth range masks", 1, true))

        Guard, catalog, photo, state = setup({ version = version, processVersion = "15.5" })
        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)
        assert.is_truthy(message:find("process version (15.5)", 1, true))
        assert.are.equal(0, #state.writes)
    end)

    it("refuses a new component with a string where a number belongs, writing nothing", function()
        local Guard, catalog, photo, state = setup()

        local message = errorOf(function()
            applyAppend(Guard, catalog, photo, linearComponent({ FullY = "0.2" }))
        end)

        assert.is_truthy(message:find("FullY must be a number", 1, true))
        assert.are.equal(0, #state.writes)
    end)

    it("refuses a boolean where a number belongs and a NaN", function()
        local Guard, catalog, photo, state = setup()

        local booleanMessage = errorOf(function()
            applyAppend(Guard, catalog, photo, linearComponent({ ZeroX = true }))
        end)
        local nanMessage = errorOf(function()
            applyAppend(Guard, catalog, photo, linearComponent({ ZeroX = 0 / 0 }))
        end)

        assert.is_truthy(booleanMessage:find("ZeroX must be a number", 1, true))
        assert.is_truthy(nanMessage:find("ZeroX must be a number", 1, true))
        assert.are.equal(0, #state.writes)
    end)

    it("refuses a component missing a defining field", function()
        local Guard, catalog, photo, state = setup()
        local component = linearComponent()
        component.FullY = nil

        local message = errorOf(function() applyAppend(Guard, catalog, photo, component) end)

        assert.is_truthy(message:find("missing FullY", 1, true))
        assert.are.equal(0, #state.writes)
    end)

    it("refuses a component with an unknown or absent type", function()
        local Guard, catalog, photo, state = setup()
        local absent = linearComponent()
        absent.What = nil

        local unknown = errorOf(function()
            applyAppend(Guard, catalog, photo, linearComponent({ What = "Mask/Nope" }))
        end)
        local missing = errorOf(function() applyAppend(Guard, catalog, photo, absent) end)

        assert.is_truthy(unknown:find("unknown mask type Mask/Nope", 1, true))
        assert.is_truthy(missing:find("unknown mask type nil", 1, true))
        assert.are.equal(0, #state.writes)
    end)

    it("refuses a color range with two samples and one with an unsupported type", function()
        local Guard, catalog, photo, state = setup()
        local function range(rangeTable)
            return { What = "Mask/RangeMask", MaskActive = true, CorrectionRangeMask = rangeTable }
        end

        local two = errorOf(function()
            applyAppend(Guard, catalog, photo, range({ Type = 1, ColorAmount = 0.4, PointModels = { "a", "b" } }))
        end)
        local depth = errorOf(function()
            applyAppend(Guard, catalog, photo, range({ Type = 3, DepthRange = "0 0 1 1" }))
        end)

        assert.is_truthy(two:find("exactly one PointModels entry", 1, true))
        assert.is_truthy(depth:find("unsupported range Type 3", 1, true))
        assert.are.equal(0, #state.writes)
    end)

    it("rolls back when Lightroom silently drops the component", function()
        local Guard, catalog, photo, state = setup({
            entries = { correction("Old", { linearComponent({ MaskID = "OLDT1" }) }, { CorrectionID = "OLD" }) },
            transformWrite = function(stored, writeNumber)
                if writeNumber == 1 then stored[2].CorrectionMasks = {} end
                return stored
            end,
        })

        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)

        assert.is_truthy(message:find("previous masks were restored", 1, true))
        assert.is_truthy(message:find("count changed from 1 to 0", 1, true))
        assert.are.equal(2, #state.writes)
        assert.are.equal(1, #state.writes[2])
        assert.are.equal("OLD", state.writes[2][1].CorrectionID)
        assert.are.equal(1, #state.entries)
    end)

    it("rolls back when Lightroom reads back different geometry", function()
        local Guard, catalog, photo, state = setup({
            transformWrite = function(stored, writeNumber)
                if writeNumber == 1 then stored[1].CorrectionMasks[1].FullY = 0.9 end
                return stored
            end,
        })

        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)

        assert.is_truthy(message:find("FullY: wrote 0.2, read back 0.9", 1, true))
        assert.are.same({}, state.writes[2])
        assert.are.equal(0, #state.entries)
    end)

    it("rolls back when an untouched existing mask changes under the write", function()
        local Guard, catalog, photo, state = setup({
            entries = { correction("Old", { radialComponent({ MaskID = "OLDT1" }) }, { CorrectionID = "OLD" }) },
            transformWrite = function(stored, writeNumber)
                if writeNumber == 1 then stored[1].CorrectionMasks[1].Feather = 0 end
                return stored
            end,
        })

        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)

        assert.is_truthy(message:find("Feather: wrote 50, read back 0", 1, true))
        assert.are.equal(2, #state.writes)
    end)

    it("rolls back when the entry count changes", function()
        local Guard, catalog, photo, state = setup({
            transformWrite = function(stored, writeNumber)
                if writeNumber == 1 then return {} end
                return stored
            end,
        })

        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)

        assert.is_truthy(message:find("mask count changed: wrote 1, read back 0", 1, true))
        assert.are.equal(2, #state.writes)
    end)

    local function copiedMaskEntries()
        return {
            correction("Copy", { linearComponent({ MaskID = "COPYT1", MaskInverted = true }) }, {
                CorrectionID = "COPY",
                LocalGlow = 0,
                LocalHue = 0,
                LocalSaturation = 0,
            }),
        }
    end

    local function dropZeroLocalAdjustments(stored)
        for _, entry in ipairs(stored) do
            for name, value in pairs(entry) do
                if name:sub(1, 5) == "Local" and value == 0 then entry[name] = nil end
            end
        end
        return stored
    end

    it("keeps a write whose untouched copy loses its zero local adjustments", function()
        local Guard, catalog, photo, state = setup({
            entries = copiedMaskEntries(),
            transformWrite = dropZeroLocalAdjustments,
        })

        local result = applyAppend(Guard, catalog, photo, linearComponent())

        assert.are.equal(1, #state.writes)
        assert.are.equal(2, #result.entries)
        assert.are.equal(0, result.previous[1].LocalGlow)
        assert.is_nil(result.entries[1].LocalGlow)
    end)

    it("rolls back a real mismatch and confirms the restore despite omitted zero defaults", function()
        local Guard, catalog, photo, state = setup({
            entries = copiedMaskEntries(),
            transformWrite = function(stored, writeNumber)
                if writeNumber == 1 then stored[2].CorrectionMasks[1].FullY = 0.9 end
                return dropZeroLocalAdjustments(stored)
            end,
        })

        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)

        assert.is_truthy(message:find("previous masks were restored", 1, true))
        assert.is_nil(message:find("could not be confirmed restored", 1, true))
        assert.is_truthy(message:find("FullY: wrote 0.2, read back 0.9", 1, true))
        assert.are.equal(2, #state.writes)
        assert.are.equal(0, state.writes[2][1].LocalGlow)
    end)

    it("rolls back when a non-zero local adjustment of an existing mask is dropped", function()
        local entries = copiedMaskEntries()
        entries[1].LocalGlow = 12
        local Guard, catalog, photo, state = setup({
            entries = entries,
            transformWrite = function(stored, writeNumber)
                if writeNumber == 1 then stored[1].LocalGlow = nil end
                return stored
            end,
        })

        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)

        assert.is_truthy(message:find("LocalGlow: wrote 12, read back nil", 1, true))
        assert.are.equal(2, #state.writes)
        assert.are.equal(12, state.writes[2][1].LocalGlow)
    end)

    it("reports when the rollback itself is not confirmed", function()
        local Guard, catalog, photo = setup({
            entries = { correction("Old", { linearComponent({ MaskID = "OLDT1" }) }, { CorrectionID = "OLD" }) },
            transformWrite = function(stored)
                stored[1].CorrectionMasks = {}
                return stored
            end,
        })

        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)

        assert.is_truthy(message:find("could not be confirmed restored", 1, true))
    end)

    it("attempts a restore when the write call itself throws", function()
        local Guard, catalog, photo, state = setup({
            rejectWrite = function(writeNumber) return writeNumber == 1 end,
        })

        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)

        assert.is_truthy(message:find("Lightroom rejected the write", 1, true))
        assert.are.equal(1, #state.writes)
        assert.are.same({}, state.writes[1])
    end)

    it("rolls back when the cross-check reports a problem", function()
        local Guard, catalog, photo, state = setup()

        local message = errorOf(function()
            applyAppend(Guard, catalog, photo, linearComponent(), {
                crossCheck = function() return "mask list does not show the tool" end,
            })
        end)

        assert.is_truthy(message:find("mask list does not show the tool", 1, true))
        assert.are.equal(2, #state.writes)
        assert.are.same({}, state.writes[2])
    end)

    it("rolls back when the cross-check throws", function()
        local Guard, catalog, photo, state = setup()

        local message = errorOf(function()
            applyAppend(Guard, catalog, photo, linearComponent(), {
                crossCheck = function() error("getAllMasks failed", 0) end,
            })
        end)

        assert.is_truthy(message:find("getAllMasks failed", 1, true))
        assert.are.equal(2, #state.writes)
    end)

    it("hands the cross-check the stored entries", function()
        local Guard, catalog, photo = setup()
        local seen

        applyAppend(Guard, catalog, photo, linearComponent(), {
            crossCheck = function(entries) seen = entries end,
        })

        assert.are.equal("C1", seen[1].CorrectionID)
    end)

    it("leaves an AI mask entry verbatim in the written array and ignores its internals on read-back", function()
        local ai = { What = "Mask/Image", MaskActive = true, MaskID = "AIT1", Payload = "abc" }
        local Guard, catalog, photo, state = setup({
            entries = { correction("AI", { ai }, { CorrectionID = "AI1" }) },
            transformWrite = function(stored)
                stored[1].CorrectionMasks[1].Payload = "recomputed"
                return stored
            end,
        })

        applyAppend(Guard, catalog, photo, linearComponent())

        assert.are.equal("abc", state.writes[1][1].CorrectionMasks[1].Payload)
        assert.are.equal(1, #state.writes)
    end)

    it("rolls back when an AI mask component changes type", function()
        local ai = { What = "Mask/Image", MaskActive = true, MaskID = "AIT1" }
        local Guard, catalog, photo, state = setup({
            entries = { correction("AI", { ai }, { CorrectionID = "AI1" }) },
            transformWrite = function(stored, writeNumber)
                if writeNumber == 1 then stored[1].CorrectionMasks[1].What = "Mask/Gradient" end
                return stored
            end,
        })

        local message = errorOf(function() applyAppend(Guard, catalog, photo, linearComponent()) end)

        assert.is_truthy(message:find("mask type changed", 1, true))
        assert.are.equal(2, #state.writes)
    end)
end)

describe("GuardedMaskWrite.compareEntries", function()
    local Guard = setup()

    local function oneEntry(component, overrides)
        return { correction("A", { component }, overrides) }
    end

    it("accepts numbers within 1e-5 and rejects 1e-4", function()
        local expected = oneEntry(linearComponent({ FullY = 0.2 }))

        assert.are.same({}, Guard.compareEntries(expected, oneEntry(linearComponent({ FullY = 0.200009 }))))
        assert.are_not.same({}, Guard.compareEntries(expected, oneEntry(linearComponent({ FullY = 0.2001 }))))
    end)

    it("ignores derived fields", function()
        local expected = oneEntry(radialComponent())
        local actual = oneEntry(radialComponent({ Flipped = true, MaskID = "x", MaskValue = 0 }), {
            CorrectionID = "Z",
            CorrectionReferenceX = 0.9,
            LocalCurveRefineSaturation = 100,
        })

        assert.are.same({}, Guard.compareEntries(expected, actual))
    end)

    it("catches a changed local slider and a changed name", function()
        local expected = oneEntry(linearComponent())

        local slider = Guard.compareEntries(expected, oneEntry(linearComponent(), { LocalExposure2012 = 0 }))
        local name = Guard.compareEntries(expected, oneEntry(linearComponent(), { CorrectionName = "B" }))

        assert.are.equal(1, #slider)
        assert.are.equal(1, #name)
    end)

    local LOCAL_SLIDER_FIELDS = {
        "LocalExposure2012", "LocalContrast2012", "LocalHighlights2012", "LocalShadows2012",
        "LocalWhites2012", "LocalBlacks2012", "LocalTexture", "LocalClarity2012", "LocalDehaze",
        "LocalTemperature", "LocalTint", "LocalSaturation", "LocalSharpness", "LocalLuminanceNoise",
        "LocalMoire", "LocalDefringe",
    }

    local function fieldsAt(value, extra)
        local fields = {}
        for _, name in ipairs(LOCAL_SLIDER_FIELDS) do fields[name] = value end
        for name, item in pairs(extra or {}) do fields[name] = item end
        return fields
    end

    local function entryWithout(overrides, omitted)
        local entry = correction("A", { linearComponent() }, overrides)
        for _, name in ipairs(omitted) do entry[name] = nil end
        return { entry }
    end

    it("treats a zero local adjustment that Lightroom omits as equal", function()
        local expected = oneEntry(linearComponent(), { LocalGlow = 0 })
        local actual = entryWithout({}, { "LocalGlow" })

        assert.are.same({}, Guard.compareEntries(expected, actual))
    end)

    it("treats each of the 16 local sliders at zero as equal when omitted", function()
        local expected = oneEntry(linearComponent(), fieldsAt(0, { LocalGlow = 0 }))

        assert.are.same({}, Guard.compareEntries(expected, entryWithout({}, LOCAL_SLIDER_FIELDS)))
        for _, name in ipairs(LOCAL_SLIDER_FIELDS) do
            assert.are.same({}, Guard.compareEntries(expected, entryWithout(fieldsAt(0, { LocalGlow = 0 }), { name })))
        end
    end)

    it("rejects each of the 16 local sliders at a non-zero value when omitted", function()
        local expected = oneEntry(linearComponent(), fieldsAt(0.25))

        for _, name in ipairs(LOCAL_SLIDER_FIELDS) do
            local problems = Guard.compareEntries(expected, entryWithout(fieldsAt(0.25), { name }))

            assert.are.equal(1, #problems)
            assert.is_truthy(problems[1]:find(name .. ": wrote 0.25, read back nil", 1, true))
        end
    end)

    it("rejects a non-zero local adjustment that reads back missing or different", function()
        local expected = oneEntry(linearComponent(), { LocalGlow = 12 })

        local omitted = Guard.compareEntries(expected, entryWithout({}, { "LocalGlow" }))
        local changed = Guard.compareEntries(expected, oneEntry(linearComponent(), { LocalGlow = 0 }))

        assert.are.equal(1, #omitted)
        assert.is_truthy(omitted[1]:find("LocalGlow: wrote 12, read back nil", 1, true))
        assert.are.equal(1, #changed)
    end)

    it("still rejects an omitted zero outside the local adjustments", function()
        local expected = oneEntry(linearComponent(), { CorrectionAmount = 0 })
        local actual = entryWithout({}, { "CorrectionAmount" })

        assert.are.equal(1, #Guard.compareEntries(expected, actual))
    end)

    it("treats a false boolean that Lightroom omits as equal", function()
        local actualComponent = linearComponent()
        actualComponent.MaskInverted = nil

        assert.are.same({}, Guard.compareEntries(oneEntry(linearComponent()), oneEntry(actualComponent)))
    end)

    it("compares number lists as numbers and plain strings exactly", function()
        local range = function(lum, name)
            return {
                What = "Mask/RangeMask",
                MaskName = name,
                CorrectionRangeMask = { Type = 2, LumRange = lum },
            }
        end

        assert.are.same({}, Guard.compareEntries(oneEntry(range("0.3 0.4 0.5 0.6", "Lum 1")),
            oneEntry(range("0.300000 0.400000 0.500000 0.600000", "Lum 1"))))
        assert.are_not.same({}, Guard.compareEntries(oneEntry(range("0.3 0.4 0.5 0.6", "Lum 1")),
            oneEntry(range("0.3 0.4 0.5 0.7", "Lum 1"))))
        assert.are_not.same({}, Guard.compareEntries(oneEntry(range("0.3 0.4 0.5 0.6", "Lum 1")),
            oneEntry(range("0.3 0.4 0.5 0.6", "Lum 2"))))
    end)

    it("compares dab positions and tolerates a dropped third value", function()
        local brush = function(dabs)
            return {
                What = "Mask/Aggregate",
                Masks = { { What = "Mask/Paint", Dabs = dabs, Radius = 0.1, Flow = 1, CenterWeight = 0 } },
            }
        end

        assert.are.same({}, Guard.compareEntries(oneEntry(brush({ "d 0.1 0.2 0.5" })),
            oneEntry(brush({ "d 0.100000 0.200000" }))))
        assert.are_not.same({}, Guard.compareEntries(oneEntry(brush({ "d 0.1 0.2" })), oneEntry(brush({ "d 0.1 0.3" }))))
        assert.are_not.same({}, Guard.compareEntries(oneEntry(brush({ "d 0.1 0.2" })),
            oneEntry(brush({ "d 0.1 0.2", "d 0.3 0.3" }))))
    end)

    it("ignores a flow token one side lacks but compares it when both have it", function()
        local brush = function(dabs)
            return {
                What = "Mask/Aggregate",
                Masks = { { What = "Mask/Paint", Dabs = dabs, Radius = 0.1, Flow = 0.3, CenterWeight = 0 } },
            }
        end

        assert.are.same({}, Guard.compareEntries(oneEntry(brush({ "f 0.3000", "d 0.1 0.2" })),
            oneEntry(brush({ "d 0.100000 0.200000" }))))
        assert.are.same({}, Guard.compareEntries(oneEntry(brush({ "d 0.1 0.2" })),
            oneEntry(brush({ "f 0.3000", "d 0.100000 0.200000" }))))
        assert.are.same({}, Guard.compareEntries(oneEntry(brush({ "f 0.3000", "d 0.1 0.2" })),
            oneEntry(brush({ "f 0.299998", "d 0.100000 0.200000" }))))
        assert.are_not.same({}, Guard.compareEntries(oneEntry(brush({ "f 0.3000", "d 0.1 0.2" })),
            oneEntry(brush({ "f 0.5000", "d 0.100000 0.200000" }))))
        assert.are_not.same({}, Guard.compareEntries(oneEntry(brush({ "f 0.3000", "d 0.1 0.2" })),
            oneEntry(brush({ "f 0.3000", "d 0.1 0.3" }))))
    end)

    it("treats a center weight token like a flow token and compares it when both sides have it", function()
        local brush = function(dabs)
            return {
                What = "Mask/Aggregate",
                Masks = { { What = "Mask/Paint", Dabs = dabs, Radius = 0.1, Flow = 1, CenterWeight = 0.4194 } },
            }
        end

        assert.are.same({}, Guard.compareEntries(oneEntry(brush({ "h 0.4194", "d 0.1 0.2" })),
            oneEntry(brush({ "d 0.100000 0.200000" }))))
        assert.are.same({}, Guard.compareEntries(oneEntry(brush({ "d 0.1 0.2" })),
            oneEntry(brush({ "h 0.4194", "d 0.100000 0.200000" }))))
        assert.are_not.same({}, Guard.compareEntries(oneEntry(brush({ "h 0.4194", "d 0.1 0.2" })),
            oneEntry(brush({ "h 0.1621", "d 0.100000 0.200000" }))))
    end)

    it("compares the value of a paint but ignores the derived value of other components", function()
        local brush = function(value)
            return {
                What = "Mask/Aggregate",
                Masks = { { What = "Mask/Paint", MaskValue = value, Dabs = { "d 0.1 0.2" }, Radius = 0.1, Flow = 1,
                    CenterWeight = 0 } },
            }
        end

        assert.are.same({}, Guard.compareEntries(oneEntry(brush(0.3)), oneEntry(brush(0.300001))))
        local mismatches = Guard.compareEntries(oneEntry(brush(0.3)), oneEntry(brush(1)))
        assert.are.equal(1, #mismatches)
        assert.is_truthy(mismatches[1]:find("MaskValue: wrote 0.3, read back 1", 1, true))
        assert.are_not.same({}, Guard.compareEntries(oneEntry(brush(0)), oneEntry(brush(1))))

        local gradient = linearComponent({ MaskValue = 1 })
        local readBack = linearComponent({ MaskValue = 0.5 })
        assert.are.same({}, Guard.compareEntries(oneEntry(gradient), oneEntry(readBack)))
    end)

    it("reports a lost table", function()
        local actual = oneEntry(linearComponent())
        actual[1].CorrectionMasks = nil

        local problems = Guard.compareEntries(oneEntry(linearComponent()), actual)

        assert.are.same({ "masks[1].CorrectionMasks: lost after the write" }, problems)
    end)
end)

describe("GuardedMaskWrite lookups", function()
    local Guard = setup()
    local entries = {
        correction("A", { linearComponent({ MaskID = "T1" }), radialComponent({ MaskID = "T2" }) }, { CorrectionID = "C1" }),
        correction("B", { linearComponent({ MaskID = "T3" }) }, { CorrectionID = "C2" }),
    }

    it("finds a correction by mask id", function()
        local index, entry = Guard.findCorrection(entries, "C2")

        assert.are.equal(2, index)
        assert.are.equal("B", entry.CorrectionName)
        assert.is_nil(Guard.findCorrection(entries, "C9"))
    end)

    it("finds a component by tool id and reports where it is", function()
        local entryIndex, componentIndex, component = Guard.findComponent(entries, "T2")

        assert.are.equal(1, entryIndex)
        assert.are.equal(2, componentIndex)
        assert.are.equal("Mask/CircularGradient", component.What)
        assert.is_nil(Guard.findComponent(entries, "T9"))
    end)

    it("builds a new correction with the fields Lightroom needs", function()
        local entry = Guard.newCorrection("Sky", { linearComponent() })

        assert.are.equal("Correction", entry.What)
        assert.are.equal("Sky", entry.CorrectionName)
        assert.is_true(entry.CorrectionActive)
        assert.are.equal(1, entry.CorrectionAmount)
    end)
end)
