local helper = require 'spec_helper'

local function fakePreset(name, opts)
    opts = opts or {}
    return {
        getName = function() return name end,
        getUuid = function() return opts.uuid or ("uuid-" .. name) end,
        getFile = function() return opts.file end,
        getSetting = function() return opts.settings or {} end,
    }
end

local AI_MASK_SETTINGS = {
    Exposure2012 = 1.0,
    MaskGroupBasedCorrections = {
        { CorrectionMasks = { { What = "Mask/Image", MaskSubType = 1 } } },
    },
}

local function aiTarget(meta)
    meta.developSettings = { MaskGroupBasedCorrections = {
        { CorrectionMasks = { { What = "Mask/Image", MaskDigest = "saved" } } },
    } }
    return helper.fakePhoto(meta)
end

local function fakeFolder(name, presets)
    return {
        getName = function() return name end,
        getDevelopPresets = function() return presets end,
    }
end

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog({ photos = opts.photos or {} })
    local pluginPresets = opts.pluginPresets or {}
    local files = opts.files or {}
    local copies = {}
    local function leafName(path)
        return path:match("([^/\\]+)$") or path
    end
    local function extension(path)
        return leafName(path):match("%.([^%.]+)$") or ""
    end
    _G._PLUGIN = opts.plugin or { id = "com.lightroom.mcp" }
    helper.installImport({
        LrApplication = {
            activeCatalog = function() return catalog end,
            versionTable = function() return opts.runtime or { major = 15, minor = 6 } end,
            developPresetFolders = function() return opts.folders or {} end,
            getDevelopPresetsForPlugin = function() return pluginPresets end,
            addDevelopPresetForPlugin = function(_, name, settings)
                local preset = fakePreset(name, {
                    uuid = "plugin-" .. tostring(#pluginPresets + 1),
                    file = "/plugin/" .. name .. ".xmp",
                    settings = settings,
                })
                table.insert(pluginPresets, preset)
                files[preset:getFile()] = "file"
                return preset
            end,
        },
        LrFileUtils = {
            exists = function(path) return files[path] or false end,
            createAllDirectories = function(path) files[path] = "directory" return true end,
            copy = function(source, destination)
                if files[source] ~= "file" or files[destination] then return false, "copy refused" end
                files[destination] = "file"
                table.insert(copies, { source = source, destination = destination })
                return true
            end,
        },
        LrPathUtils = {
            leafName = leafName,
            extension = extension,
            child = function(parent, child) return parent .. "/" .. child end,
        },
        LrApplicationView = opts.applicationView or {
            getCurrentModuleName = function() return "library" end,
            switchToModule = function() end,
        },
        LrDate = opts.date or { currentTime = function() return 0 end },
        LrDevelopController = opts.developController or {},
        LrSelection = opts.selection or { selectNone = function() end },
        LrStringUtils = opts.stringUtils or { lower = string.lower },
        LrTasks = opts.tasks or { sleep = function() end, pcall = pcall },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.GuardedMaskWrite = opts.guardedMaskWrite or { preflight = function() end }
    package.loaded.HandlerDevelop = nil
    package.loaded.DevelopSession = nil
    package.loaded.CatalogWrite = nil
    return catalog, require 'HandlerDevelop', {
        pluginPresets = pluginPresets,
        files = files,
        copies = copies,
    }
end

describe("HandlerDevelop.listDevelopPresets", function()
    it("returns flat list with name + folder", function()
        local folders = {
            fakeFolder("User Presets", { fakePreset("Vibrant"), fakePreset("Moody") }),
            fakeFolder("Adobe Color", { fakePreset("Standard") }),
        }
        local _, Handler = setup({ folders = folders })

        local r = Handler.listDevelopPresets({})

        assert.is_true(r.success)
        assert.are.equal(3, r.count)
        assert.are.equal(3, #r.presets)
        assert.are.equal("Vibrant", r.presets[1].name)
        assert.are.equal("User Presets", r.presets[1].folder)
        assert.are.equal("Standard", r.presets[3].name)
        assert.are.equal("Adobe Color", r.presets[3].folder)
    end)

    it("returns empty list when no folders", function()
        local _, Handler = setup({ folders = {} })
        local r = Handler.listDevelopPresets({})
        assert.are.equal(0, r.count)
        assert.are.same({}, r.presets)
    end)

    it("includes UUID, scope, and plugin-managed checkpoints", function()
        local visible = fakePreset("Visible", { uuid = "visible-1", file = "/user/Visible.xmp" })
        local checkpoint = fakePreset("Look-v2", { uuid = "plugin-1", file = "/plugin/Look-v2.xmp" })
        local _, Handler = setup({
            folders = { fakeFolder("User Presets", { visible }) },
            pluginPresets = { checkpoint },
        })

        local r = Handler.listDevelopPresets({})

        assert.are.equal(2, r.count)
        assert.are.equal("lightroom", r.presets[1].scope)
        assert.are.equal("visible-1", r.presets[1].uuid)
        assert.are.equal("plugin", r.presets[2].scope)
        assert.are.equal("Plugin Develop Presets", r.presets[2].folder)
        assert.are.same({ name = "Visible", folder = "User Presets", scope = "lightroom", uuid = "visible-1" }, r.presets[1])
        assert.is_false(r.has_more)
    end)

    it("pages 250 presets across folders with a default limit of 100", function()
        local first, second = {}, {}
        for i = 1, 125 do
            first[i] = fakePreset("First " .. i)
            second[i] = fakePreset("Second " .. i)
        end
        local _, Handler = setup({ folders = { fakeFolder("A", first), fakeFolder("B", second) } })
        local a = Handler.listDevelopPresets({})
        local b = Handler.listDevelopPresets({ offset = 100 })
        local c = Handler.listDevelopPresets({ offset = 200 })
        assert.are.equal(250, a.count)
        assert.are.equal(100, #a.presets)
        assert.is_true(a.has_more)
        assert.are.equal("First 101", b.presets[1].name)
        assert.are.equal("Second 76", c.presets[1].name)
        assert.are.equal(50, #c.presets)
        assert.are.equal(250, c.count)
        assert.is_false(c.has_more)
        local past = Handler.listDevelopPresets({ offset = 300 })
        assert.are.equal(250, past.count)
        assert.are.same({}, past.presets)
        assert.is_false(past.has_more)
    end)

    it("filters names literally ignoring case and folders exactly before paging", function()
        local _, Handler = setup({ folders = {
            fakeFolder("User Presets", { fakePreset("Vibrant"), fakePreset("Moody"), fakePreset("Vivid Skies") }),
            fakeFolder("Adobe Color", { fakePreset("Vivid Color"), fakePreset("100%") }),
        }, pluginPresets = { fakePreset("Checkpoint") } })
        local names = Handler.listDevelopPresets({ query = "vI" })
        assert.are.equal(3, names.count)
        local filtered = Handler.listDevelopPresets({ query = "VI", folder = "User Presets", offset = 1, limit = 1 })
        assert.are.equal(2, filtered.count)
        assert.are.equal("Vivid Skies", filtered.presets[1].name)
        assert.is_false(filtered.has_more)
        assert.are.equal(2, Handler.listDevelopPresets({ folder = "Adobe Color" }).count)
        assert.are.equal(1, Handler.listDevelopPresets({ folder = "Plugin Develop Presets" }).count)
        assert.are.equal(1, Handler.listDevelopPresets({ query = "%" }).count)
        for _, args in ipairs({ { query = "absent" }, { folder = "Adobe" }, { folder = "adobe color" } }) do
            local none = Handler.listDevelopPresets(args)
            assert.are.equal(0, none.count)
            assert.are.same({}, none.presets)
            assert.is_false(none.has_more)
        end
    end)

    it("supports count-only and floors paging values", function()
        local _, Handler = setup({ folders = { fakeFolder("A", { fakePreset("One"), fakePreset("Two") }) } })
        local count = Handler.listDevelopPresets({ limit = 0 })
        assert.are.equal(2, count.count)
        assert.are.same({}, count.presets)
        assert.is_true(count.has_more)
        local page = Handler.listDevelopPresets({ limit = 1.9, offset = 1.9 })
        assert.are.equal(1, #page.presets)
        assert.are.equal("Two", page.presets[1].name)
        assert.is_false(page.has_more)
    end)

    it("uses Lightroom case folding for non-ASCII preset names", function()
        local function lower(value)
            return (value:gsub("É", "é")):lower()
        end
        local _, Handler = setup({
            folders = { fakeFolder("A", { fakePreset("Éclat") }) },
            stringUtils = { lower = lower },
        })
        assert.are.equal(1, Handler.listDevelopPresets({ query = "éCLAT" }).count)
    end)
end)

describe("HandlerDevelop.getDevelopPreset", function()
    it("returns exact preset settings", function()
        local preset = fakePreset("John Warm", {
            uuid = "warm-1",
            file = "/user/John Warm.xmp",
            settings = { Exposure2012 = 0.25, ToneCurvePV2012 = { 0, 0, 255, 255 } },
        })
        local _, Handler = setup({ folders = { fakeFolder("John", { preset }) } })

        local r = Handler.getDevelopPreset({ preset_uuid = "warm-1" })

        assert.is_true(r.success)
        assert.are.equal("John Warm", r.name)
        assert.are.equal("warm-1", r.uuid)
        assert.are.equal("/user/John Warm.xmp", r.file)
        assert.are.equal(2, r.setting_count)
        assert.are.same({ 0, 0, 255, 255 }, r.settings.ToneCurvePV2012)
    end)

    it("rejects ambiguous names", function()
        local folders = {
            fakeFolder("A", { fakePreset("Same", { uuid = "same-a" }) }),
            fakeFolder("B", { fakePreset("Same", { uuid = "same-b" }) }),
        }
        local _, Handler = setup({ folders = folders })

        assert.has_error(function()
            Handler.getDevelopPreset({ preset_name = "Same" })
        end, "Preset selector is ambiguous; provide preset_uuid or preset_folder")
    end)

    it("accepts a name that resolves to one aliased preset", function()
        local shared = fakePreset("Portrait", {
            uuid = "portrait-1",
            settings = { Contrast2012 = 8 },
        })
        local folders = {
            fakeFolder("Favorites", { shared }),
            fakeFolder("John", { shared }),
        }
        local _, Handler = setup({ folders = folders })

        local r = Handler.getDevelopPreset({ preset_name = "Portrait" })

        assert.is_true(r.success)
        assert.are.equal("portrait-1", r.uuid)
    end)

    it("accepts duplicate Lightroom aliases selected by UUID", function()
        local shared = fakePreset("John Warm", {
            uuid = "warm-1",
            file = "/user/John Warm.xmp",
            settings = { Contrast2012 = 12 },
        })
        local folders = {
            fakeFolder("Favorites", { shared }),
            fakeFolder("John", { shared }),
        }
        local _, Handler = setup({ folders = folders })

        local r = Handler.getDevelopPreset({ preset_uuid = "warm-1" })

        assert.is_true(r.success)
        assert.are.equal("warm-1", r.uuid)
        assert.are.equal(12, r.settings.Contrast2012)
    end)
end)

describe("HandlerDevelop.compareDevelopPresets volatile ids", function()
    local function maskedPreset(name, uuid, correctionId, maskId, extra)
        return fakePreset(name, {
            uuid = uuid,
            settings = {
                Contrast2012 = extra or 10,
                MaskGroupBasedCorrections = {
                    {
                        CorrectionID = correctionId,
                        CorrectionActive = true,
                        CorrectionMasks = { { MaskID = maskId, MaskInverted = false } },
                    },
                },
            },
        })
    end

    it("ignores the per-read CorrectionID and MaskID Lightroom regenerates", function()
        local base = maskedPreset("Masked A", "a", "correction-1", "mask-1")
        local candidate = maskedPreset("Masked B", "b", "correction-2", "mask-2")
        local _, Handler = setup({ folders = { fakeFolder("F", { base, candidate }) } })

        local r = Handler.compareDevelopPresets({
            base = { preset_uuid = "a" },
            candidate = { preset_uuid = "b" },
        })

        assert.are.equal(0, r.changed_count)
        assert.are.same({}, r.changes)
    end)

    it("still reports a real difference inside a masked preset", function()
        local base = maskedPreset("Masked A", "a", "correction-1", "mask-1", 10)
        local candidate = maskedPreset("Masked B", "b", "correction-2", "mask-2", 40)
        local _, Handler = setup({ folders = { fakeFolder("F", { base, candidate }) } })

        local r = Handler.compareDevelopPresets({
            base = { preset_uuid = "a" },
            candidate = { preset_uuid = "b" },
        })

        assert.are.equal(1, r.changed_count)
        assert.are.equal("Contrast2012", r.changes[1].key)
        assert.are.equal(10, r.changes[1].before)
        assert.are.equal(40, r.changes[1].after)
    end)

    it("strips volatile ids from the reported diff values", function()
        local base = maskedPreset("Masked A", "a", "correction-1", "mask-1")
        local candidate = fakePreset("Plain", {
            uuid = "b",
            settings = { Contrast2012 = 10 },
        })
        local _, Handler = setup({ folders = { fakeFolder("F", { base, candidate }) } })

        local r = Handler.compareDevelopPresets({
            base = { preset_uuid = "a" },
            candidate = { preset_uuid = "b" },
        })

        assert.are.equal(1, r.changed_count)
        assert.are.equal("MaskGroupBasedCorrections", r.changes[1].key)
        assert.is_true(r.changes[1].before_present)
        assert.is_false(r.changes[1].after_present)
        assert.is_nil(r.changes[1].before[1].CorrectionID)
        assert.is_nil(r.changes[1].before[1].CorrectionMasks[1].MaskID)
        assert.is_true(r.changes[1].before[1].CorrectionActive)
    end)
end)

describe("HandlerDevelop.compareDevelopPresets", function()
    it("returns deterministic setting differences", function()
        local base = fakePreset("Approved", {
            uuid = "base",
            settings = { Contrast2012 = 10, Vibrance = 5, Saturation = -2 },
        })
        local candidate = fakePreset("Candidate", {
            uuid = "candidate",
            settings = { Contrast2012 = 15, Vibrance = 5, Dehaze = 3 },
        })
        local _, Handler = setup({ folders = { fakeFolder("John", { base, candidate }) } })

        local r = Handler.compareDevelopPresets({
            base = { preset_uuid = "base" },
            candidate = { preset_uuid = "candidate" },
        })

        assert.are.equal(3, r.changed_count)
        assert.are.equal("Contrast2012", r.changes[1].key)
        assert.are.equal(10, r.changes[1].before)
        assert.are.equal(15, r.changes[1].after)
        assert.are.equal("Dehaze", r.changes[2].key)
        assert.is_false(r.changes[2].before_present)
        assert.are.equal("Saturation", r.changes[3].key)
        assert.is_false(r.changes[3].after_present)
    end)
end)

describe("HandlerDevelop.createDevelopPreset", function()
    it("creates a versioned plugin checkpoint from explicit photo settings", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/raw/source.nef",
            developSettings = {
                Exposure2012 = 0.5,
                Contrast2012 = 12,
                ToneCurvePV2012 = { 0, 0, 64, 58, 255, 255 },
                CropTop = 0.1,
            },
        })
        local _, Handler, state = setup({ photos = { photo } })

        local r = Handler.createDevelopPreset({
            photo_id = "7",
            preset_name = "John Warm v2",
            settings = { "Contrast2012", "ToneCurvePV2012" },
        })

        assert.is_true(r.success)
        assert.is_false(r.visible_in_develop)
        assert.is_nil(r.source_photo_id)
        assert.is_nil(r.settings)
        assert.are.equal("plugin", r.scope)
        assert.are.equal(1, #state.pluginPresets)
        assert.are.same({
            Contrast2012 = 12,
            ToneCurvePV2012 = { 0, 0, 64, 58, 255, 255 },
        }, state.pluginPresets[1]:getSetting())
    end)

    it("resolves the source photo OUTSIDE the read-access gate", function()
        local photo = helper.fakePhoto({
            id = "7", path = "/raw/source.nef", developSettings = { Contrast2012 = 12 },
        })
        local catalog, Handler = setup({ photos = { photo } })

        Handler.createDevelopPreset({
            photo_id = "/raw/source.nef", preset_name = "Contrast v1", settings = { "Contrast2012" },
        })

        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("captures curves Lightroom stores off the 0-255 anchors", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/raw/source.nef",
            developSettings = {
                ToneCurvePV2012 = { 17, 0, 127.5, 130.2, 255, 240 },
            },
        })
        local _, Handler, state = setup({ photos = { photo } })

        local r = Handler.createDevelopPreset({
            photo_id = "7",
            preset_name = "Clipped v1",
            settings = { "ToneCurvePV2012" },
        })

        assert.is_true(r.success)
        assert.are.same(
            { ToneCurvePV2012 = { 17, 0, 127.5, 130.2, 255, 240 } },
            state.pluginPresets[1]:getSetting()
        )
    end)

    it("refuses duplicate names and missing source settings", function()
        local existing = fakePreset("Existing")
        local photo = helper.fakePhoto({
            id = "7", path = "/raw/source.nef", developSettings = { Exposure2012 = 0.5 },
        })
        local _, Handler = setup({ photos = { photo }, pluginPresets = { existing } })

        assert.has_error(function()
            Handler.createDevelopPreset({
                photo_id = "7", preset_name = "Existing", settings = { "Exposure2012" },
            })
        end, "Plugin preset already exists; use a versioned preset_name")
        assert.has_error(function()
            Handler.createDevelopPreset({
                photo_id = "7", preset_name = "New", settings = { "Contrast2012" },
            })
        end, "Source photo has no develop setting: Contrast2012")
    end)

    it("creates a checkpoint from values without reading a photo", function()
        local catalog, Handler, state = setup({ photos = {} })
        catalog.withReadAccessDo = function() error("values must not open the read gate") end

        local r = Handler.createDevelopPreset({
            preset_name = "Computed v1",
            values = {
                Temperature = 5200, Exposure2012 = -0.35, WhiteBalance = "Custom",
                ToneCurvePV2012 = { 0, 0, 128, 140, 255, 255 },
            },
        })

        assert.is_true(r.success)
        assert.is_false(r.visible_in_develop)
        assert.are.equal("plugin", r.scope)
        assert.are.same({
            Temperature = 5200, Exposure2012 = -0.35, WhiteBalance = "Custom",
            ToneCurvePV2012 = { 0, 0, 128, 140, 255, 255 },
        }, state.pluginPresets[1]:getSetting())
    end)

    it("adds Custom white balance to incremental values, as set_develop_settings does", function()
        local _, Handler, state = setup({ photos = {} })

        Handler.createDevelopPreset({ preset_name = "Warm v2", values = { IncrementalTemperature = 9 } })

        assert.are.same({ IncrementalTemperature = 9, WhiteBalance = "Custom" },
            state.pluginPresets[1]:getSetting())
    end)

    it("validates values with the set_develop_settings rules before creating anything", function()
        local _, Handler, state = setup({ photos = {} })
        local cases = {
            { values = { Bogus = 1 }, err = "Unsupported develop setting key: Bogus" },
            { values = { Exposure2012 = 6 }, err = "Develop setting Exposure2012 must be a number from -5 to 5, got 6" },
            { values = { WhiteBalance = "Moonlight" }, err = "Invalid value for develop setting WhiteBalance: Moonlight" },
            { values = { CropLeft = 0.6, CropRight = 0.4 }, err = "CropLeft must be less than CropRight" },
            { values = { ToneCurvePV2012 = { 0, 0, 255 } },
                err = "ToneCurvePV2012 must contain 2 to 32 input/output pairs" },
            { values = {}, err = "values is required" },
            { values = "Exposure2012", err = "values is required" },
        }
        for _, case in ipairs(cases) do
            assert.has_error(function()
                Handler.createDevelopPreset({ preset_name = "Bad v1", values = case.values })
            end, case.err)
        end
        assert.are.equal(0, #state.pluginPresets)
    end)

    it("refuses values combined with a source photo or key list", function()
        local photo = helper.fakePhoto({ id = "7", path = "/raw/source.nef", developSettings = { Contrast2012 = 12 } })
        local _, Handler, state = setup({ photos = { photo } })

        for _, args in ipairs({
            { photo_id = "7", preset_name = "Mixed v1", values = { Contrast2012 = 5 } },
            { settings = { "Contrast2012" }, preset_name = "Mixed v1", values = { Contrast2012 = 5 } },
        }) do
            assert.has_error(function() Handler.createDevelopPreset(args) end,
                "Provide photo_id and settings, or values, not both")
        end
        assert.are.equal(0, #state.pluginPresets)
    end)

    it("refuses a duplicate name built from values", function()
        local _, Handler, state = setup({ photos = {}, pluginPresets = { fakePreset("Existing") } })

        assert.has_error(function()
            Handler.createDevelopPreset({ preset_name = "Existing", values = { Contrast2012 = 5 } })
        end, "Plugin preset already exists; use a versioned preset_name")
        assert.are.equal(1, #state.pluginPresets)
    end)
end)

describe("HandlerDevelop.exportDevelopPreset", function()
    it("copies the backing file without overwriting", function()
        local preset = fakePreset("John Warm", {
            uuid = "warm-1",
            file = "/user/John Warm.xmp",
        })
        local _, Handler, state = setup({
            folders = { fakeFolder("John", { preset }) },
            files = { ["/user/John Warm.xmp"] = "file" },
        })

        local r = Handler.exportDevelopPreset({
            preset_uuid = "warm-1",
            destination_dir = "/exports",
            filename = "John-Warm-v2",
        })

        assert.is_true(r.success)
        assert.are.equal("/exports/John-Warm-v2.xmp", r.destination)
        assert.are.equal("/user/John Warm.xmp", state.copies[1].source)
        assert.are.equal("/exports/John-Warm-v2.xmp", state.copies[1].destination)
    end)

    it("refuses path traversal, extension changes, and existing files", function()
        local preset = fakePreset("John Warm", { uuid = "warm-1", file = "/user/Warm.xmp" })
        local base = {
            folders = { fakeFolder("John", { preset }) },
            files = { ["/user/Warm.xmp"] = "file", ["/exports"] = "directory" },
        }
        local _, Handler = setup(base)

        assert.has_error(function()
            Handler.exportDevelopPreset({
                preset_uuid = "warm-1", destination_dir = "/exports", filename = "../escape.xmp",
            })
        end, "filename must be a leaf filename without path separators")
        assert.has_error(function()
            Handler.exportDevelopPreset({
                preset_uuid = "warm-1", destination_dir = "/exports", filename = "Warm.lrtemplate",
            })
        end, "filename extension must match preset backing file: .xmp")

        base.files["/exports/Warm.xmp"] = "file"
        local _, ExistingHandler = setup(base)
        assert.has_error(function()
            ExistingHandler.exportDevelopPreset({
                preset_uuid = "warm-1", destination_dir = "/exports", filename = "Warm.xmp",
            })
        end, "destination preset already exists; choose a new filename")
    end)
end)

describe("HandlerDevelop.applyDevelopPreset", function()
    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local preset = fakePreset("Vibrant")
        local catalog, Handler = setup({ photos = { p1 }, folders = { fakeFolder("User", { preset }) } })

        Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Vibrant" })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("applies preset to resolved photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local preset = fakePreset("Vibrant")
        local folders = { fakeFolder("User", { preset }) }
        local _, Handler = setup({ photos = { p1, p2 }, folders = folders })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Vibrant" })

        assert.is_true(r.success)
        assert.are.equal(2, r.applied)
        assert.is_nil(r.message)
        assert.are.equal("Vibrant", r.preset)
        assert.are.equal("User", r.folder)
        assert.are.equal(preset, p1.getRawMetadata(p1, "__appliedPreset"))
        assert.are.equal(preset, p2.getRawMetadata(p2, "__appliedPreset"))
    end)

    it("skips unresolved photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local folders = { fakeFolder("User", { fakePreset("Moody") }) }
        local _, Handler = setup({ photos = { p1 }, folders = folders })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "missing" }, preset_name = "Moody" })

        assert.are.equal(1, r.applied)
    end)

    it("passes the plugin object when applying a plugin-managed checkpoint", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local preset = fakePreset("Checkpoint", { uuid = "plugin-1" })
        local _, Handler = setup({ photos = { p1 }, pluginPresets = { preset } })

        local r = Handler.applyDevelopPreset({
            photo_ids = { "1" }, preset_uuid = "plugin-1", preset_scope = "plugin",
        })

        assert.is_true(r.success)
        assert.are.equal(preset, p1.getRawMetadata(p1, "__appliedPreset"))
        assert.are.equal(_G._PLUGIN, p1.getRawMetadata(p1, "__appliedPresetPlugin"))
    end)

    it("recomputes AI masks on each target after a preset with an AI mask", function()
        local p1 = aiTarget({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
        local p2 = aiTarget({ id = "2", path = "/b.jpg", aiUpdate = "ok" })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local catalog, Handler = setup({ photos = { p1, p2 }, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Subject" })

        assert.are.equal(2, r.ai_updated)
        assert.are.same({}, r.ai_update_failed)
        assert.are.equal(1, p1.getRawMetadata(p1, "__aiUpdateCalls"))
        assert.are.equal(1, p2.getRawMetadata(p2, "__aiUpdateCalls"))
        assert.are.equal(2, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("runs the AI update after the preset is applied", function()
        local p1 = aiTarget({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local _, Handler = setup({ photos = { p1 }, folders = { fakeFolder("User", { preset }) } })

        Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Subject" })

        assert.are.equal(preset, p1.getRawMetadata(p1, "__aiUpdateAfterPreset"))
    end)

    it("lists photos whose AI mask recompute failed and keeps the rest", function()
        local p1 = aiTarget({ id = "1", path = "/a.jpg", aiUpdate = "fail" })
        local p2 = aiTarget({ id = "2", path = "/b.jpg", aiUpdate = "ok" })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local _, Handler = setup({ photos = { p1, p2 }, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Subject" })

        assert.is_true(r.success)
        assert.are.equal(2, r.applied)
        assert.are.equal(1, r.ai_updated)
        assert.are.same({ "1" }, r.ai_update_failed)
        assert.is_truthy(r.message:find("AI mask update failed for 1 photos", 1, true))
    end)

    it("does not touch AI settings for a preset without AI masks", function()
        local p1 = aiTarget({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
        local gradient = { MaskGroupBasedCorrections = { { CorrectionMasks = { { What = "Mask/Gradient" } } } } }
        local preset = fakePreset("Plain", { settings = gradient })
        local catalog, Handler = setup({ photos = { p1 }, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Plain" })

        assert.are.equal(0, r.ai_updated)
        assert.are.same({}, r.ai_update_failed)
        assert.is_nil(p1.getRawMetadata(p1, "__aiUpdateCalls"))
        assert.are.equal(1, catalog.getWriteAccessCount())
    end)

    it("behaves as before when Lightroom has no updateAISettings", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local catalog, Handler = setup({ photos = { p1 }, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Subject" })

        assert.is_true(r.success)
        assert.are.equal(1, r.applied)
        assert.are.equal(0, r.ai_updated)
        assert.are.same({}, r.ai_update_failed)
        assert.is_truthy(r.message:find("13.3", 1, true))
        assert.are.equal(1, catalog.getWriteAccessCount())
    end)

    it("skips the AI update when no photo resolved", function()
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local catalog, Handler = setup({ photos = {}, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "ghost" }, preset_name = "Subject" })

        assert.are.equal(0, r.applied)
        assert.are.equal(0, r.ai_updated)
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)

    it("errors on unknown preset", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local folders = { fakeFolder("User", { fakePreset("Vibrant") }) }
        local _, Handler = setup({ photos = { p1 }, folders = folders })

        assert.has_error(function()
            Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Nope" })
        end)
    end)

    it("requires photo_ids and preset_name", function()
        local catalog, Handler = setup({ folders = { fakeFolder("U", { fakePreset("X") }) } })
        assert.has_error(function() Handler.applyDevelopPreset({ preset_name = "X" }) end)
        assert.has_error(function() Handler.applyDevelopPreset({ photo_ids = { "1" } }) end)
        assert.has_error(function() Handler.applyDevelopPreset({ photo_ids = {}, preset_name = "X" }) end)
        assert.has_error(function() Handler.applyDevelopPreset({ photo_ids = { "" }, preset_name = "X" }) end)
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)
end)

describe("HandlerDevelop chunked preset and copy batches", function()
    local function photos(count, opts)
        local list = {}
        for i = 1, count do
            local create = opts and opts.aiUpdate and aiTarget or helper.fakePhoto
            list[i] = create({ id = tostring(i), path = "/" .. i .. ".jpg", aiUpdate = opts and opts.aiUpdate })
        end
        return list
    end

    local function ids(count)
        local list = {}
        for i = 1, count do list[i] = tostring(i) end
        return list
    end

    -- Records every progress report and whether it came from inside a write
    -- transaction; cancels once `cancelAfter` reports have been sent.
    local function fakeContext(cancelAfter)
        local context = { reports = {}, reportedInsideWrite = false }
        function context:isCanceled()
            return cancelAfter ~= nil and #self.reports >= cancelAfter
        end
        function context:report(progress, total, message)
            if helper.insideWriteGate then self.reportedInsideWrite = true end
            self.reports[#self.reports + 1] = { progress = progress, total = total, message = message }
        end
        return context
    end

    local function presetSetup(list, settings)
        local preset = fakePreset("Subject", { settings = settings })
        local catalog, Handler = setup({ photos = list, folders = { fakeFolder("User", { preset }) } })
        return catalog, Handler, preset
    end

    for _, tool in ipairs({ "applyDevelopPreset", "copyDevelopSettings" }) do
        local function run(list, targets, context, dryRun, settings)
            settings = settings or AI_MASK_SETTINGS
            list[#list + 1] = helper.fakePhoto({ id = "100", developSettings = settings })
            local _, Handler = presetSetup(list, settings)
            if tool == "applyDevelopPreset" then
                return Handler.applyDevelopPreset({
                    photo_ids = targets, preset_name = "Subject", dry_run = dryRun,
                }, context)
            end
            return Handler.copyDevelopSettings({
                source_id = "100", target_ids = targets, dry_run = dryRun,
            }, context)
        end

        it(tool .. " writes and updates each resolved photo once, including distinct virtual copies", function()
            local list = photos(3, { aiUpdate = "ok" })
            list[1]:setRawMetadata("virtualCopies", { list[2] })
            list[2]:setRawMetadata("masterPhoto", list[1])
            list[2]:setRawMetadata("path", "/1.jpg")
            local writes = {}
            local method = tool == "applyDevelopPreset" and "applyDevelopPreset" or "applyDevelopSettings"
            for _, photo in ipairs(list) do
                photo[method] = function(self) writes[#writes + 1] = self.localIdentifier end
            end
            local context = fakeContext()
            local r = run(list, { 2, "2", "1", "1", 3, "/3.jpg", "ghost" }, context)

            assert.are.same({ "2", "1", "3" }, writes)
            assert.are.equal(3, r.applied or r.copied)
            assert.are.equal(3, r.ai_updated)
            assert.are.same({ "ghost" }, r.missing)
            assert.are.equal(6, context.reports[2].total)
            for i = 1, 3 do assert.are.equal(1, list[i]:getRawMetadata("__aiUpdateCalls")) end
        end)

        it(tool .. " rejects an ambiguous target before writing any chunk", function()
            local list = photos(13, { aiUpdate = "ok" })
            list[1]:setRawMetadata("virtualCopies", { list[2] })
            list[2]:setRawMetadata("masterPhoto", list[1])
            list[2]:setRawMetadata("path", "/1.jpg")
            local writes = 0
            for _, photo in ipairs(list) do
                photo.applyDevelopPreset = function() writes = writes + 1 end
                photo.applyDevelopSettings = photo.applyDevelopPreset
            end
            local targets = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 1, "/1.jpg" }
            local ok, err = pcall(run, list, targets, fakeContext())
            assert.is_false(ok)
            assert.truthy(err:find("Candidate IDs (master first): 1, 2", 1, true))
            assert.are.equal(0, writes)
        end)

        it(tool .. " separates verified, failed and unsupported targets by catalog ID", function()
            local list = photos(7, { aiUpdate = "ok" })
            list[1].updateAISettings = nil
            list[2].updateAISettings = function() return false end
            list[3].updateAISettings = function() error("SDK exception") end
            list[4].getDevelopSettings = function() return nil end
            list[5].updateAISettings = function(self)
                self.getDevelopSettings = function() error("read failed") end
            end
            list[6].updateAISettings = function(self)
                self.getDevelopSettings = function() return {} end
            end
            local context = fakeContext()
            local r = run(list, { 1, "/2.jpg", 2, 3, 4, 5, 6, 7 }, context)
            assert.is_true(r.success)
            assert.is_true(r.complete)
            assert.are.equal(7, r.applied or r.copied)
            assert.are.equal(1, r.ai_updated)
            assert.are.same({ 7 }, r.ai_updated_ids)
            assert.are.same({ 2, 3, 4, 5, 6 }, r.ai_failed_ids)
            assert.are.same({ "/2.jpg", "3", "4", "5", "6" }, r.ai_update_failed)
            assert.are.same({ 1 }, r.pending_ai_ids)
            assert.is_truthy(r.message:find("13.3", 1, true))
            assert.is_false(context.reportedInsideWrite)
        end)

        it(tool .. " polls only missing digests outside writes and never replays settings", function()
            local list = photos(4, { aiUpdate = "ok" })
            local reads, writes = { 0, 0, 0, 0 }, {}
            local method = tool == "applyDevelopPreset" and "applyDevelopPreset" or "applyDevelopSettings"
            for i, photo in ipairs(list) do
                photo[method] = function() writes[#writes + 1] = i end
                photo.getDevelopSettings = function()
                    assert.is_false(helper.insideWriteGate)
                    reads[i] = reads[i] + 1
                    local mask = { What = "Mask/Image" }
                    if i == 1 and reads[i] >= 4 then mask.MaskDigest = "late" end
                    if i == 2 then mask.MaskDigest = "" end
                    if i == 3 then mask.ErrorReason = 1 end
                    return { MaskGroupBasedCorrections = { { CorrectionMasks = {
                        { What = "Mask/Image", MaskDigest = "ready" },
                        { What = "Mask/Aggregate", Masks = { mask } },
                    } } } }
                end
            end
            local r = run(list, ids(4))
            assert.are.same({ 1 }, r.ai_updated_ids)
            assert.are.same({ 2, 3, 4 }, r.ai_failed_ids)
            assert.are.same({}, r.pending_ai_ids)
            assert.are.same({ 1, 2, 3, 4 }, writes)
            assert.are.equal(4, reads[1])
            assert.are.equal(2, reads[3])
            assert.are.equal(16, reads[2])
            assert.are.equal(reads[2], reads[4])
            for i = 1, 4 do assert.are.equal(1, list[i]:getRawMetadata("__aiUpdateCalls")) end
        end)

        it(tool .. " charges slow verification reads against one elapsed deadline", function()
            local list = photos(4, { aiUpdate = "ok" })
            local now, reads = 0, 0
            for _, photo in ipairs(list) do
                photo.updateAISettings = function(self)
                    self.getDevelopSettings = function()
                        reads = reads + 1
                        now = now + 5
                        return AI_MASK_SETTINGS
                    end
                end
            end
            local context = fakeContext()
            function context:report()
                import("LrDate").currentTime = function() return now end
                import("LrTasks").sleep = function(seconds) now = now + seconds end
            end
            local r = run(list, ids(4), context)
            assert.are.same({ 1, 2, 3, 4 }, r.ai_failed_ids)
            assert.are.same({}, r.pending_ai_ids)
            assert.are.equal(3, reads)
            assert.are.equal(15, now)
        end)

        it(tool .. " recomputes masks found only in aggregates and rejects nested errors", function()
            local component = { What = "Mask/Image", MaskDigest = "source" }
            local source = { MaskGroupBasedCorrections = { { CorrectionMasks = {
                { What = "Mask/Aggregate", Masks = { component } },
            } } } }
            local list = photos(1, { aiUpdate = "ok" })
            list[1].getDevelopSettings = function()
                return { MaskGroupBasedCorrections = { { CorrectionMasks = {
                    { What = "Mask/Aggregate", Masks = {
                        { What = "Mask/Image", ErrorReason = 3, MaskDigest = "target" },
                    } },
                } } } }
            end
            local r = run(list, { 1 }, nil, false, source)
            assert.are.equal(1, list[1]:getRawMetadata("__aiUpdateCalls"))
            assert.are.same({ 1 }, r.ai_failed_ids)
            assert.are.same({}, r.ai_updated_ids)
            if tool == "copyDevelopSettings" then
                local applied = list[1]:getRawMetadata("__appliedSettings")
                assert.is_nil(applied.MaskGroupBasedCorrections[1].CorrectionMasks[1].Masks[1].MaskDigest)
                assert.are.equal("source", component.MaskDigest)
            end
        end)

        it(tool .. " never verifies a missing mask or a rejected AI write gate", function()
            local list = photos(2, { aiUpdate = "ok" })
            list[1].getDevelopSettings = function() return {} end
            local context = fakeContext()
            function context:report()
                local catalog = import("LrApplication").activeCatalog()
                catalog.withWriteAccessDo = function() return "aborted" end
            end
            local r = run(list, ids(2), context)
            assert.are.equal(0, r.ai_updated)
            assert.are.same({ 1, 2 }, r.ai_failed_ids)
            assert.are.same({}, r.pending_ai_ids)
            assert.is_nil(list[2]:getRawMetadata("__aiUpdateCalls"))
        end)

        it(tool .. " keeps the last catalog match for a read-only dry run", function()
            local list = photos(2)
            list[1]:setRawMetadata("virtualCopies", { list[2] })
            list[2]:setRawMetadata("masterPhoto", list[1])
            list[2]:setRawMetadata("path", "/1.jpg")
            local r = run(list, { "/1.jpg", 2 }, nil, true)
            assert.are.equal(1, r.targets)
            assert.are.equal("/1.jpg", r.details[1].id)
        end)

        it(tool .. " previews first selectors and keeps missing indices relative to the original input", function()
            local list = photos(2)
            for _, photo in ipairs(list) do
                photo.getDevelopSettings = function() return { Exposure2012 = 0 } end
            end
            local r = run(list, { "/2.jpg", 2, "ghost", "1", "1", "ghost" }, nil, true)

            assert.are.equal(2, r.targets)
            assert.are.equal(2, r.changed_targets)
            assert.are.equal(2, r.setting_totals.Exposure2012)
            assert.are.same({ "/2.jpg", "1" }, { r.details[1].id, r.details[2].id })
            assert.are.same({ "ghost", "ghost" }, r.missing)
            assert.are.same({ 3, 6 }, r.missing_indices)
        end)

        it(tool .. " cancels after ten unique photos and returns each untouched target once", function()
            local list = photos(12, { aiUpdate = "ok" })
            local context = fakeContext(1)
            local r = run(list, { 1, "1", 2, 3, 4, 5, 6, 7, 8, 9, 10, "/1.jpg", "/12.jpg", 11, 12, 11 }, context)

            assert.is_false(r.complete)
            assert.are.equal(10, r.applied or r.copied)
            assert.are.equal(24, context.reports[1].total)
            assert.are.same({ "/12.jpg", "11" }, r.remaining_ids)
            assert.are.equal(0, r.ai_updated)
            assert.are.same({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, r.pending_ai_ids)
        end)

        it(tool .. " leaves all targets untouched on early cancellation", function()
            local r = run(photos(2, { aiUpdate = "ok" }), ids(2), fakeContext(0))
            assert.are.same({ "1", "2" }, r.remaining_ids)
            assert.are.same({}, r.pending_ai_ids)
        end)

        it(tool .. " cancels before the AI pass and returns catalog ids even for paths", function()
            local list = photos(3, { aiUpdate = "ok" })
            local r = run(list, { "/3.jpg", "ghost", 3, 1, 2 }, fakeContext(1))

            assert.is_false(r.complete)
            assert.are.same({}, r.remaining_ids)
            assert.are.same({ 3, 1, 2 }, r.pending_ai_ids)
            assert.are.same({ "ghost" }, r.missing)
            assert.is_nil(list[3]:getRawMetadata("__aiUpdateCalls"))
        end)

        it(tool .. " resumes interrupted AI updates without applying the settings twice", function()
            local list = photos(3, { aiUpdate = "ok" })
            local applied = run(list, ids(3), fakeContext(1))
            assert.same({ 1, 2, 3 }, applied.pending_ai_ids)
            for _, photo in ipairs(list) do
                photo.applyDevelopPreset = function() error("preset reapplied") end
                photo.applyDevelopSettings = function() error("settings reapplied") end
            end
            local _, handler = setup({ photos = list })
            local context = fakeContext(1)
            local first = handler.updateAISettings({ photo_ids = applied.pending_ai_ids }, context)
            assert.is_false(first.complete)
            assert.is_false(first.success)
            assert.same({ 1 }, first.ai_updated_ids)
            assert.same({ 2, 3 }, first.pending_ai_ids)
            assert.is_false(context.reportedInsideWrite)
            assert.equals(3, context.reports[1].total)
            local rest = handler.updateAISettings({ photo_ids = first.pending_ai_ids })
            assert.is_true(rest.success)
            assert.same({ 2, 3 }, rest.ai_updated_ids)
            assert.same({}, rest.pending_ai_ids)
            for i = 1, 3 do assert.equals(1, list[i]:getRawMetadata("__aiUpdateCalls")) end
        end)

        it(tool .. " finishes the active AI chunk on cancel and keeps failed attempts separate", function()
            local list = photos(12, { aiUpdate = "ok" })
            local context = fakeContext()
            local cancelled = false
            function context:isCanceled() return cancelled end
            list[2].updateAISettings = function()
                cancelled = true
                error("AI update failed")
            end
            local r = run(list, ids(12), context)

            assert.is_false(r.success)
            assert.is_false(r.complete)
            assert.are.equal(12, r.applied or r.copied)
            assert.are.equal(9, r.ai_updated)
            assert.are.same({ "2" }, r.ai_update_failed)
            assert.are.same({ 11, 12 }, r.pending_ai_ids)
            assert.are.same({}, r.remaining_ids)
            assert.are.equal(1, list[10]:getRawMetadata("__aiUpdateCalls"))
            assert.is_nil(list[11]:getRawMetadata("__aiUpdateCalls"))
        end)

        it(tool .. " honors cancellation in the first AI progress report", function()
            local list = photos(12, { aiUpdate = "ok" })
            local context = fakeContext(3)
            local targets = ids(12)
            targets[11] = "/11.jpg"
            local r = run(list, targets, context)

            assert.is_false(r.complete)
            assert.are.equal(10, r.ai_updated)
            assert.are.same({ 11, 12 }, r.pending_ai_ids)
            assert.are.same({}, r.remaining_ids)
            assert.are.equal(3, #context.reports)
            assert.are.equal(22, context.reports[3].progress)
            assert.is_false(context.reportedInsideWrite)
            assert.is_nil(list[12]:getRawMetadata("__aiUpdateCalls"))
            assert.is_truthy(r.message:find("update_ai_settings", 1, true))
        end)

        it(tool .. " offers no retries for a cancel on the final AI report", function()
            local r = run(photos(12, { aiUpdate = "ok" }), ids(12), fakeContext(4))
            assert.is_false(r.complete)
            assert.are.equal(12, r.ai_updated)
            assert.are.same({}, r.pending_ai_ids)
            assert.are.same({}, r.remaining_ids)
        end)
    end

    it("applies a preset 10 photos per write transaction and reports progress between them", function()
        local list = photos(25)
        local catalog, Handler, preset = presetSetup(list, {})
        local context = fakeContext()

        local r = Handler.applyDevelopPreset({ photo_ids = ids(25), preset_name = "Subject" }, context)

        assert.is_true(r.success)
        assert.is_true(r.complete)
        assert.is_nil(r.remaining_ids)
        assert.are.equal(25, r.applied)
        assert.are.equal(3, catalog.getWriteAccessCount())
        assert.are.same({ 10, 20, 25 }, { context.reports[1].progress, context.reports[2].progress,
            context.reports[3].progress })
        assert.are.equal(25, context.reports[3].total)
        assert.is_false(context.reportedInsideWrite)
        for _, photo in ipairs(list) do
            assert.are.equal(preset, photo:getRawMetadata("__appliedPreset"))
        end
    end)

    it("counts the AI mask pass in progress and recomputes 10 photos per write transaction", function()
        local list = photos(12, { aiUpdate = "ok" })
        local catalog, Handler = presetSetup(list, AI_MASK_SETTINGS)
        local context = fakeContext()

        local r = Handler.applyDevelopPreset({ photo_ids = ids(12), preset_name = "Subject" }, context)

        assert.are.equal(12, r.ai_updated)
        assert.are.equal(4, catalog.getWriteAccessCount())
        local progress = {}
        for i, report in ipairs(context.reports) do
            progress[i] = report.progress
            assert.are.equal(24, report.total)
        end
        assert.are.same({ 10, 12, 22, 24 }, progress)
        assert.is_truthy(context.reports[4].message:find("Update AI Settings", 1, true))
        assert.is_false(context.reportedInsideWrite)
    end)

    it("stops at a chunk boundary on cancel, skips the AI pass and returns the remaining ids", function()
        local list = photos(25, { aiUpdate = "ok" })
        local catalog, Handler = presetSetup(list, AI_MASK_SETTINGS)
        local photoIds = ids(25)
        photoIds[#photoIds + 1] = "ghost"

        local r = Handler.applyDevelopPreset({ photo_ids = photoIds, preset_name = "Subject" }, fakeContext(1))

        assert.is_false(r.success)
        assert.is_false(r.complete)
        assert.are.equal(10, r.applied)
        assert.are.same({ "11", "12", "13", "14", "15", "16", "17", "18", "19", "20",
            "21", "22", "23", "24", "25" }, r.remaining_ids)
        assert.are.same({ "ghost" }, r.missing)
        assert.are.equal(0, r.ai_updated)
        assert.are.equal(1, catalog.getWriteAccessCount())
        for i, photo in ipairs(list) do
            assert.is_nil(photo:getRawMetadata("__aiUpdateCalls"))
            assert.are.equal(i <= 10, photo:getRawMetadata("__appliedPreset") ~= nil)
        end
        assert.is_truthy(r.message:find("Cancelled after 10 of 25 photos", 1, true))
        assert.is_truthy(r.message:find("AI masks were not recomputed", 1, true))
        assert.is_truthy(r.message:find("stacks their masks", 1, true))
    end)

    it("skips the AI pass when the cancel arrives after the last chunk", function()
        local list = photos(5, { aiUpdate = "ok" })
        local _, Handler = presetSetup(list, AI_MASK_SETTINGS)

        local r = Handler.applyDevelopPreset({ photo_ids = ids(5), preset_name = "Subject" }, fakeContext(1))

        assert.is_false(r.complete)
        assert.are.equal(5, r.applied)
        assert.are.same({}, r.remaining_ids)
        assert.are.equal(0, r.ai_updated)
        assert.is_nil(list[1]:getRawMetadata("__aiUpdateCalls"))
    end)

    it("writes nothing when cancelled before the first chunk", function()
        local list = photos(3)
        local catalog, Handler = presetSetup(list, {})

        local r = Handler.applyDevelopPreset({ photo_ids = ids(3), preset_name = "Subject" }, fakeContext(0))

        assert.is_false(r.complete)
        assert.are.equal(0, r.applied)
        assert.are.same({ "1", "2", "3" }, r.remaining_ids)
        assert.are.equal(0, catalog.getWriteAccessCount())
        assert.is_nil(r.message:find("stacks", 1, true))
    end)

    it("says how many photos were written and that AI masks were not recomputed when a chunk fails", function()
        local list = photos(15, { aiUpdate = "ok" })
        list[12].applyDevelopPreset = function() error("preset refused", 0) end
        local _, Handler = presetSetup(list, AI_MASK_SETTINGS)

        local ok, err = pcall(Handler.applyDevelopPreset, { photo_ids = ids(15), preset_name = "Subject" }, fakeContext())

        assert.is_false(ok)
        assert.is_truthy(err:find("preset refused", 1, true))
        assert.is_truthy(err:find("10 of 15 items were already written", 1, true))
        assert.is_truthy(err:find("AI masks were not recomputed", 1, true))
        assert.is_nil(list[1]:getRawMetadata("__aiUpdateCalls"))
    end)

    it("chunks and cancels copy_develop_settings the same way", function()
        local source = helper.fakePhoto({ id = "100", developSettings = { Exposure2012 = 1 } })
        local list = photos(15)
        list[#list + 1] = source
        local catalog, Handler = setup({ photos = list })

        local r = Handler.copyDevelopSettings({ source_id = "100", target_ids = ids(15) }, fakeContext(1))

        assert.is_false(r.success)
        assert.is_false(r.complete)
        assert.are.equal(10, r.copied)
        assert.are.same({ "11", "12", "13", "14", "15" }, r.remaining_ids)
        assert.are.equal(1, catalog.getWriteAccessCount())
        assert.is_nil(list[11]:getRawMetadata("__appliedSettings"))
        assert.is_truthy(r.message:find("Cancelled after 10 of 15 photos", 1, true))
    end)
end)

describe("HandlerDevelop numeric photo ids", function()
    it("accepts the numeric ids the catalog hands out", function()
        local source = helper.fakePhoto({
            id = 10, path = "/s.jpg",
            developSettings = { Exposure2012 = 1.0 },
        })
        local target = helper.fakePhoto({ id = 11, path = "/t.jpg" })
        local _, Handler = setup({ photos = { source, target } })

        local set = Handler.setDevelopSettings({
            photo_id = 10,
            settings = { Exposure2012 = 0.25 },
        })
        assert.is_true(set.success)

        local copied = Handler.copyDevelopSettings({ source_id = 10, target_ids = { 11 } })
        assert.are.equal(1, copied.copied)
    end)

    it("reports target ids that matched no photo", function()
        local source = helper.fakePhoto({
            id = 10, path = "/s.jpg", developSettings = { Exposure2012 = 1.0 },
        })
        local target = helper.fakePhoto({ id = 11, path = "/t.jpg" })
        local _, Handler = setup({ photos = { source, target } })

        local r = Handler.copyDevelopSettings({ source_id = 10, target_ids = { 11, "ghost" } })

        assert.are.equal(1, r.copied)
        assert.are.same({ "ghost" }, r.missing)
        assert.is_nil(r.message)
        assert.is_nil(r.source)
    end)

    it("still rejects ids that are neither a number nor a non-empty string", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.setDevelopSettings({ photo_id = true, settings = { Exposure2012 = 0 } })
        end, "photo_id is required")
        assert.has_error(function()
            Handler.copyDevelopSettings({ source_id = "s", target_ids = { {} } })
        end, "target_ids[1] must be a photo id or file path")
    end)
end)

describe("HandlerDevelop.setDevelopSettings values", function()
    local function reject(settings, text)
        local p = helper.fakePhoto({ id = "1", path = "/1.jpg" })
        local Handler = select(2, setup({ photos = { p } }))
        local ok, err = pcall(Handler.setDevelopSettings, { photo_id = "1", settings = settings })
        assert.is_false(ok)
        assert.truthy(tostring(err):find(text, 1, true), tostring(err))
    end

    it("accepts the lens profile flag as Lightroom stores it", function()
        for _, flag in ipairs({ 0, 1 }) do
            local p = helper.fakePhoto({ id = "1", path = "/1.jpg" })
            local Handler = select(2, setup({ photos = { p } }))
            assert.is_true(Handler.setDevelopSettings({
                photo_id = "1", settings = { LensProfileEnable = flag },
            }).success)
        end
    end)

    it("refuses out-of-range, wrongly typed and unknown enum values", function()
        reject({ Exposure2012 = 1e9 }, "Exposure2012 must be a number from -5 to 5")
        reject({ Contrast2012 = "abc" }, "Contrast2012 must be a number")
        reject({ WhiteBalance = "Nope" }, "Invalid value for develop setting WhiteBalance")
        reject({ ConvertToGrayscale = "maybe" }, "ConvertToGrayscale must be true or false")
        reject({ LensProfileEnable = true }, "LensProfileEnable must be 0 or 1")
        reject({ LensProfileEnable = 2 }, "LensProfileEnable must be 0 or 1")
        reject({ CropTop = 5 }, "CropTop must be a number from 0 to 1")
        reject({ IncrementalTemperature = 101 }, "IncrementalTemperature must be a number from -100 to 100")
        reject({ IncrementalTint = -101 }, "IncrementalTint must be a number from -100 to 100")
        reject({ CropTop = 0.8, CropBottom = 0.2 }, "CropTop must be less than CropBottom")
    end)

    it("validates the extended keys with their own types and ranges", function()
        local p = helper.fakePhoto({ id = "1", path = "/1.jpg" })
        local Handler = select(2, setup({ photos = { p } }))
        assert.is_true(Handler.setDevelopSettings({
            photo_id = "1",
            settings = {
                CameraProfile = "Adobe Standard", LensProfileSetup = "LensDefaults", AutoLateralCA = 1,
                AllowFilters = 1, OverrideLookVignette = false, PerspectiveX = -100, PerspectiveY = 12.5,
                DefringePurpleAmount = 20, DefringeGreenHueLo = 40, ColorGradeBlending = 50,
                ColorGradeGlobalHue = 360, ColorGradeShadowLum = -100, SplitToningBalance = 0,
                SplitToningShadowSaturation = 30, CurveRefineSaturation = 100,
            },
        }).success)
        reject({ PerspectiveX = 101 }, "PerspectiveX must be a number from -100 to 100")
        reject({ ColorGradeGlobalHue = 361 }, "ColorGradeGlobalHue must be a number from 0 to 360")
        reject({ DefringePurpleAmount = 21 }, "DefringePurpleAmount must be a number from 0 to 20")
        reject({ AutoLateralCA = 2 }, "AutoLateralCA must be 0 or 1")
        reject({ OverrideLookVignette = 1 }, "OverrideLookVignette must be true or false")
        reject({ CameraProfile = 5 }, "Invalid value for develop setting CameraProfile")
        reject({ LensProfileSetup = "Bogus" }, "Invalid value for develop setting LensProfileSetup")
        reject({ CurveRefineSaturation = 150 }, "CurveRefineSaturation must be a number from 0 to 100")
        reject({ DefringePurpleHueLo = 90, DefringePurpleHueHi = 10 }, "DefringePurpleHueLo must be less than DefringePurpleHueHi")
        reject({ DefringeGreenHueLo = 60, DefringeGreenHueHi = 60 }, "DefringeGreenHueLo must be less than DefringeGreenHueHi")
        reject({ ColorGradeShadowHue = 200 }, "ColorGradeShadowHue")
    end)

    it("accepts values at the limits", function()
        local p = helper.fakePhoto({ id = "1", path = "/1.jpg" })
        local Handler = select(2, setup({ photos = { p } }))
        local r = Handler.setDevelopSettings({
            photo_id = "1",
            settings = {
                Exposure2012 = 5, Contrast2012 = -100, WhiteBalance = "As Shot", ConvertToGrayscale = true,
                CropTop = 0, CropBottom = 1, ToneCurveName2012 = "Linear",
                IncrementalTemperature = 100, IncrementalTint = -100,
            },
        })
        assert.is_true(r.success)
        assert.are.equal("As Shot", p:getRawMetadata("__appliedSettings").WhiteBalance)
    end)

    it("writes a nonzero incremental white balance as Custom unless WhiteBalance is given", function()
        local cases = {
            { { IncrementalTemperature = 40 }, "Custom" },
            { { IncrementalTint = -5 }, "Custom" },
            { { IncrementalTemperature = 0, IncrementalTint = 0 }, nil },
            { { IncrementalTemperature = 40, WhiteBalance = "Auto" }, "Auto" },
            { { Exposure2012 = 1 }, nil },
        }
        for _, case in ipairs(cases) do
            local p = helper.fakePhoto({ id = "1", path = "/1.jpg" })
            local Handler = select(2, setup({ photos = { p } }))
            Handler.setDevelopSettings({ photo_id = "1", settings = case[1] })
            assert.are.equal(case[2], p:getRawMetadata("__appliedSettings").WhiteBalance)
        end
        assert.is_nil(cases[1][1].WhiteBalance)
    end)

    it("writes each items entry with a nonzero incremental white balance as Custom", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/1.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/2.jpg" })
        local Handler = select(2, setup({ photos = { p1, p2 } }))
        Handler.setDevelopSettings({ items = {
            { photo_id = "1", settings = { IncrementalTint = 30 } },
            { photo_id = "2", settings = { Exposure2012 = 0.5 } },
        } })
        assert.are.same({ IncrementalTint = 30, WhiteBalance = "Custom" }, p1:getRawMetadata("__appliedSettings"))
        assert.are.same({ Exposure2012 = 0.5 }, p2:getRawMetadata("__appliedSettings"))
    end)
end)

describe("HandlerDevelop incremental white balance in copies and presets", function()
    local function source()
        return helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = {
            WhiteBalance = "Auto", IncrementalTemperature = 9, IncrementalTint = 0, Exposure2012 = 1,
        } })
    end

    it("copies listed incremental keys as Custom white balance", function()
        local target = helper.fakePhoto({ id = "11", path = "/t.jpg" })
        local Handler = select(2, setup({ photos = { source(), target } }))
        Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11" },
            settings = { "IncrementalTemperature", "IncrementalTint" } })
        assert.are.same({ IncrementalTemperature = 9, IncrementalTint = 0, WhiteBalance = "Custom" },
            target:getRawMetadata("__appliedSettings"))
    end)

    it("keeps the source WhiteBalance when it is listed", function()
        local target = helper.fakePhoto({ id = "11", path = "/t.jpg" })
        local Handler = select(2, setup({ photos = { source(), target } }))
        Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11" },
            settings = { "WhiteBalance", "IncrementalTemperature" } })
        assert.are.same({ IncrementalTemperature = 9, WhiteBalance = "Auto" },
            target:getRawMetadata("__appliedSettings"))
    end)

    it("captures listed incremental keys in a preset as Custom white balance", function()
        local _, Handler, state = setup({ photos = { source() } })
        Handler.createDevelopPreset({ photo_id = "10", preset_name = "Warm v1",
            settings = { "IncrementalTemperature" } })
        assert.are.same({ IncrementalTemperature = 9, WhiteBalance = "Custom" },
            state.pluginPresets[1]:getSetting())
    end)
end)

describe("HandlerDevelop.copyDevelopSettings guards", function()
    local function photos()
        return {
            helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = {
                Exposure2012 = 1, orientation = "BC", MaskGroupBasedCorrections = { { What = "Correction" } },
            } }),
            helper.fakePhoto({ id = "11", path = "/t.jpg", developSettings = { orientation = "DC" } }),
        }
    end

    it("refuses source masks that fail the guarded format check", function()
        local Handler = select(2, setup({
            photos = photos(),
            guardedMaskWrite = { preflight = function() error("a color range needs exactly one PointModels entry", 0) end },
        }))
        local ok, err = pcall(Handler.copyDevelopSettings, { source_id = "10", target_ids = { "11" } })
        assert.is_false(ok)
        assert.truthy(tostring(err):find("exactly one PointModels entry", 1, true))
    end)

    it("does not preview or copy the source's orientation", function()
        local Handler = select(2, setup({ photos = photos() }))
        local preview = Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11" }, dry_run = true })
        assert.is_nil(preview.setting_totals.orientation)
    end)
end)

describe("HandlerDevelop.copyDevelopSettings", function()
    it("names the history step on every target", function()
        local source = helper.fakePhoto({ id = "10", developSettings = { Exposure2012 = 1 } })
        local first = helper.fakePhoto({ id = "11" })
        local second = helper.fakePhoto({ id = "12" })
        local _, Handler = setup({ photos = { source, first, second } })

        Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11", "12" } })

        for _, photo in ipairs({ first, second }) do
            assert.are.equal("Copy Develop Settings", photo:getRawMetadata("__appliedHistoryName"))
            assert.is_nil(photo:getRawMetadata("__appliedFlattenAutoNow"))
        end
        assert.is_nil(source:getRawMetadata("__appliedHistoryName"))
    end)

    it("resolves targets OUTSIDE the write-access gate", function()
        local source = helper.fakePhoto({
            id = "10", path = "/s.jpg",
            developSettings = { Exposure2012 = 1.0 },
        })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg" })
        local catalog, Handler = setup({ photos = { source, t1 } })

        Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11" } })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("resolves the source OUTSIDE the read-access gate", function()
        local source = helper.fakePhoto({
            id = "10", path = "/s.jpg",
            developSettings = { Exposure2012 = 1.0 },
        })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg" })
        local catalog, Handler = setup({ photos = { source, t1 } })

        Handler.copyDevelopSettings({ source_id = "/s.jpg", target_ids = { "11" } })

        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("copies all settings from source to targets", function()
        local source = helper.fakePhoto({
            id = "10", path = "/s.jpg",
            developSettings = { Exposure2012 = 1.0, Contrast2012 = 25, WhiteBalance = "Custom" },
        })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg" })
        local t2 = helper.fakePhoto({ id = "12", path = "/t2.jpg" })
        local _, Handler = setup({ photos = { source, t1, t2 } })

        local r = Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11", "12" } })

        assert.is_true(r.success)
        assert.are.equal(2, r.copied)
        assert.is_nil(r.source)
        assert.is_nil(r.message)
        assert.are.same(
            { Exposure2012 = 1.0, Contrast2012 = 25, WhiteBalance = "Custom" },
            t1.getRawMetadata(t1, "__appliedSettings")
        )
        assert.are.same(
            { Exposure2012 = 1.0, Contrast2012 = 25, WhiteBalance = "Custom" },
            t2.getRawMetadata(t2, "__appliedSettings")
        )
    end)

    it("filters by settings whitelist", function()
        local source = helper.fakePhoto({
            id = "20", path = "/s.jpg",
            developSettings = { Exposure2012 = 0.5, Contrast2012 = 10, Saturation = 20 },
        })
        local target = helper.fakePhoto({ id = "21", path = "/t.jpg" })
        local _, Handler = setup({ photos = { source, target } })

        Handler.copyDevelopSettings({
            source_id = "20",
            target_ids = { "21" },
            settings = { "Exposure2012", "Saturation" },
        })

        local applied = target.getRawMetadata(target, "__appliedSettings")
        assert.are.equal(0.5, applied.Exposure2012)
        assert.are.equal(20, applied.Saturation)
        assert.is_nil(applied.Contrast2012)
    end)

    it("copies HSL settings by whitelist", function()
        local source = helper.fakePhoto({
            id = "22", path = "/s.jpg",
            developSettings = {
                Exposure2012 = 0.5,
                HueAdjustmentOrange = -12,
                SaturationAdjustmentOrange = 18,
                LuminanceAdjustmentOrange = 7,
            },
        })
        local target = helper.fakePhoto({ id = "23", path = "/t.jpg" })
        local _, Handler = setup({ photos = { source, target } })

        Handler.copyDevelopSettings({
            source_id = "22",
            target_ids = { "23" },
            settings = { "HueAdjustmentOrange", "SaturationAdjustmentOrange", "LuminanceAdjustmentOrange" },
        })

        assert.are.same({
            HueAdjustmentOrange = -12,
            SaturationAdjustmentOrange = 18,
            LuminanceAdjustmentOrange = 7,
        }, target.getRawMetadata(target, "__appliedSettings"))
    end)

    it("recomputes AI masks on each target when the copy carries them", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
        local t1 = aiTarget({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local t2 = aiTarget({ id = "12", path = "/t2.jpg", aiUpdate = "ok" })
        local catalog, Handler = setup({ photos = { source, t1, t2 } })

        local r = Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11", "12" } })

        assert.are.equal(2, r.copied)
        assert.are.equal(2, r.ai_updated)
        assert.are.same({}, r.ai_update_failed)
        assert.are.same(AI_MASK_SETTINGS, t1.getRawMetadata(t1, "__aiUpdateAfterSettings"))
        assert.are.equal(1, t2.getRawMetadata(t2, "__aiUpdateCalls"))
        assert.are.equal(2, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("drops the source's computed AI mask data so each target recomputes its own", function()
        local sourceSettings = {
            Exposure2012 = 1.0,
            MaskGroupBasedCorrections = {
                {
                    CorrectionName = "Mask 1",
                    CorrectionMasks = {
                        {
                            What = "Mask/Image",
                            MaskSubType = 1,
                            Origin = "619,0",
                            MaskDigest = "mask-digest",
                            InputDigest = "input-digest",
                            LocalInputDigest = "local-digest",
                        },
                        { What = "Mask/Gradient", MaskDigest = "kept-on-geometry-masks" },
                    },
                },
            },
        }
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = sourceSettings })
        local t1 = aiTarget({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local _, Handler = setup({ photos = { source, t1 } })

        Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11" } })

        local applied = t1.getRawMetadata(t1, "__appliedSettings")
        assert.are.equal(1.0, applied.Exposure2012)
        assert.are.same({
            { What = "Mask/Image", MaskSubType = 1, Origin = "619,0" },
            { What = "Mask/Gradient", MaskDigest = "kept-on-geometry-masks" },
        }, applied.MaskGroupBasedCorrections[1].CorrectionMasks)
        assert.are.equal("Mask 1", applied.MaskGroupBasedCorrections[1].CorrectionName)
        assert.are.equal("mask-digest", sourceSettings.MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskDigest)
    end)

    it("lists targets whose AI mask recompute failed", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
        local t1 = aiTarget({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local t2 = aiTarget({ id = "12", path = "/t2.jpg", aiUpdate = "fail" })
        local _, Handler = setup({ photos = { source, t1, t2 } })

        local r = Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11", "12" } })

        assert.is_true(r.success)
        assert.are.equal(2, r.copied)
        assert.are.equal(1, r.ai_updated)
        assert.are.same({ "12" }, r.ai_update_failed)
    end)

    it("does not touch AI settings when the copy has no AI masks", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = { Exposure2012 = 1.0 } })
        local t1 = aiTarget({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local catalog, Handler = setup({ photos = { source, t1 } })

        local r = Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11" } })

        assert.are.equal(0, r.ai_updated)
        assert.is_nil(t1.getRawMetadata(t1, "__aiUpdateCalls"))
        assert.are.equal(1, catalog.getWriteAccessCount())
    end)

    it("does not touch AI settings when the whitelist drops the masks", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
        local t1 = aiTarget({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local _, Handler = setup({ photos = { source, t1 } })

        local r = Handler.copyDevelopSettings({
            source_id = "10", target_ids = { "11" }, settings = { "Exposure2012" },
        })

        assert.are.equal(0, r.ai_updated)
        assert.is_nil(t1.getRawMetadata(t1, "__aiUpdateCalls"))
    end)

    it("behaves as before when Lightroom has no updateAISettings", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg" })
        local catalog, Handler = setup({ photos = { source, t1 } })

        local r = Handler.copyDevelopSettings({ source_id = "10", target_ids = { "11" } })

        assert.is_true(r.success)
        assert.are.equal(1, r.copied)
        assert.are.equal(0, r.ai_updated)
        assert.is_truthy(r.message:find("13.3", 1, true))
        assert.are.equal(1, catalog.getWriteAccessCount())
    end)

    it("errors when source missing", function()
        local _, Handler = setup({ photos = {} })
        assert.has_error(function()
            Handler.copyDevelopSettings({ source_id = "missing", target_ids = { "t" } })
        end)
    end)

    it("requires source_id and target_ids", function()
        local catalog, Handler = setup({})
        assert.has_error(function() Handler.copyDevelopSettings({ target_ids = { "t" } }) end)
        assert.has_error(function() Handler.copyDevelopSettings({ source_id = "s" }) end)
        assert.has_error(function() Handler.copyDevelopSettings({ source_id = "s", target_ids = {} }) end)
        assert.has_error(function() Handler.copyDevelopSettings({ source_id = "s", target_ids = { "" } }) end)
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)

    it("rejects invalid settings whitelist before catalog access", function()
        local source = helper.fakePhoto({
            id = "20", path = "/s.jpg",
            developSettings = { Exposure2012 = 0.5 },
        })
        local target = helper.fakePhoto({ id = "21", path = "/t.jpg" })
        local catalog, Handler = setup({ photos = { source, target } })

        assert.has_error(function()
            Handler.copyDevelopSettings({
                source_id = "20",
                target_ids = { "21" },
                settings = { "UnsupportedSetting" },
            })
        end)

        assert.are.equal(0, catalog.getReadAccessCount())
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)
end)

describe("HandlerDevelop.setDevelopSettings", function()
    it("refuses shared paths in both single edits and per-photo batches before the write gate", function()
        local copy = helper.fakePhoto({ id = "2", path = "/a.jpg" })
        local master = helper.fakePhoto({ id = "1", path = "/a.jpg", virtualCopies = { copy } })
        copy:setRawMetadata("masterPhoto", master)
        local catalog, Handler = setup({ photos = { master, copy } })
        local ambiguous = { photo_id = "/a.jpg", settings = { Exposure2012 = 1 } }
        local explicit = { photo_id = "1", settings = { Exposure2012 = 2 } }
        for _, args in ipairs({ ambiguous, { items = { explicit, ambiguous } } }) do
            local ok, err = pcall(Handler.setDevelopSettings, args)
            assert.is_false(ok)
            assert.truthy(err:find("Candidate IDs (master first): 1, 2", 1, true))
            assert.are.equal(0, catalog.getWriteAccessCount())
        end
    end)

    it("names the history step", function()
        local photo = helper.fakePhoto({ id = "1" })
        local _, Handler = setup({ photos = { photo } })

        Handler.setDevelopSettings({ photo_id = "1", settings = { Exposure2012 = 0.5 } })

        assert.are.equal("Set Develop Settings", photo:getRawMetadata("__appliedHistoryName"))
        assert.is_nil(photo:getRawMetadata("__appliedFlattenAutoNow"))
    end)

    it("resolves the photo OUTSIDE the write-access gate", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ photos = { p } })

        Handler.setDevelopSettings({ photo_id = "1", settings = { Exposure2012 = 0.5 } })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("applies settings to the photo", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })

        local r = Handler.setDevelopSettings({
            photo_id = "1",
            settings = { Exposure2012 = 0.75, Contrast2012 = 15 },
        })

        assert.is_true(r.success)
        assert.are.same(
            { Exposure2012 = 0.75, Contrast2012 = 15 },
            p.getRawMetadata(p, "__appliedSettings")
        )
    end)

    it("applies HSL settings to the photo", function()
        local p = helper.fakePhoto({ id = "2", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })

        local r = Handler.setDevelopSettings({
            photo_id = "2",
            settings = {
                HueAdjustmentRed = -5,
                SaturationAdjustmentOrange = -20,
                LuminanceAdjustmentYellow = 12,
            },
        })

        assert.is_true(r.success)
        assert.are.same({
            HueAdjustmentRed = -5,
            SaturationAdjustmentOrange = -20,
            LuminanceAdjustmentYellow = 12,
        }, p.getRawMetadata(p, "__appliedSettings"))
    end)

    it("applies RGB composite and per-channel point curves", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })
        local composite = { 0, 0, 64, 48, 192, 210, 255, 255 }
        local red = { 0, 4, 128, 132, 255, 250 }

        local r = Handler.setDevelopSettings({
            photo_id = "1",
            settings = {
                ToneCurveName2012 = "Custom",
                ToneCurvePV2012 = composite,
                ToneCurvePV2012Red = red,
            },
        })

        assert.is_true(r.success)
        local applied = p.getRawMetadata(p, "__appliedSettings")
        assert.are.same(composite, applied.ToneCurvePV2012)
        assert.are.same(red, applied.ToneCurvePV2012Red)
    end)

    it("errors when photo not found", function()
        local _, Handler = setup({ photos = {} })
        assert.has_error(function()
            Handler.setDevelopSettings({ photo_id = "missing", settings = { Exposure2012 = 1 } })
        end)
    end)

    it("requires photo_id and settings table", function()
        local catalog, Handler = setup({})
        assert.has_error(function() Handler.setDevelopSettings({ settings = {} }) end)
        assert.has_error(function() Handler.setDevelopSettings({ photo_id = "1" }) end)
        assert.has_error(function() Handler.setDevelopSettings({ photo_id = "1", settings = "not-a-table" }) end)
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)

    it("rejects unsupported setting keys before catalog write", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ photos = { p } })

        assert.has_error(function()
            Handler.setDevelopSettings({
                photo_id = "1",
                settings = { UnsupportedSetting = 1 },
            })
        end)

        assert.are.equal(0, catalog.getWriteAccessCount())
        assert.is_nil(p.getRawMetadata(p, "__appliedSettings"))
    end)

    it("rejects unsupported setting values before catalog write", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ photos = { p } })

        assert.has_error(function()
            Handler.setDevelopSettings({
                photo_id = "1",
                settings = { Exposure2012 = { nested = true } },
            })
        end)

        assert.are.equal(0, catalog.getWriteAccessCount())
        assert.is_nil(p.getRawMetadata(p, "__appliedSettings"))
    end)

    it("rejects malformed point curves before catalog write", function()
        local invalidCurves = {
            { 0, 0, 128, 120, 255 },
            { 0, 0, 128, 120, 100, 150, 255, 255 },
            { 0, 0, 255, 300 },
            { 10, 0, 255, 255 },
            { 0, 0, 240, 255 },
            { 0, 0, 128.5, 120, 255, 255 },
        }

        for _, curve in ipairs(invalidCurves) do
            local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
            local catalog, Handler = setup({ photos = { p } })

            assert.has_error(function()
                Handler.setDevelopSettings({
                    photo_id = "1",
                    settings = { ToneCurvePV2012 = curve },
                })
            end)

            assert.are.equal(0, catalog.getWriteAccessCount())
            assert.is_nil(p.getRawMetadata(p, "__appliedSettings"))
        end
    end)
end)

describe("HandlerDevelop.setDevelopSettings items", function()
    local function two()
        local a = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local b = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local catalog, Handler = setup({ photos = { a, b } })
        return catalog, Handler, a, b
    end

    it("applies each photo's own settings in one write and reports missing ids", function()
        local catalog, Handler, a, b = two()

        local r = Handler.setDevelopSettings({ items = {
            { photo_id = "1", settings = { Exposure2012 = 0.5 } },
            { photo_id = 2, settings = { Contrast2012 = 15, Temperature = 5200 } },
            { photo_id = "ghost", settings = { Exposure2012 = 1 } },
            { photo_id = 999, settings = { Exposure2012 = 1 } },
        } })

        assert.are.same({ success = true, applied = 2, missing = { "ghost", "999" } }, r)
        assert.are.same({ Exposure2012 = 0.5 }, a:getRawMetadata("__appliedSettings"))
        assert.are.same({ Contrast2012 = 15, Temperature = 5200 }, b:getRawMetadata("__appliedSettings"))
        assert.are.equal("Set Develop Settings", b:getRawMetadata("__appliedHistoryName"))
        assert.are.equal(1, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("writes nothing when any item is invalid", function()
        local catalog, Handler, a = two()

        local ok, err = pcall(Handler.setDevelopSettings, { items = {
            { photo_id = "1", settings = { Exposure2012 = 0.5 } },
            { photo_id = "2", settings = { Exposure2012 = 9 } },
        } })

        assert.is_false(ok)
        assert.truthy(tostring(err):find("items.1: Develop setting Exposure2012 must be a number from -5 to 5", 1, true),
            tostring(err))
        assert.are.equal(0, catalog.getWriteAccessCount())
        assert.is_nil(a:getRawMetadata("__appliedSettings"))
    end)

    it("refuses mixed forms, repeats, aliases of one photo and bad sizes", function()
        local catalog, Handler = two()
        local item = { photo_id = "1", settings = { Exposure2012 = 0 } }
        local many = {}
        for i = 1, 101 do many[i] = { photo_id = tostring(i), settings = { Exposure2012 = 0 } } end
        local cases = {
            { { items = { item }, photo_id = "1" }, "not both" },
            { { items = { a = item } }, "items must contain 1 to 100 entries" },
            { { items = { item }, settings = { Exposure2012 = 0 } }, "not both" },
            { { items = {} }, "items must contain 1 to 100 entries" },
            { { items = many }, "items must contain 1 to 100 entries" },
            { { items = { item, { photo_id = 1, settings = { Exposure2012 = 1 } } } }, "items.1.photo_id repeats" },
            { { items = { item, { photo_id = "/a.jpg", settings = { Exposure2012 = 1 } } } }, "items.1 names the same photo as items.0" },
            { { items = { "x" } }, "items.0 must be an object" },
            { { items = { { photo_id = "1" } } }, "items.0: settings is required" },
        }
        for _, case in ipairs(cases) do
            local ok, err = pcall(Handler.setDevelopSettings, case[1])
            assert.is_false(ok)
            assert.truthy(tostring(err):find(case[2], 1, true), tostring(err))
        end
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)

    it("opens no write when no photo is found", function()
        local catalog, Handler = two()

        local r = Handler.setDevelopSettings({ items = { { photo_id = "ghost", settings = { Exposure2012 = 1 } } } })

        assert.are.same({ success = true, applied = 0, missing = { "ghost" } }, r)
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)
end)

-- Develop module fake for applyDenoise: one active photo, an Enhance panel per photo.
-- Photo spec: id, denoise (current amount, or nil for none), enabled (false = Denoise
-- unavailable), panel (override the panel state, e.g. a stale one).
local function denoiseSetup(opts)
    local photos, panels, outside, settingsOf = {}, {}, {}, {}
    local function saveDenoise(photo, amount)
        if opts.notSaved then return end
        settingsOf[photo].FilterList = { Filters = { { Name = "Enhance", CompressedSettings = "d" .. amount } } }
    end
    for _, spec in ipairs(opts.photos) do
        local settings = spec.settings or {}
        local p = helper.fakePhoto({ id = spec.id, path = "/" .. spec.id .. ".rw2", developSettings = settings })
        settingsOf[p] = settings
        if spec.denoise then
            settings.FilterList = { Filters = { { Name = "Enhance", CompressedSettings = "d" .. spec.denoise } } }
        end
        photos[#photos + 1] = p
        panels[p] = spec.panel or {
            denoiseEnabled = spec.enabled ~= false,
            denoiseState = spec.denoise ~= nil,
            denoiseAmount = spec.denoise or 50,
        }
        outside[p] = spec.outsideSource
    end
    local active = not opts.nothingSelected and photos[1] or nil
    local module = "library"
    local sources = { "folder" }
    local dropNextSelection = false
    local autoSelectPending = false
    local clock = { now = 0 }
    local calls = {
        selections = {}, enhance = {}, amounts = {}, switched = 0, modules = {}, sources = {}, selectNone = 0,
    }
    local Handler
    local pendingAuto, pendingAutoWhiteBalance
    local controller = {
        resetAllDevelopAdjustments = function()
            if opts.resetError then error(opts.resetError) end
            calls.resets = calls.resets or {}
            calls.resets[#calls.resets + 1] = active.localIdentifier
            if opts.onReset then opts.onReset(clock) end
            if #calls.resets <= (opts.ignoredResets or 0) then return end
            local settings = settingsOf[active]
            for key in pairs(settings) do settings[key] = nil end
            for key, value in pairs(opts.resetDefaults or {}) do settings[key] = value end
        end,
        getEnhancePanelState = function()
            if module ~= "develop" or opts.panelUnavailable then return nil end
            if not active then return { denoiseEnabled = false } end
            -- Lightroom returns a fresh copy of the panel state on every call.
            local copy = {}
            for k, v in pairs(panels[active]) do copy[k] = v end
            return copy
        end,
        setEnhance = function(name, on, amount)
            if opts.enhanceError then error(opts.enhanceError) end
            calls.enhance[#calls.enhance + 1] = { id = active.localIdentifier, name = name, on = on, amount = amount }
            if opts.onEnhance then opts.onEnhance(Handler, clock) end
            if opts.enhanceIgnored then return end
            if name == "rawDetails" then
                if opts.rawDetailsDropped and #calls.enhance <= opts.rawDetailsDropped then return end
                settingsOf[active].FilterList = { Filters = { { Name = "Enhance", Title = "Raw Details",
                    CompressedSettings = "r" } } }
                return
            end
            panels[active].denoiseState, panels[active].denoiseAmount = on, amount
            saveDenoise(active, amount)
        end,
        changeDenoiseAmount = function(amount)
            calls.amounts[#calls.amounts + 1] = { id = active.localIdentifier, amount = amount }
            panels[active].denoiseAmount = amount
            saveDenoise(active, amount)
        end,
    }
    controller.setAutoTone = function()
        if opts.autoError then error(opts.autoError) end
        if opts.onAuto then opts.onAuto(Handler, clock) end
        if opts.autoDelay then
            pendingAuto = { photo = active, at = clock.now + opts.autoDelay }
        elseif not opts.autoUnchanged then
            settingsOf[active].Exposure2012 = 1.25
        end
        calls.autoTone = (calls.autoTone or 0) + 1
    end
    controller.setAutoWhiteBalance = function()
        if opts.autoWhiteBalanceDelay then
            pendingAutoWhiteBalance = { photo = active, at = clock.now + opts.autoWhiteBalanceDelay }
        elseif not opts.autoUnchanged then
            settingsOf[active].Temperature = 5200
            settingsOf[active].Tint = 12
        end
        calls.autoWhiteBalance = (calls.autoWhiteBalance or 0) + 1
    end
    if opts.beforeLrC15 then controller.getEnhancePanelState = nil end
    local view = {
        getCurrentModuleName = function() return module end,
        switchToModule = function(name)
            module = name
            calls.switched = calls.switched + 1
            calls.modules[#calls.modules + 1] = name
        end,
    }
    local tasks = {
        pcall = pcall,
        sleep = function(seconds)
            clock.now = clock.now + seconds
            if pendingAuto and clock.now >= pendingAuto.at then
                settingsOf[pendingAuto.photo].Exposure2012 = 1.25
                pendingAuto = nil
            end
            if pendingAutoWhiteBalance and clock.now >= pendingAutoWhiteBalance.at then
                settingsOf[pendingAutoWhiteBalance.photo].Temperature = 5200
                settingsOf[pendingAutoWhiteBalance.photo].Tint = 12
                pendingAutoWhiteBalance = nil
            end
            if autoSelectPending then
                autoSelectPending = false
                active = photos[1]
            end
            if opts.onSleep then
                local photo = opts.onSleep(seconds, photos)
                if photo then active = photo end
            end
        end,
    }
    local selection = {
        selectNone = function()
            active = nil
            calls.selectNone = calls.selectNone + 1
        end,
    }
    local catalog
    catalog, Handler = setup({
        photos = photos,
        developController = controller,
        applicationView = view,
        tasks = tasks,
        date = { currentTime = function() return clock.now end },
        selection = selection,
    })
    local recordSelection = catalog.setSelectedPhotos
    catalog.setSelectedPhotos = function(self, photo, selected)
        recordSelection(self, photo, selected)
        if dropNextSelection then
            dropNextSelection = false
            return
        end
        if outside[photo] and sources[1] ~= catalog.kAllPhotos then return end
        active = photo
        calls.selections[#calls.selections + 1] = photo.localIdentifier
    end
    catalog.getTargetPhoto = function() return active end
    catalog.kAllPhotos = "all photographs"
    catalog.getActiveSources = function() return sources end
    catalog.setActiveSources = function(_, newSources)
        sources = newSources
        calls.sources[#calls.sources + 1] = newSources[1]
        dropNextSelection = opts.dropSelectionAfterSourceSwitch or false
        autoSelectPending = opts.autoSelectAfterSourceSwitch or false
    end
    return Handler, calls, photos, clock
end

local function errorOf(fn)
    local ok, err = pcall(fn)
    assert.is_false(ok)
    return tostring(err)
end

describe("HandlerDevelop.resetDevelopAdjustments", function()
    it("resets unique photos and skips missing and duplicate ids", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })
        local result = Handler.resetDevelopAdjustments({ photo_ids = { "1", "404", "1", "2" }, confirm = true })
        assert.is_true(result.success)
        assert.are.same({ "1", "2" }, calls.resets)
        assert.are.equal(2, result.reset)
        assert.are.equal(2, result.skipped)
        assert.are.equal("photo not found", result.results[2].reason)
        assert.are.equal("duplicate", result.results[3].reason)
        assert.are.equal("library", calls.modules[#calls.modules])
        assert.are.equal("1", calls.selections[#calls.selections])
    end)

    local function editedSettings()
        return {
            CropLeft = 0.1, CropTop = 0, CropRight = 0.9, CropBottom = 1, HasCrop = true,
            PerspectiveUpright = 1, Contrast2012 = 6, Highlights2012 = -55, Temperature = 5200,
            MaskGroupBasedCorrections = { { What = "Correction" } },
        }
    end

    it("verifies that the reset cleared the edits", function()
        local settings = editedSettings()
        local Handler, calls = denoiseSetup({ photos = { { id = "1", settings = settings } } })
        local result = Handler.resetDevelopAdjustments({ photo_ids = { "1" }, confirm = true })
        assert.is_true(result.success)
        assert.are.same({ reset = 1, unchanged = 0 }, { reset = result.reset, unchanged = result.unchanged })
        assert.are.equal("reset", result.results[1].status)
        assert.are.same({ "1" }, calls.resets)
        assert.is_nil(next(settings))
    end)

    it("reopens the photo and resets again when the first reset changes nothing", function()
        local settings = editedSettings()
        local Handler, calls = denoiseSetup({ photos = { { id = "1", settings = settings } }, ignoredResets = 1 })
        local result = Handler.resetDevelopAdjustments({ photo_ids = { "1" }, confirm = true })
        assert.is_true(result.success)
        assert.are.equal("reset", result.results[1].status)
        assert.are.same({ "1", "1" }, calls.resets)
        assert.is_nil(settings.CropLeft)
    end)

    it("reports unchanged and fails when Lightroom keeps the edits", function()
        local Handler, calls = denoiseSetup({
            photos = { { id = "1", settings = editedSettings() }, { id = "2", settings = editedSettings() } },
            ignoredResets = 2,
        })
        local result = Handler.resetDevelopAdjustments({ photo_ids = { "1", "2" }, confirm = true })
        assert.is_false(result.success)
        assert.is_true(result.complete)
        assert.are.equal(1, result.unchanged)
        assert.are.equal(1, result.reset)
        assert.are.same({
            id = "1", status = "unchanged",
            reason = "Lightroom kept Crop, PerspectiveUpright, Contrast2012, Highlights2012, Masks",
        }, result.results[1])
        assert.are.equal("reset", result.results[2].status)
        assert.are.same({ "1", "1", "2" }, calls.resets)
    end)

    it("counts a photo already at its defaults as reset", function()
        local Handler, calls = denoiseSetup({
            photos = { { id = "1", settings = {
                Exposure2012 = 0, CropLeft = 0, CropRight = 1, HasCrop = false, PerspectiveScale = 100,
                ConvertToGrayscale = false, MaskGroupBasedCorrections = {},
                Temperature = 5600, LensProfileEnable = 1, SharpenRadius = 1,
            } } },
            ignoredResets = 2,
        })
        local result = Handler.resetDevelopAdjustments({ photo_ids = { "1" }, confirm = true })
        assert.is_true(result.success)
        assert.are.equal("reset", result.results[1].status)
        assert.are.same({ "1" }, calls.resets)
    end)

    it("counts a slider moved to another Raw Defaults value as reset", function()
        local Handler, calls = denoiseSetup({
            photos = { { id = "1", settings = { Contrast2012 = 30, ConvertToGrayscale = true } } },
            resetDefaults = { Contrast2012 = 10 },
        })
        local result = Handler.resetDevelopAdjustments({ photo_ids = { "1" }, confirm = true })
        assert.is_true(result.success)
        assert.are.same({ "1" }, calls.resets)
    end)

    it("returns the unprocessed ids when the budget expires", function()
        local Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2" }, { id = "3" } },
            onReset = function(clock) clock.now = 240 end,
        })
        local result = Handler.resetDevelopAdjustments({ photo_ids = { "1", "2", "3" }, confirm = true })
        assert.is_false(result.complete)
        assert.are.same({ "1" }, calls.resets)
        assert.are.same({ "2", "3" }, result.remaining_ids)
    end)

    it("reports reset failures and restores the view", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, resetError = "reset refused" })
        local result = Handler.resetDevelopAdjustments({ photo_ids = { "1" }, confirm = true })
        assert.is_false(result.success)
        assert.are.equal(1, result.failed)
        assert.matches("reset refused", result.results[1].reason)
        assert.are.equal("library", calls.modules[#calls.modules])
    end)

    it("requires explicit confirmation before changing photos", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } } })
        for _, args in ipairs({ { photo_ids = { "1" } }, { photo_ids = { "1" }, confirm = false } }) do
            assert.matches("confirm must be true", errorOf(function() Handler.resetDevelopAdjustments(args) end))
        end
        assert.is_nil(calls.resets)
        assert.are.equal(0, calls.switched)
    end)

    it("returns all ids when canceled before opening Develop", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } } })
        local result = Handler.resetDevelopAdjustments({ photo_ids = { "1" }, confirm = true }, {
            isCanceled = function() return true end,
        })
        assert.are.same({ "1" }, result.remaining_ids)
        assert.is_nil(calls.resets)
        assert.are.equal(0, calls.switched)
    end)
end)

describe("HandlerDevelop.applyRawDetails", function()
    it("stops at its own time budget and returns the ids it did not reach", function()
        local Handler = denoiseSetup({
            photos = { { id = "1" }, { id = "2" }, { id = "3" } },
            onEnhance = function(_, clock) clock.now = clock.now + 50 end,
        })

        local r = Handler.applyRawDetails({ photo_ids = { "1", "2", "3" } })

        assert.are.equal(2, r.applied)
        assert.is_false(r.complete)
        assert.is_false(r.success)
        assert.are.same({ "3" }, r.remaining_ids)
    end)

    it("turns it on per photo, leaves enhanced photos alone and skips non-raw", function()
        local Handler, calls = denoiseSetup({ photos = {
            { id = "1" }, { id = "2", denoise = 40 }, { id = "3", enabled = false },
        } })
        local r = Handler.applyRawDetails({ photo_ids = { "1", "2", "3", "404" } })
        assert.is_true(r.success)
        assert.are.same({ 1, 1, 2, 0 }, { r.applied, r.unchanged, r.skipped, r.failed })
        assert.are.same({ { id = "1", name = "rawDetails", on = true } }, calls.enhance)
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.equal(1, Handler.applyRawDetails({ photo_ids = { "1" } }).unchanged)
    end)

    it("retries a dropped request once and then reports failure", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, rawDetailsDropped = 1 })
        assert.are.equal(1, Handler.applyRawDetails({ photo_ids = { "1" } }).applied)
        assert.are.equal(2, #calls.enhance)
        Handler, calls = denoiseSetup({ photos = { { id = "1" } }, rawDetailsDropped = 9 })
        local r = Handler.applyRawDetails({ photo_ids = { "1" } })
        assert.is_false(r.success)
        assert.are.equal("Lightroom did not save Raw Details for this photo", r.results[1].reason)
        assert.are.equal(2, #calls.enhance)
    end)

    it("stops on cancel and returns the rest", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })
        local r = Handler.applyRawDetails({ photo_ids = { "1", "2" } },
            { isCanceled = function() return #calls.enhance >= 1 end, report = function() end })
        assert.is_false(r.complete)
        assert.are.same({ "2" }, r.remaining_ids)
    end)

    it("names the minimum version", function()
        local Handler = denoiseSetup({ photos = { { id = "1" } }, beforeLrC15 = true })
        assert.matches("15.3 or later", errorOf(function() Handler.applyRawDetails({ photo_ids = { "1" } }) end))
    end)
end)

describe("HandlerDevelop.applyDenoise", function()
    it("cancel keeps completed denoise and restores the module and selection", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" }, { id = "3" } } })
        local context = { isCanceled = function() return #calls.enhance >= 1 end, report = function() end }

        local r = Handler.applyDenoise({ photo_ids = { "1", "2", "3" }, amount = 45 }, context)

        assert.are.equal(1, r.applied)
        assert.is_false(r.complete)
        assert.are.same({ "2", "3" }, r.remaining_ids)
        assert.are.same({ { id = "1", name = "denoise", on = true, amount = 45 } }, calls.enhance)
        assert.are.same({ "develop", "library" }, calls.modules)
    end)

    it("switches to Develop and applies Denoise one active photo at a time", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })

        local r = Handler.applyDenoise({ photo_ids = { "1", "2" }, amount = 45 })

        assert.is_true(r.success)
        assert.is_true(r.complete)
        assert.are.equal(2, r.applied)
        assert.is_nil(r.amount)
        assert.truthy(r.message:find("Activity Center", 1, true))
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.same({
            { id = "1", name = "denoise", on = true, amount = 45 },
            { id = "2", name = "denoise", on = true, amount = 45 },
        }, calls.enhance)
        assert.is_nil(r.remaining_ids)
    end)

    it("rejects a second call while one is running and accepts calls afterwards", function()
        local nested
        local Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2" } },
            onEnhance = function(handler)
                if nested == nil then
                    nested = errorOf(function() handler.applyDenoise({ photo_ids = { "2" }, amount = 70 }) end)
                end
            end,
        })

        local r = Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 })

        assert.are.equal(1, r.applied)
        assert.truthy(nested:find("already running", 1, true))
        assert.are.same({ { id = "1", name = "denoise", on = true, amount = 30 } }, calls.enhance)
        assert.are.equal(1, Handler.applyDenoise({ photo_ids = { "2" }, amount = 70 }).applied)
    end)

    it("does not apply Denoise when another photo became active while the panel settled", function()
        local Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2" } },
            onSleep = function(seconds, photos)
                if seconds == 0.5 then return photos[2] end
            end,
        })

        local r = Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 })

        assert.is_false(r.success)
        assert.are.equal("failed", r.results[1].status)
        assert.truthy(r.results[1].reason:find("another photo became active", 1, true))
        assert.are.same({}, calls.enhance)
    end)

    it("reports an apply the panel never shows as failed", function()
        local Handler = denoiseSetup({ photos = { { id = "1" } }, enhanceIgnored = true })

        local r = Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 })

        assert.is_false(r.success)
        assert.are.equal(1, r.failed)
        assert.truthy(r.results[1].reason:find("did not show the new amount", 1, true))
    end)

    it("reports a change Lightroom shows but never saves as failed and puts the panel back", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2", denoise = 40 } }, notSaved = true })

        local r = Handler.applyDenoise({ photo_ids = { "1", "2" }, amount = 60 })

        assert.is_false(r.success)
        assert.are.equal(2, r.failed)
        assert.truthy(r.results[1].reason:find("did not save the change", 1, true))
        assert.truthy(r.results[2].reason:find("did not save the change", 1, true))
        assert.are.same({ { id = "2", amount = 60 }, { id = "2", amount = 40 } }, calls.amounts)
    end)

    it("stops at the time budget and returns the ids it did not reach", function()
        local Handler = denoiseSetup({
            photos = { { id = "1" }, { id = "2" }, { id = "3" }, { id = "4" } },
            onEnhance = function(_, clock) clock.now = clock.now + 100 end,
        })

        local r = Handler.applyDenoise({ photo_ids = { "1", "2", "3", "4", "404" }, amount = 30 })

        assert.are.equal(3, r.applied)
        assert.is_false(r.complete)
        assert.is_false(r.success)
        assert.are.same({ "4", "404" }, r.remaining_ids)
        assert.truthy(r.message:find("remaining_ids", 1, true))
    end)

    it("selects a photo outside the current source through All Photographs, then restores the view", function()
        local Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2", outsideSource = true }, { id = "3", outsideSource = true } },
            dropSelectionAfterSourceSwitch = true,
        })

        local r = Handler.applyDenoise({ photo_ids = { "2", "3" }, amount = 30 })

        assert.are.equal(2, r.applied)
        assert.are.same({ "all photographs", "folder" }, calls.sources)
        assert.are.same({ "2", "3", "1" }, calls.selections)
        assert.are.same({ "develop", "library" }, calls.modules)
    end)

    it("clears the selection again when nothing was selected", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, nothingSelected = true })

        assert.are.equal(1, Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 }).applied)
        assert.are.equal(1, calls.selectNone)
    end)

    it("clears the selection again after Lightroom auto-selects a photo in the restored source", function()
        local Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2", outsideSource = true } },
            nothingSelected = true,
            autoSelectAfterSourceSwitch = true,
        })

        assert.are.equal(1, Handler.applyDenoise({ photo_ids = { "2" }, amount = 30 }).applied)
        assert.are.same({ "all photographs", "folder" }, calls.sources)
        assert.are.equal(2, calls.selectNone)
    end)

    it("restores the view and releases the run when Develop fails to open", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, panelUnavailable = true })

        local err = errorOf(function() Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 }) end)

        assert.truthy(err:find("Develop module did not open", 1, true))
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.is_nil(errorOf(function() Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 }) end)
            :find("already running", 1, true))
    end)

    it("asks for Lightroom Classic 15 before touching Develop on older versions", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, beforeLrC15 = true })

        local err = errorOf(function() Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 }) end)

        assert.truthy(err:find("needs Lightroom Classic 15 or later", 1, true))
        assert.are.equal(0, calls.switched)
    end)

    it("puts the user's selection back unless restore_selection is false", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })
        Handler.applyDenoise({ photo_ids = { "2" }, amount = 30 })
        assert.are.same({ "2", "1" }, calls.selections)

        local Handler2, calls2 = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })
        Handler2.applyDenoise({ photo_ids = { "2" }, amount = 30, restore_selection = false })
        assert.are.same({ "2" }, calls2.selections)
    end)

    it("leaves photos at the amount alone and changes a different amount", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1", denoise = 30 }, { id = "2", denoise = 50 } } })

        local r = Handler.applyDenoise({ photo_ids = { "1", "2" }, amount = 30 })

        assert.are.equal(1, r.unchanged)
        assert.are.equal(1, r.amount_changed)
        assert.are.equal(50, r.results[2].previous_amount)
        assert.are.same({ { id = "2", amount = 30 } }, calls.amounts)
        assert.are.same({}, calls.enhance)
    end)

    it("trusts the photo's own settings over a panel still showing the previous photo", function()
        local stale = { denoiseEnabled = true, denoiseState = true, denoiseAmount = 30 }
        local Handler, calls = denoiseSetup({ photos = { { id = "1", panel = stale } } })

        local r = Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 })

        assert.are.equal(1, r.applied)
        assert.are.equal(1, #calls.enhance)
    end)

    it("skips missing photos and photos Denoise does not support", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1", enabled = false } } })

        local r = Handler.applyDenoise({ photo_ids = { "1", "404" }, amount = 40 })

        assert.are.equal(2, r.skipped)
        assert.are.equal("Denoise is not available for this photo", r.results[1].reason)
        assert.are.equal("photo not found", r.results[2].reason)
        assert.are.same({}, calls.enhance)
    end)

    it("reports a Develop error per photo and carries on", function()
        local Handler = denoiseSetup({ photos = { { id = "1" }, { id = "2" } }, enhanceError = "panel busy" })

        local r = Handler.applyDenoise({ photo_ids = { "1", "2" }, amount = 45 })

        assert.is_false(r.success)
        assert.are.equal(2, r.failed)
        assert.truthy(r.results[1].reason:find("panel busy", 1, true))
    end)

    it("validates amount, batch size and restore_selection before touching Develop", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } } })
        for _, bad in ipairs({ 0, 101, 30.5, "30" }) do
            local err = errorOf(function() Handler.applyDenoise({ photo_ids = { "1" }, amount = bad }) end)
            assert.truthy(err:find("amount must be an integer from 1 to 100", 1, true))
        end
        local many = {}
        for i = 1, 101 do many[i] = tostring(i) end
        assert.truthy(errorOf(function() Handler.applyDenoise({ photo_ids = many, amount = 30 }) end)
            :find("at most 100", 1, true))
        assert.truthy(errorOf(function()
            Handler.applyDenoise({ photo_ids = { "1" }, amount = 30, restore_selection = "no" })
        end):find("restore_selection must be a boolean", 1, true))
        assert.are.equal(0, calls.switched)
    end)
end)


local function processVersionSetup(opts)
    opts = opts or {}
    local photos = {
        helper.fakePhoto({ id = "1", path = "/1.raw", developSettings = opts.settings1 }),
        helper.fakePhoto({ id = "2", path = "/2.raw", developSettings = opts.settings2 }),
    }
    local active, selected, module, sources = photos[1], { photos[1] }, "library", { "folder" }
    local versions, calls, now = { [photos[1]] = opts.version1 or "Version 5", [photos[2]] = "Version 6" }, {}, 0
    local raws = { [photos[1]] = opts.raw1 or "11.0", [photos[2]] = "15.4" }
    local catalog, Handler = setup({
        photos = photos,
        runtime = opts.runtime,
        applicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(name) module = name end,
        },
        developController = {
            getProcessVersion = function()
                if opts.unknown then return "Unknown" end
                if opts.localized then return (versions[active]:gsub("Version ", "版本 ")) end
                return versions[active]
            end,
            setProcessVersion = function(version)
                calls[#calls + 1] = active.localIdentifier
                if opts.fail then error("version change failed") end
                if not opts.ignored then versions[active] = version end
                if opts.partial then raws[active] = "15.4" end
                now = now + (opts.cost or 0)
            end,
        },
        date = { currentTime = function() return now end },
        tasks = { pcall = pcall, sleep = function(seconds) now = now + seconds end },
    })
    if opts.fallback then
        for _, photo in ipairs(photos) do
            photo.getDevelopSettings = function() return { ProcessVersion = raws[photo] } end
            photo.applyDevelopSettings = function(_, settings)
                calls.photoWrites = (calls.photoWrites or 0) + 1
                if opts.fallbackFails then error("photo write failed") end
                if not opts.fallbackIgnored then
                    raws[photo] = settings.ProcessVersion
                    versions[photo] = raws[photo] == "15.4" and "Version 6" or "Version 5"
                end
            end
        end
    end
    catalog.getTargetPhoto = function() return active end
    catalog.getTargetPhotos = function() return selected end
    catalog.getActiveSources = function() return sources end
    catalog.setActiveSources = function(_, value) sources = value end
    catalog.setSelectedPhotos = function(_, photo, selection) active, selected = photo, selection end
    return Handler, calls, function() return module, active.localIdentifier, sources[1] end
end

describe("HandlerDevelop.setProcessVersion", function()
    it("rejects invalid versions and missing confirmation before opening Develop", function()
        local Handler, calls, view = processVersionSetup()
        for _, version in ipairs({ "Version 7", "2012" }) do
            assert.has_error(function()
                Handler.setProcessVersion({ photo_ids = { "1" }, version = version, confirm = true })
            end)
        end
        assert.has_error(function() Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6" }) end)
        assert.are.equal(0, #calls)
        assert.are.equal("library", view())
    end)

    it("reports previous and actual versions and leaves unchanged photos alone", function()
        local Handler, calls, view = processVersionSetup()
        local result = Handler.setProcessVersion({ photo_ids = { "1", "2", "/1.raw", "missing" }, version = "Version 6", confirm = true })
        assert.is_true(result.success)
        assert.is_nil(result.version)
        assert.are.same({ "1" }, calls)
        assert.are.equal(1, result.changed)
        assert.are.equal(1, result.unchanged)
        assert.are.equal(2, result.skipped)
        assert.are.equal("Version 5", result.results[1].previous_version)
        assert.are.equal("Version 6", result.results[1].new_version)
        assert.are.equal("duplicate", result.results[3].reason)
        assert.are.equal("photo not found", result.results[4].reason)
        local module, active, source = view()
        assert.are.equal("library", module)
        assert.are.equal("1", active)
        assert.are.equal("folder", source)
    end)

    it("refuses masked-photo downgrades before any setter call", function()
        local Handler, calls, view = processVersionSetup({ settings2 = { MaskGroupBasedCorrections = { { CorrectionMasks = {} } } } })
        local result = Handler.setProcessVersion({ photo_ids = { "2" }, version = "Version 5", confirm = true })
        assert.is_true(result.success)
        assert.are.equal(1, result.skipped)
        assert.are.equal("Version 6", result.results[1].previous_version)
        assert.are.equal("Version 6", result.results[1].new_version)
        assert.truthy(result.results[1].reason:find("downgrades are refused", 1, true))
        assert.are.equal(0, #calls)
        assert.are.equal("library", view())
    end)

    it("still upgrades masked photos and downgrades photos without masks", function()
        local Handler, calls = processVersionSetup({ settings1 = { MaskGroupBasedCorrections = { {} } } })
        assert.are.equal(1, Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6", confirm = true }).changed)
        assert.are.equal(1, Handler.setProcessVersion({ photo_ids = { "2" }, version = "Version 4", confirm = true }).changed)
        assert.are.same({ "1", "2" }, calls)
    end)

    it("continues an unmasked batch after refusing a masked downgrade", function()
        local Handler, calls = processVersionSetup({ settings2 = { MaskGroupBasedCorrections = { {} } } })
        local result = Handler.setProcessVersion({ photo_ids = { "2", "1" }, version = "Version 4", confirm = true })
        assert.are.equal(1, result.skipped)
        assert.are.equal(1, result.changed)
        assert.are.same({ "1" }, calls)
    end)

    it("fails closed when mask settings cannot be read", function()
        local Handler, calls = processVersionSetup({ settings2 = { MaskGroupBasedCorrections = "unreadable" } })
        local result = Handler.setProcessVersion({ photo_ids = { "2" }, version = "Version 5", confirm = true })
        assert.is_false(result.success)
        assert.are.equal(1, result.failed)
        assert.are.equal("Version 6", result.results[1].previous_version)
        assert.are.equal("Version 6", result.results[1].new_version)
        assert.are.equal(0, #calls)
    end)

    it("retains completed changes and returns remaining ids at the time budget", function()
        local Handler = processVersionSetup({ cost = 240 })
        local result = Handler.setProcessVersion({ photo_ids = { "1", "2" }, version = "Version 6", confirm = true })
        assert.is_false(result.complete)
        assert.are.equal(1, result.changed)
        assert.are.same({ "2" }, result.remaining_ids)
    end)

    it("cancellation returns all unvisited ids", function()
        local Handler, calls = processVersionSetup()
        local result = Handler.setProcessVersion({ photo_ids = { "1", "2" }, version = "Version 6", confirm = true }, { isCanceled = function() return true end })
        assert.is_false(result.complete)
        assert.are.same({ "1", "2" }, result.remaining_ids)
        assert.are.equal(0, #calls)
    end)

    it("reports a refused change as failed and restores the view", function()
        local Handler, _, view = processVersionSetup({ ignored = true })
        local result = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6", confirm = true })
        assert.is_false(result.success)
        assert.are.equal(1, result.failed)
        assert.are.equal("Version 5", result.results[1].new_version)
        assert.is_nil(result.version)
        assert.are.equal("library", view())
    end)
end)

describe("HandlerDevelop.applyAutoAdjustments", function()
    it("applies requested operations and restores the module and selected photo", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })
        local result = Handler.applyAutoAdjustments({ photo_ids = { "2", "1" }, tone = true, white_balance = true })
        assert.is_true(result.success)
        assert.are.equal(2, result.applied)
        assert.are.equal(2, calls.autoTone)
        assert.are.equal(2, calls.autoWhiteBalance)
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.equal("1", calls.selections[#calls.selections])
    end)

    it("does not apply white balance when only tone is requested", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } } })
        assert.are.equal(1, Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true }).applied)
        assert.is_nil(calls.autoWhiteBalance)
    end)

    it("does not apply tone when only white balance is requested", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } } })
        assert.are.equal(1, Handler.applyAutoAdjustments({ photo_ids = { "1" }, white_balance = true }).applied)
        assert.is_nil(calls.autoTone)
    end)

    it("waits for a delayed Auto result before selecting another photo", function()
        local Handler = denoiseSetup({ photos = { { id = "1" }, { id = "2" } }, autoDelay = 3 })
        local result = Handler.applyAutoAdjustments({ photo_ids = { "1", "2" }, tone = true })
        assert.are.equal(2, result.applied)
    end)

    for _, delay in ipairs({ "autoDelay", "autoWhiteBalanceDelay" }) do
        it("settles both operations before moving on with " .. delay, function()
            local opts = { photos = { { id = "1" }, { id = "2" } } }
            opts[delay] = 3
            local Handler, _, photos = denoiseSetup(opts)
            local result = Handler.applyAutoAdjustments({ photo_ids = { "1", "2" }, tone = true, white_balance = true })
            assert.are.equal(2, result.applied)
            for _, photo in ipairs(photos) do
                local settings = photo:getDevelopSettings()
                assert.are.equal(1.25, settings.Exposure2012)
                assert.are.equal(5200, settings.Temperature)
            end
        end)
    end

    it("reports unchanged, missing and duplicate photos with reasons", function()
        local Handler = denoiseSetup({ photos = { { id = "1" } }, autoUnchanged = true })
        local result = Handler.applyAutoAdjustments({ photo_ids = { "1", "404", "1" }, tone = true })
        assert.are.equal(1, result.unchanged)
        assert.are.equal(2, result.skipped)
        assert.are.equal("Auto returned the current settings", result.results[1].reason)
        assert.are.equal("photo not found", result.results[2].reason)
        assert.are.equal("duplicate", result.results[3].reason)
    end)

    it("returns the unreached ids when the time budget expires after the first photo", function()
        local Handler = denoiseSetup({
            photos = { { id = "1" }, { id = "2" }, { id = "3" } },
            onAuto = function(_, clock) clock.now = 241 end,
        })
        local result = Handler.applyAutoAdjustments({ photo_ids = { "1", "2", "3" }, tone = true })
        assert.is_false(result.complete)
        assert.is_false(result.success)
        assert.are.equal(1, result.applied)
        assert.are.same({ "2", "3" }, result.remaining_ids)
    end)

    it("rejects overlap through the shared Develop session lock", function()
        local nested
        local Handler = denoiseSetup({ photos = { { id = "1" } }, onAuto = function(handler)
            nested = errorOf(function()
                handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })
            end)
        end })
        assert.are.equal(1, Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true }).applied)
        assert.truthy(nested:find("is already running", 1, true))
    end)

    it("reports SDK failure and restores the view, releasing the lock", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, autoError = "Auto failed" })
        local result = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })
        assert.are.equal(1, result.failed)
        assert.truthy(result.results[1].reason:find("Auto failed", 1, true))
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.equal(1, Handler.applyAutoAdjustments({ photo_ids = { "1" }, white_balance = true }).applied)
    end)

    it("rejects neither operation and malformed flags before opening Develop", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } } })
        for _, args in ipairs({
            { photo_ids = { "1" } },
            { photo_ids = { "1" }, tone = false, white_balance = false },
            { photo_ids = { "1" }, tone = "true" },
        }) do
            assert.truthy(errorOf(function() Handler.applyAutoAdjustments(args) end))
        end
        assert.are.equal(0, calls.switched)
    end)
end)


describe("HandlerDevelop batch dry runs", function()
    it("previews changed values, unchanged targets and missing ids without writes", function()
        local source = helper.fakePhoto({ id = "1001", developSettings = { Exposure2012 = 0.5, Contrast2012 = 10 } })
        local target = helper.fakePhoto({ id = "1002", developSettings = { Exposure2012 = 0, Contrast2012 = 10 } })
        local identical = helper.fakePhoto({ id = "1003", developSettings = { Exposure2012 = 0.5 } })
        local catalog, Handler = setup({ photos = { source, target, identical } })
        catalog.withWriteAccessDo = function() error("dry run wrote") end
        target.applyDevelopSettings = function() error("dry run applied") end
        local r = Handler.copyDevelopSettings({
            source_id = "1001", target_ids = { "1002", "1003", "missing" }, settings = { "Exposure2012" }, dry_run = true,
        })
        assert.are.same({ { key = "Exposure2012", before = 0, after = 0.5,
            before_present = true, after_present = true } }, r.details[1].changes)
        assert.are.same({}, r.details[2].changes)
        assert.are.same({ Exposure2012 = 1 }, r.setting_totals)
        assert.are.same({ "missing" }, r.missing)
        assert.are.equal(2, r.targets)
        assert.are.equal(1, r.changed_targets)
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("previews preset keys only and never applies or recomputes AI masks", function()
        local target = helper.fakePhoto({ id = "1002", developSettings = { Exposure2012 = 0, Contrast2012 = 10 } })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local catalog, Handler = setup({ photos = { target }, folders = { fakeFolder("User", { preset }) } })
        catalog.withWriteAccessDo = function() error("dry run wrote") end
        target.applyDevelopPreset = function() error("dry run applied") end
        target.updateAISettings = function() error("dry run recomputed") end
        local r = Handler.applyDevelopPreset({ photo_ids = { "1002", "missing" }, preset_name = "Subject", dry_run = true })
        assert.are.equal(1, r.setting_totals.Exposure2012)
        assert.is_nil(r.setting_totals.Contrast2012)
        assert.is_true(r.masks_would_be_copied)
        assert.is_false(r.ai_recomputed)
        assert.are.same({ "missing" }, r.missing)
    end)

    it("omits equal preset scalars and curves", function()
        local settings = { Exposure2012 = 0.5, ToneCurvePV2012 = { 0, 0, 255, 255 } }
        local target = helper.fakePhoto({ id = "1002", developSettings = settings })
        local preset = fakePreset("Equal", { settings = settings })
        local _, Handler = setup({ photos = { target }, folders = { fakeFolder("User", { preset }) } })
        local r = Handler.applyDevelopPreset({ photo_ids = { "1002" }, preset_name = "Equal", dry_run = true })
        assert.are.same({}, r.details[1].changes)
        assert.are.same({}, r.setting_totals)
        assert.are.equal(0, r.changed_targets)
    end)

    it("limits preset diffs to readable declared keys and reports unknown effects", function()
        local preset = fakePreset("Heavy", { settings = {
            GrainAmount = 92, GrainFrequency = 40, GrainSize = 39, Glow = 0, Version = "18.7",
        } })
        local first = helper.fakePhoto({ id = "1002", developSettings = {
            GrainAmount = 0, GrainFrequency = 50, GrainSize = 25,
        } })
        local second = helper.fakePhoto({ id = "1003", developSettings = {
            GrainAmount = 92, GrainFrequency = 40, GrainSize = 39, Glow = 0,
        } })
        local catalog, Handler = setup({ photos = { first, second }, folders = { fakeFolder("Grain", { preset }) } })
        catalog.withWriteAccessDo = function() error("preset preview wrote") end
        first.applyDevelopPreset = function() error("preset preview applied") end
        first.updateAISettings = function() error("preset preview recomputed") end
        local r = Handler.applyDevelopPreset({ photo_ids = { "1002", "1003" }, preset_name = "Heavy", dry_run = true })
        assert.are.equal("readable_declared_preset_settings", r.preview_scope)
        assert.are.same({ Glow = 1, Version = 2 }, r.unknown_current_totals)
        assert.are.same({ GrainAmount = 1, GrainFrequency = 1, GrainSize = 1 }, r.setting_totals)
        assert.are.equal(3, #r.details[1].changes)
        assert.are.same({}, r.details[2].changes)
        assert.are.equal(1, r.changed_targets)
        assert.are.same({ "SDK-generated values, including GrainSeed", "Preset bookkeeping" }, r.unknown_effects)
        assert.is_nil(r.setting_totals.GrainSeed)
        assert.is_nil(r.setting_totals.Preset)
    end)

    it("keeps unknown preset values separate from unchanged values on all targets", function()
        local preset = fakePreset("Unknown", { settings = { Glow = 0 } })
        local target = helper.fakePhoto({ id = "1002" })
        local _, Handler = setup({ photos = { target }, folders = { fakeFolder("User", { preset }) } })
        local r = Handler.applyDevelopPreset({ photo_ids = { "1002" }, preset_name = "Unknown", dry_run = true })
        assert.are.same({}, r.details[1].changes)
        assert.are.same({ Glow = 1 }, r.unknown_current_totals)
        assert.are.equal(0, r.changed_targets)
    end)

    it("still previews copied settings whose current value is absent", function()
        local source = helper.fakePhoto({ id = "1001", developSettings = { Exposure2012 = 0.5 } })
        local target = helper.fakePhoto({ id = "1002" })
        local _, Handler = setup({ photos = { source, target } })
        local r = Handler.copyDevelopSettings({ source_id = "1001", target_ids = { "1002" }, dry_run = true })
        assert.are.equal(1, r.setting_totals.Exposure2012)
        assert.is_false(r.details[1].changes[1].before_present)
        assert.is_nil(r.preview_scope)
        assert.is_nil(r.unknown_current_totals)
        assert.is_nil(r.unknown_effects)
    end)

    it("does not recompute or write copied AI masks", function()
        local source = helper.fakePhoto({ id = "1001", developSettings = AI_MASK_SETTINGS })
        local target = helper.fakePhoto({ id = "1002" })
        local catalog, Handler = setup({ photos = { source, target } })
        catalog.withWriteAccessDo = function() error("dry run wrote") end
        target.updateAISettings = function() error("dry run recomputed") end
        local r = Handler.copyDevelopSettings({ source_id = "1001", target_ids = { "1002" }, dry_run = true })
        assert.is_true(r.masks_would_be_copied)
    end)

    it("retains validation errors in both modes", function()
        local source = helper.fakePhoto({ id = "1001" })
        local _, Handler = setup({ photos = { source } })
        for _, dryRun in ipairs({ false, true }) do
            assert.has_error(function()
                Handler.copyDevelopSettings({ source_id = "1001", target_ids = { "1001" }, settings = { "Unknown" }, dry_run = dryRun })
            end, "Unsupported develop setting key: Unknown")
            assert.has_error(function()
                Handler.copyDevelopSettings({ source_id = "1001", target_ids = {}, dry_run = dryRun })
            end, "target_ids is required")
            assert.has_error(function()
                Handler.applyDevelopPreset({ photo_ids = { "1001" }, preset_name = "Unknown", dry_run = dryRun })
            end, "Preset not found")
            assert.has_error(function()
                Handler.applyDevelopPreset({ photo_ids = {}, preset_name = "Unknown", dry_run = dryRun })
            end, "photo_ids is required")
        end
    end)

    it("bounds missing paths while retaining every missing input index", function()
        local source = helper.fakePhoto({ id = "1001", developSettings = { Exposure2012 = 0.5 } })
        local _, Handler = setup({ photos = { source } })
        local ids = {}
        for i = 1, 200 do ids[i] = "/missing/" .. string.rep("a", 200) .. tostring(i) .. ".jpg" end
        local r = Handler.copyDevelopSettings({ source_id = "1001", target_ids = ids, dry_run = true })
        assert.is_true(#require('JSON'):encode(r) <= 20000)
        assert.are.equal(200, r.missing_count)
        assert.are.equal(200, #r.missing_indices)
        assert.is_true(r.missing_truncated)
        assert.is_true(#r.missing < 200)
        for i, id in ipairs(r.missing) do assert.are.equal(ids[i], id) end
        for i, index in ipairs(r.missing_indices) do assert.are.equal(i, index) end
    end)

    it("bounds 200-target detail and totals every target", function()
        local settings = { Exposure2012 = 0.5, ToneCurvePV2012 = { 0, 0, 255, 255 } }
        local source = helper.fakePhoto({ id = "1001", developSettings = settings })
        local photos, ids = { source }, {}
        for i = 1, 200 do
            ids[i] = tostring(i)
            photos[#photos + 1] = helper.fakePhoto({ id = ids[i], developSettings = { Exposure2012 = 0 } })
        end
        local _, Handler = setup({ photos = photos })
        local r = Handler.copyDevelopSettings({ source_id = "1001", target_ids = ids, dry_run = true })
        assert.is_true(#require('JSON'):encode(r) <= 20000)
        assert.are.equal(5, #r.details)
        assert.is_true(r.detail_truncated)
        assert.are.equal(200, r.setting_totals.Exposure2012)
        assert.are.equal(200, r.setting_totals.ToneCurvePV2012)
        assert.are.same({ type = "table", entries = 4 }, r.details[1].changes[2].after)
    end)
end)

describe("HandlerDevelop.setCrop", function()
    local photo, settings, writes

    local function cropSetup(opts)
        opts = opts or {}
        settings = opts.settings or { CropLeft = 0, CropTop = 0, CropRight = 1, CropBottom = 1, CropAngle = 0 }
        writes = {}
        photo = helper.fakePhoto({ id = "7008", path = "/175.arw", orientation = opts.orientation or "DA",
            dimensions = { width = 6336, height = 9504 } })
        photo.getDevelopSettings = function()
            if opts.failReadsAfterWrite and #writes == 1 then error("catalog busy") end
            local copy = {}
            for k, v in pairs(settings) do copy[k] = v end
            return copy
        end
        photo.applyDevelopSettings = function(_, written, historyName)
            writes[#writes + 1] = { settings = written, history = historyName }
            if opts.onWrite then opts.onWrite() end
            if opts.ignoreFirst and #writes == 1 then return end
            for k, v in pairs(written) do settings[k] = v end
        end
        return select(2, setup({ photos = { photo } }))
    end

    local function near(a, b) return math.abs(a - b) < 1e-9 end

    it("refuses a stale displayed crop after a turn while waiting for write access", function()
        local Handler = cropSetup({ orientation = "AB" })
        local read = photo.getRawMetadata
        function photo:getRawMetadata(key)
            if key == "orientation" and helper.insideWriteGate then return "BC" end
            return read(self, key)
        end
        local ok, err = pcall(Handler.setCrop, { photo_id = 7008, left = 0, top = 0.1, right = 0.4, bottom = 1 })
        assert.is_false(ok)
        assert.matches("orientation changed", err)
        assert.equals(0, #writes)
    end)

    it("converts displayed full-frame edges to the stored frame of a rotated photo", function()
        local Handler = cropSetup()

        local r = Handler.setCrop({ photo_id = 7008, left = 0.12120, top = 0.13899, right = 0.95486, bottom = 0.91530 })

        assert.are.same({ success = true, photo_id = "7008", pixels = { width = 5282, height = 7378 } }, r)
        assert.are.equal("Set Crop", writes[1].history)
        local w = writes[1].settings
        assert.is_true(near(w.CropLeft, 0.08470) and near(w.CropTop, 0.12120))
        assert.is_true(near(w.CropRight, 0.86101) and near(w.CropBottom, 0.95486))
        assert.are.equal(0, w.CropAngle)
    end)

    it("writes edges unchanged on a photo shown as stored", function()
        local Handler = cropSetup({ orientation = "AB" })
        Handler.setCrop({ photo_id = "7008", left = 0.1, top = 0.2, right = 0.8, bottom = 0.9 })
        local w = writes[1].settings
        assert.is_true(near(w.CropLeft, 0.1) and near(w.CropTop, 0.2) and near(w.CropRight, 0.8) and near(w.CropBottom, 0.9))
    end)

    it("measures relative_to current within the crop as displayed", function()
        local Handler = cropSetup({ settings = { CropLeft = 0.0793, CropTop = 0.1111, CropRight = 0.8709,
            CropBottom = 0.9696, CropAngle = 0 } })

        Handler.setCrop({ photo_id = "7008", left = 0.25, top = 0.25, right = 0.75, bottom = 0.75, relative_to = "current" })

        local w = writes[1].settings
        assert.is_true(near(w.CropLeft, 0.2772) and near(w.CropTop, 0.325725))
        assert.is_true(near(w.CropRight, 0.6730) and near(w.CropBottom, 0.754975))
    end)

    it("keeps the current crop for relative edges spanning it", function()
        local Handler = cropSetup({ settings = { CropLeft = 0.0793, CropTop = 0.1111, CropRight = 0.8709,
            CropBottom = 0.9696, CropAngle = 0 } })
        Handler.setCrop({ photo_id = "7008", left = 0, top = 0, right = 1, bottom = 1, relative_to = "current" })
        local w = writes[1].settings
        assert.is_true(near(w.CropLeft, 0.0793) and near(w.CropTop, 0.1111))
        assert.is_true(near(w.CropRight, 0.8709) and near(w.CropBottom, 0.9696))
    end)

    it("refuses relative_to current on a turned crop", function()
        local Handler = cropSetup({ settings = { CropLeft = 0.1, CropTop = 0.1, CropRight = 0.9, CropBottom = 0.9, CropAngle = 2.5 } })
        assert.has_error(function()
            Handler.setCrop({ photo_id = "7008", left = 0, top = 0, right = 1, bottom = 1, relative_to = "current" })
        end, "relative_to current needs a straight crop, but this crop is turned 2.5 degrees; give full-frame edges instead")
        assert.are.equal(0, #writes)
    end)

    it("refuses edges out of range, out of order or too close", function()
        local Handler = cropSetup()
        assert.has_error(function()
            Handler.setCrop({ photo_id = "7008", left = -0.1, top = 0, right = 1, bottom = 1 })
        end, "left must be a number from 0 to 1")
        assert.has_error(function()
            Handler.setCrop({ photo_id = "7008", left = 0.6, top = 0, right = 0.4, bottom = 1 })
        end, "left must be at least 0.01 below right, and top at least 0.01 below bottom")
        assert.has_error(function()
            Handler.setCrop({ photo_id = "7008", left = 0, top = 0.5, right = 1, bottom = 0.505 })
        end, "left must be at least 0.01 below right, and top at least 0.01 below bottom")
        assert.has_error(function()
            Handler.setCrop({ photo_id = "7008", left = 0, top = 0, right = 1, bottom = 1, relative_to = "photo" })
        end, "relative_to must be full or current")
        assert.are.equal(0, #writes)
    end)

    it("accepts a crop exactly the minimum size", function()
        local Handler = cropSetup({ orientation = "AB" })
        assert.is_true(Handler.setCrop({ photo_id = "7008", left = 0.1, top = 0.2, right = 0.11, bottom = 0.21 }).success)
    end)

    it("refuses relative edges that leave less than the minimum of the full frame", function()
        local Handler = cropSetup({ orientation = "AB", settings = { CropLeft = 0.5, CropTop = 0.5, CropRight = 0.55,
            CropBottom = 0.55, CropAngle = 0 } })
        assert.has_error(function()
            Handler.setCrop({ photo_id = "7008", left = 0.1, top = 0.1, right = 0.2, bottom = 0.2, relative_to = "current" })
        end, "Inside the current crop these edges make a crop smaller than 0.01 of the full frame")
        assert.are.equal(0, #writes)
    end)

    it("restores the previous crop when reading it back throws", function()
        local Handler = cropSetup({ failReadsAfterWrite = true })
        local ok, err = pcall(Handler.setCrop, { photo_id = "7008", left = 0.2, top = 0.2, right = 0.8, bottom = 0.8 })
        assert.is_false(ok)
        assert.truthy(tostring(err):find("reading the crop back failed", 1, true), tostring(err))
        assert.truthy(tostring(err):find("the previous crop was restored", 1, true), tostring(err))
        assert.are.equal("Set Crop (restore)", writes[2].history)
        assert.are.equal(0, settings.CropLeft)
    end)

    it("refuses a second set_crop on the same photo while one is in flight", function()
        local Handler
        local nested
        Handler = cropSetup({ onWrite = function()
            if nested == nil then
                nested = { pcall(Handler.setCrop, { photo_id = "7008", left = 0, top = 0, right = 0.5, bottom = 0.5 }) }
            end
        end })
        assert.is_true(Handler.setCrop({ photo_id = "7008", left = 0.2, top = 0.2, right = 0.8, bottom = 0.8 }).success)
        assert.is_false(nested[1])
        assert.are.equal("Another set_crop is still changing this photo; call again when it finishes", nested[2])
        -- the guard is released afterwards
        assert.is_true(Handler.setCrop({ photo_id = "7008", left = 0.1, top = 0.1, right = 0.9, bottom = 0.9 }).success)
    end)

    it("restores the previous crop when Lightroom does not keep the new one", function()
        local before = { CropLeft = 0.0793, CropTop = 0.1111, CropRight = 0.8709, CropBottom = 0.9696, CropAngle = 0 }
        local Handler = cropSetup({ settings = before, ignoreFirst = true })
        assert.has_error(function()
            Handler.setCrop({ photo_id = "7008", left = 0.2, top = 0.2, right = 0.8, bottom = 0.8 })
        end, "Lightroom did not keep the crop (read back as displayed left 0.11110, top 0.12910, right 0.96960,"
            .. " bottom 0.92070, angle 0); the previous crop was restored")
        assert.are.equal(2, #writes)
        assert.are.equal("Set Crop (restore)", writes[2].history)
    end)
end)

describe("HandlerDevelop.updateAISettings", function()
    local function fixture()
        local masks = { { What = "Mask/Image", MaskDigest = "before" },
            { What = "Mask/Image", MaskDigest = "second" }, { What = "Mask/Paint" } }
        local photo = helper.fakePhoto({ id = 42, aiUpdate = "ok", developSettings = {
            MaskGroupBasedCorrections = { { CorrectionMasks = masks } },
        } })
        local other = helper.fakePhoto({ id = 41, aiUpdate = "fail" })
        local catalog, handler = setup({ photos = { other, photo } })
        return catalog, handler.updateAISettings, photo, masks
    end

    it("validates the whole batch before writing and never falls back to selected photos", function()
        local catalog, update = fixture()
        local tooMany = {}
        for i = 1, 101 do tooMany[i] = 42 end
        for _, args in ipairs({ {}, { photo_ids = {} }, { photo_ids = tooMany }, { photo_ids = 42 },
            { photo_id = 42, photo_ids = { 41 } }, { photo_ids = { 42, "41" } }, { photo_ids = { 42, 0 } },
            { photo_ids = { 42, 2147483648 } }, { photo_ids = { 42 }, dry_run = 1 } }) do
            assert.has_error(function() update(args) end)
        end
        assert.equals(0, catalog.getWriteAccessCount())
        assert.is_nil(catalog.getSelectionCall())
    end)

    it("previews distinct IDs and reports unavailable APIs without an update", function()
        local catalog, update, photo = fixture()
        local r = update({ photo_ids = { 42, 41, 42 }, dry_run = true })
        assert.is_true(r.success)
        assert.equals(2, #r.results)
        assert.same({ photo_id = 42, status = "ready", ai_components = 2 }, r.results[1])
        assert.equals(0, r.ai_updated)
        assert.equals(0, catalog.getWriteAccessCount())
        photo.updateAISettings = nil
        for _, preview in ipairs({ true, false }) do
            local unsupported = update({ photo_ids = { 42 }, dry_run = preview })
            assert.is_false(unsupported.success)
            assert.same({ 42 }, unsupported.unsupported_ids)
            assert.matches("13.3", unsupported.results[1].error, 1, true)
        end
        assert.equals(0, catalog.getWriteAccessCount())
    end)

    it("isolates rejected calls, read-back failures, misses and unsupported photos", function()
        local list = {}
        for i = 1, 7 do list[i] = aiTarget({ id = i, aiUpdate = "ok" }) end
        list[1].updateAISettings = function() return false end
        list[2].updateAISettings = function() error("SDK exception") end
        list[3].updateAISettings = nil
        list[4].getDevelopSettings = function() return nil end
        list[5].updateAISettings = function(self)
            self:getDevelopSettings().MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskDigest = nil
        end
        list[6].updateAISettings = function(self)
            self:getDevelopSettings().MaskGroupBasedCorrections[1].CorrectionMasks[1].ErrorReason = 1
        end
        local catalog, handler = setup({ photos = list })
        catalog.updateAISettings = function() error("cannot use a catalog-wide update") end
        local r = handler.updateAISettings({ photo_ids = { 1, 2, 3, 4, 5, 6, 8, 7, 7 } })
        assert.is_false(r.success)
        assert.is_true(r.complete)
        assert.equals(8, #r.results)
        assert.same({ 1, 2, 4, 5, 6 }, r.ai_failed_ids)
        assert.same({ 3 }, r.unsupported_ids)
        assert.same({ 8 }, r.missing_ids)
        assert.same({ 7 }, r.ai_updated_ids)
        assert.same({}, r.pending_ai_ids)
        assert.equals(5, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
        assert.is_nil(catalog.getSelectionCall())
    end)

    it("stops at a busy gate and resumes only unattempted IDs", function()
        local list = {}
        for i = 1, 3 do list[i] = aiTarget({ id = i, aiUpdate = "ok" }) end
        local catalog, handler = setup({ photos = list })
        local write, attempts = catalog.withWriteAccessDo, 0
        catalog.withWriteAccessDo = function(...)
            attempts = attempts + 1
            if attempts > 1 then error("blocked by another write access") end
            return write(...)
        end
        local r = handler.updateAISettings({ photo_ids = { 1, 2, 3 } })
        assert.equals(2, attempts)
        assert.is_false(r.complete)
        assert.matches("Lightroom is busy", r.message)
        assert.same({ 1 }, r.ai_updated_ids)
        assert.same({}, r.ai_failed_ids)
        assert.same({ 2, 3 }, r.pending_ai_ids)
        assert.is_nil(list[2]:getRawMetadata("__aiUpdateCalls"))
        assert.is_nil(list[3]:getRawMetadata("__aiUpdateCalls"))
        catalog.withWriteAccessDo = write
        assert.is_true(handler.updateAISettings({ photo_ids = r.pending_ai_ids }).success)
        for _, photo in ipairs(list) do assert.equals(1, photo:getRawMetadata("__aiUpdateCalls")) end
    end)

    it("never offers a retry for an attempted update that reports the busy error", function()
        local _, update, photo = fixture()
        photo.updateAISettings = function() error(require("CatalogWrite").BUSY_MESSAGE, 0) end
        local r = update({ photo_ids = { 42 } })
        assert.same({ 42 }, r.ai_failed_ids)
        assert.same({}, r.pending_ai_ids)
    end)

    it("keeps an ID pending when cancelled waiting for write access", function()
        local catalog, update, photo = fixture()
        local cancelled = false
        local write = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(...)
            cancelled = true
            return write(...)
        end
        local r = update({ photo_ids = { 42, 41 } }, { isCanceled = function() return cancelled end })
        assert.same({ 42, 41 }, r.pending_ai_ids)
        assert.is_nil(photo:getRawMetadata("__aiUpdateCalls"))
    end)

    it("finishes an attempted photo when cancelled or out of time, including failed verification", function()
        for _, mode in ipairs({ "cancel", "timeout" }) do
            local now, cancelled = 0, false
            local photo = aiTarget({ id = 1, aiUpdate = "ok" })
            local _, handler = setup({ photos = { photo }, date = { currentTime = function() return now end } })
            photo.updateAISettings = function(self)
                if mode == "cancel" then cancelled = true else now = 240 end
                self:getDevelopSettings().MaskGroupBasedCorrections = {}
            end
            local r = handler.updateAISettings({ photo_ids = { 1, 2, 1 } }, {
                isCanceled = function() return cancelled end,
                report = function(_, done, total) assert.equals(1, done); assert.equals(2, total) end,
            })
            assert.same({ 1 }, r.ai_failed_ids)
            assert.same({ 2 }, r.pending_ai_ids)
            assert.is_false(r.complete)
        end
    end)

    it("probes only the requested photo without writing", function()
        local catalog, update = fixture()
        local r = update({ photo_id = 42, dry_run = true })
        assert.same({ photo_id = "42", success = true, dry_run = true, ai_components = 2 }, r)
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)

    it("checks every AI component after one separate transaction without switching selection", function()
        local catalog, update, photo, masks = fixture()
        masks[2].MaskDigest = nil
        photo.updateAISettings = function() masks[2].MaskDigest = "computed" end
        local r = update({ photo_id = 42 })
        assert.same({ photo_id = "42", success = true, dry_run = false, ai_components = 2 }, r)
        assert.are.equal(1, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
        assert.is_nil(catalog.getSelectionCall())
    end)

    it("updates photos without masks too", function()
        local _, update, photo = fixture()
        photo.getDevelopSettings = function() return {} end
        local called = 0
        photo.updateAISettings = function() called = called + 1 end
        assert.are.equal(0, update({ photo_id = 42 }).ai_components)
        assert.are.equal(1, called)
    end)

    it("rejects ambiguous targets, old SDKs, bad flags and cancellation without a write", function()
        local catalog, update, photo = fixture()
        for _, id in ipairs({ 0, -1, 3.5, '42', '/raw.cr3', 43 }) do
            assert.has_error(function() update({ photo_id = id }) end)
        end
        assert.has_error(function() update({ photo_id = 42, dry_run = 'true' }) end)
        assert.has_error(function() update({ photo_id = 42 }, { isCanceled = function() return true end }) end)
        photo.updateAISettings = nil
        assert.has_error(function() update({ photo_id = 42, dry_run = true }) end)
        assert.has_error(function() update({ photo_id = 42 }) end)
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)

    it("does not acknowledge a failed, rejected or unentered write", function()
        local catalog, update, photo = fixture()
        photo.updateAISettings = function() error('SDK error') end
        assert.has_error(function() update({ photo_id = 42 }) end)
        photo.updateAISettings = function() return false end
        assert.has_error(function() update({ photo_id = 42 }) end)
        catalog.withWriteAccessDo = function() return 'aborted' end
        assert.has_error(function() update({ photo_id = 42 }) end)
    end)

    it("waits for a digest Lightroom writes after the update returns", function()
        local _, update, photo, masks = fixture()
        local reads, read = 0, photo.getDevelopSettings
        photo.updateAISettings = function() masks[2].MaskDigest = nil end
        photo.getDevelopSettings = function(...)
            reads = reads + 1
            if reads == 4 then masks[2].MaskDigest = "computed" end
            return read(...)
        end
        assert.are.equal(2, update({ photo_id = 42 }).ai_components)
    end)

    it("checks AI components nested in an aggregate", function()
        local _, update, photo, masks = fixture()
        masks[3] = { What = "Mask/Aggregate", Masks = { { What = "Mask/Image", MaskDigest = "nested" } } }
        assert.are.equal(3, update({ photo_id = 42, dry_run = true }).ai_components)
        photo.updateAISettings = function() masks[3].Masks[1].ErrorReason = 3 end
        assert.has_error(function() update({ photo_id = 42 }) end)
    end)

    it("reports a committed update even when a cancel arrives during it", function()
        local _, update, photo = fixture()
        local canceled = false
        photo.updateAISettings = function() canceled = true end
        local r = update({ photo_id = 42 }, { isCanceled = function() return canceled end })
        assert.is_true(r.success)
    end)

    it("stops on missing digests, error markers or lost components", function()
        for _, change in ipairs({ function(m) m[2].MaskDigest = '' end,
            function(m) m[2].MaskDigest = nil end, function(m) m[2].ErrorReason = 1 end,
            function(m) table.remove(m, 2) end }) do
            local _, update, photo, masks = fixture()
            photo.updateAISettings = function() change(masks) end
            assert.has_error(function() update({ photo_id = 42 }) end)
        end
    end)
end)

describe("localized process versions on Windows", function()
    local originalWin
    before_each(function() originalWin = _G.WIN_ENV; _G.WIN_ENV = true end)
    after_each(function() _G.WIN_ENV = originalWin end)

    it("recognizes a localized unchanged version without writing", function()
        local Handler, calls = processVersionSetup({ localized = true })
        local result = Handler.setProcessVersion({ photo_ids = { "2" }, version = "Version 6", confirm = true })
        assert.are.equal(1, result.unchanged)
        assert.are.equal(0, #calls)
    end)

    it("passes the canonical enum to the setter and confirms a localized getter", function()
        local Handler = processVersionSetup({ localized = true })
        local result = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6", confirm = true })
        assert.are.equal(1, result.changed)
        assert.are.equal("Version 6", result.results[1].new_version)
    end)

    it("falls back after a verified controller no-op on 16.0 and verifies both versions", function()
        local Handler = processVersionSetup({ localized = true, ignored = true, fallback = true, runtime = { major = 16, minor = 0 } })
        for _, version in ipairs({ "Version 6", "Version 5" }) do
            local result = Handler.setProcessVersion({ photo_ids = { "1" }, version = version, confirm = true })
            assert.are.equal(1, result.changed)
            assert.are.equal("photo_settings_fallback", result.results[1].method)
            assert.are.equal(version == "Version 6" and "15.4" or "11.0", result.results[1].new_process_version)
        end
    end)

    it("does not fall back on unverified runtimes or a thrown controller error", function()
        for _, opts in ipairs({
            { ignored = true, runtime = { major = 16, minor = 1 } },
            { fail = true, runtime = { major = 16, minor = 0 } },
        }) do
            opts.fallback = true
            local Handler = processVersionSetup(opts)
            local result = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6", confirm = true })
            assert.are.equal(1, result.failed)
            assert.is_nil(result.results[1].method)
        end
    end)

    it("does not fall back from an older version or after a partial controller change", function()
        for _, opts in ipairs({
            { ignored = true, version1 = "Version 2", raw1 = "5.7" },
            { ignored = true, partial = true },
        }) do
            opts.fallback, opts.runtime = true, { major = 16, minor = 0 }
            local Handler, calls = processVersionSetup(opts)
            local result = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6", confirm = true })
            assert.are.equal(1, result.failed)
            assert.is_nil(result.results[1].method)
            assert.is_nil(calls.photoWrites)
        end
    end)

    it("reports failed and ignored photo writes as failures", function()
        for _, flag in ipairs({ "fallbackFails", "fallbackIgnored" }) do
            local opts = { ignored = true, fallback = true, runtime = { major = 16, minor = 0 }, [flag] = true }
            local Handler = processVersionSetup(opts)
            local result = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6", confirm = true })
            assert.are.equal(1, result.failed)
        end
    end)

    it("refuses an unknown localized value", function()
        local Handler, calls = processVersionSetup({ unknown = true })
        local result = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6", confirm = true })
        assert.are.equal(1, result.failed)
        assert.are.equal(0, #calls)
    end)
end)
