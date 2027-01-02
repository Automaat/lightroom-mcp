local helper = require 'spec_helper'

-- Trimmed from a real Hard Drive preset (destination anonymised).
local BLUESKY = [[
s = {
	id = "98B51E14-B94C-45A7-894A-341998926014",
	internalName = "BlueSky",
	title = "BlueSky",
	type = "Export",
	value = {
		collisionHandling = "ask",
		exportServiceProvider = "com.adobe.ag.export.file",
		exportServiceProviderTitle = "Hard Drive",
		export_colorSpace = "sRGB",
		export_destinationPathPrefix = "/Users/someone/Desktop",
		export_destinationType = "desktop",
		export_postProcessing = "doNothing",
		export_useSubfolder = false,
		format = "JPEG",
		jpeg_quality = 0.80121527777778,
		markedPresets = {
		},
		outputSharpeningOn = true,
		removeLocationMetadata = true,
		renamingTokensOn = true,
		size_doConstrain = true,
		size_megapixels = 1,
		size_resizeType = "megapixels",
		tokens = "Bsky - {{com.adobe.title}} {{image_originalName}}",
		useWatermark = false,
	},
	version = 0,
}
]]

local CHOOSE_LATER = [[
s = {
	id = "C0FFEE00-0000-0000-0000-000000000001",
	title = "For Editing",
	type = "Export",
	value = {
		export_destinationType = "chooseLater",
		export_postProcessing = "openInOtherApp",
		format = "TIFF",
		size_doConstrain = false,
	},
	version = 0,
}
]]

local SPECIFIC_FOLDER = [[
s = {
	title = "To Prints",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		export_destinationPathPrefix = "/prints",
		export_destinationType = "specificFolder",
		export_useSubfolder = true,
		export_destinationPathSuffix = "Batch",
		format = "JPEG",
		jpeg_quality = 1.0,
	},
	version = 0,
}
]]

-- A third-party service preset with a LOC title.
local DXO = [[
s = {
	internalName = "DxO PureRAW 6",
	title = LOC "$$$/DxOPureRaw/ExportPreset/ProcessWith=Process instantly with DxO PureRAW 6",
	type = "Export",
	value = {
		exportServiceProvider = "com.dxo-labs.PureRAWv6.lightroom",
		exportServiceProviderTitle = "DxO PureRAW 6",
		["com.dxo-labs.PureRAWv6.lightroom_exportAppType"] = "exportInstantly",
		export_destinationType = "tempFolder",
		format = "ORIGINAL",
	},
	version = 0,
}
]]

local ROOT = "/appdata/Adobe/Lightroom/Export Presets"
local CATALOG_ROOT = "/cat/Lightroom Settings/Export Presets"

local function defaultFiles()
    return {
        [ROOT .. "/User Presets/BlueSky.lrtemplate"] = BLUESKY,
        [ROOT .. "/User Presets/For Editing.lrtemplate"] = CHOOSE_LATER,
        [ROOT .. "/User Presets/To Prints.lrtemplate"] = SPECIFIC_FOLDER,
        [ROOT .. "/User Presets/notes.txt"] = "not a preset",
        [ROOT .. "/DxO PureRAW 6/DxOPureRAWv6_proc_inst.lrtemplate"] = DXO,
        [ROOT .. "/Broken/Broken.lrtemplate"] = "s = {",
    }
end

local function parent(path) return (path:match("^(.*)/[^/]*$")) end
local function leaf(path) return (path:match("([^/]*)$")) end

-- An in-memory file tree served through LrFileUtils / LrPathUtils.
local function fakeFs(files)
    local dirs = {}
    for path in pairs(files) do
        local dir = parent(path)
        while dir and dir ~= "" do
            dirs[dir] = true
            dir = parent(dir)
        end
    end
    local function children(dir, wantDirs)
        local list = {}
        local seen = {}
        local source = wantDirs and dirs or files
        for path in pairs(source) do
            if parent(path) == dir and not seen[path] then
                seen[path] = true
                table.insert(list, path)
            end
        end
        table.sort(list)
        local i = 0
        return function()
            i = i + 1
            return list[i]
        end
    end
    local LrFileUtils = {
        exists = function(path)
            if files[path] then return "file" end
            if dirs[path] then return "directory" end
            return false
        end,
        readFile = function(path) return files[path] end,
        directoryEntries = function(dir) return children(dir, true) end,
        files = function(dir) return children(dir, false) end,
        createAllDirectories = function(path) dirs[path] = true end,
    }
    local LrPathUtils = {
        getStandardFilePath = function(name)
            assert(name == "appData")
            return "/appdata"
        end,
        child = function(dir, name) return dir .. "/" .. name end,
        parent = parent,
        leafName = leaf,
        extension = function(path) return path:match("%.([^./]*)$") or "" end,
        removeExtension = function(path) return (path:gsub("%.[^./]*$", "")) end,
    }
    return LrFileUtils, LrPathUtils
end

local function setup(opts)
    opts = opts or {}
    local files = opts.files or defaultFiles()
    local LrFileUtils, LrPathUtils = fakeFs(files)
    local catalog = helper.fakeCatalog({ photos = opts.photos or {} })
    catalog.getPath = function() return "/cat/Main.lrcat" end
    local exportSessionCalls = {}
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrFileUtils = LrFileUtils,
        LrPathUtils = LrPathUtils,
        LrExportSession = function(args)
            table.insert(exportSessionCalls, args)
            return {
                doExportOnCurrentTask = function() end,
                renditions = function() return helper.fakeRenditions(args) end,
            }
        end,
    })
    package.loaded.ExportPresets = nil
    package.loaded.HandlerExport = nil
    return require 'ExportPresets', require 'HandlerExport', exportSessionCalls
end

local function byName(presets, name)
    for _, preset in ipairs(presets) do
        if preset.name == name then return preset end
    end
    return nil
end

describe("ExportPresets.list", function()
    it("lists every .lrtemplate with a summary of its settings", function()
        local _, Handler = setup()
        local r = Handler.listExportPresets({})

        assert.are.equal(5, r.count)
        local bluesky = byName(r.presets, "BlueSky")
        assert.are.equal("User Presets", bluesky.folder)
        assert.are.equal("user", bluesky.scope)
        assert.are.equal(ROOT .. "/User Presets/BlueSky.lrtemplate", bluesky.file)
        assert.are.equal("98B51E14-B94C-45A7-894A-341998926014", bluesky.id)
        assert.is_true(bluesky.usable)
        assert.are.equal("JPEG", bluesky.format)
        assert.are.equal(80, bluesky.quality)
        assert.are.same({ type = "megapixels", megapixels = 1 }, bluesky.size)
        assert.are.equal("Bsky - {{com.adobe.title}} {{image_originalName}}", bluesky.file_naming)
        assert.are.equal("desktop", bluesky.destination_type)
        assert.is_true(bluesky.has_fixed_destination)
        assert.is_nil(bluesky.value)
        assert.is_nil(bluesky.settings)
    end)

    it("treats a preset without a service as Hard Drive", function()
        local _, Handler = setup()
        local editing = byName(Handler.listExportPresets({}).presets, "For Editing")
        assert.is_true(editing.usable)
        assert.is_false(editing.has_fixed_destination)
    end)

    it("marks other export services unusable and resolves LOC titles", function()
        local _, Handler = setup()
        local dxo = byName(Handler.listExportPresets({}).presets, "Process instantly with DxO PureRAW 6")
        assert.is_false(dxo.usable)
        assert.are.equal("exports through DxO PureRAW 6, not Hard Drive", dxo.unusable_reason)
        assert.are.equal("DxO PureRAW 6", dxo.internal_name)
    end)

    it("lists an unreadable preset under its file name with the reason", function()
        local _, Handler = setup()
        local broken = byName(Handler.listExportPresets({}).presets, "Broken")
        assert.is_false(broken.usable)
        assert.truthy(broken.unusable_reason:find("could not read preset", 1, true))
    end)

    it("reports a specific folder with its subfolder", function()
        local _, Handler = setup()
        local prints = byName(Handler.listExportPresets({}).presets, "To Prints")
        assert.are.equal("/prints/Batch", prints.destination_folder)
    end)

    it("leaves out a subfolder that is off or empty", function()
        local Presets = setup()
        assert.are.equal("/prints", Presets.specificFolderPath("/prints", false, "Batch"))
        assert.are.equal("/prints", Presets.specificFolderPath("/prints", true, ""))
        assert.are.equal("/prints", Presets.specificFolderPath("/prints", true, nil))
    end)

    it("filters by folder", function()
        local _, Handler = setup()
        local r = Handler.listExportPresets({ folder = "User Presets" })
        assert.are.equal(3, r.count)
        assert.are.equal(0, Handler.listExportPresets({ folder = "Nope" }).count)
    end)

    it("rejects an empty or whitespace-only folder", function()
        local _, Handler = setup()
        for _, folder in ipairs({ "", "   ", "\t\n" }) do
            assert.has_error(function()
                Handler.listExportPresets({ folder = folder })
            end, "folder must be a non-empty string")
        end
    end)

    it("includes presets stored with the catalog, after user presets", function()
        local files = defaultFiles()
        files[CATALOG_ROOT .. "/User Presets/Catalog Only.lrtemplate"] = SPECIFIC_FOLDER:gsub("To Prints", "Catalog Only")
        local _, Handler = setup({ files = files })
        local presets = Handler.listExportPresets({}).presets
        assert.are.equal("catalog", presets[#presets].scope)
        assert.are.equal("Catalog Only", presets[#presets].name)
    end)

    it("does not let a preset file reach globals", function()
        local files = { [ROOT .. "/User Presets/Evil.lrtemplate"] = "os.exit(1) s = {}" }
        local _, Handler = setup({ files = files })
        local evil = Handler.listExportPresets({}).presets[1]
        assert.is_false(evil.usable)
        assert.truthy(evil.unusable_reason:find("could not read preset", 1, true))
    end)

    it("returns nothing when no preset folder exists", function()
        local _, Handler = setup({ files = {} })
        assert.are.equal(0, Handler.listExportPresets({}).count)
    end)
end)

describe("ExportPresets.resolve", function()
    it("matches title, file name, id, then case-insensitively", function()
        local Presets = setup()
        assert.are.equal("BlueSky", Presets.resolve("BlueSky").name)
        assert.are.equal("BlueSky", Presets.resolve("98B51E14-B94C-45A7-894A-341998926014").name)
        assert.are.equal("Process instantly with DxO PureRAW 6",
            select(2, pcall(Presets.resolve, "DxOPureRAWv6_proc_inst")):match("'(.-)'"))
        assert.are.equal("BlueSky", Presets.resolve("bluesky").name)
    end)

    it("returns LR_-prefixed settings", function()
        local Presets = setup()
        local preset = Presets.resolve("BlueSky")
        assert.are.equal("JPEG", preset.settings.LR_format)
        assert.are.equal("megapixels", preset.settings.LR_size_resizeType)
        assert.are.equal("ask", preset.settings.LR_collisionHandling)
        assert.is_nil(preset.settings.format)
    end)

    it("explains an unknown name", function()
        local Presets = setup()
        assert.has_error(function() Presets.resolve("Nope") end,
            "Export preset not found: 'Nope' (use list_export_presets)")
        assert.has_error(function() Presets.resolve("BlueSky", "Other") end,
            "Export preset not found: 'BlueSky' in folder 'Other' (use list_export_presets)")
    end)

    it("refuses an ambiguous name unless a folder is given", function()
        local files = defaultFiles()
        files[ROOT .. "/Other/BlueSky.lrtemplate"] = BLUESKY
        local Presets = setup({ files = files })
        assert.has_error(function() Presets.resolve("BlueSky") end,
            "Export preset 'BlueSky' is ambiguous; pass export_preset_folder "
            .. "(found in user:Other, user:User Presets)")
        assert.are.equal("Other", Presets.resolve("BlueSky", "Other").folder)
    end)

    it("selects a copy in another scope by its file path", function()
        local files = defaultFiles()
        local catalogFile = "/cat/Lightroom Settings/Export Presets/User Presets/BlueSky.lrtemplate"
        files[catalogFile] = BLUESKY
        local Presets = setup({ files = files })
        for _, folder in ipairs({ false, "User Presets" }) do
            assert.has_error(function() Presets.resolve("BlueSky", folder or nil) end,
                "Export preset 'BlueSky' is ambiguous; pass its file path from list_export_presets "
                .. "(found in user:User Presets, catalog:User Presets)")
        end
        assert.are.equal("catalog", Presets.resolve(catalogFile).scope)
        assert.are.equal("user", Presets.resolve(ROOT .. "/User Presets/BlueSky.lrtemplate").scope)
    end)

    it("matches a file name with its extension", function()
        local Presets = setup()
        assert.are.equal("BlueSky", Presets.resolve("BlueSky.lrtemplate").name)
    end)

    it("folds non-ASCII case and Unicode form", function()
        local files = defaultFiles()
        files[ROOT .. "/User Presets/Lodz.lrtemplate"] =
            's = { title = "\197\129\195\147D\197\185", type = "Export", value = {} }'
        files[ROOT .. "/User Presets/Cafe.lrtemplate"] =
            's = { title = "Cafe\204\129", type = "Export", value = {} }'
        package.loaded.ExportPresets = nil
        local LrFileUtils, LrPathUtils = fakeFs(files)
        helper.installImport({
            LrApplication = { activeCatalog = function() return { getPath = function() return "/cat/Main.lrcat" end } end },
            LrFileUtils = LrFileUtils, LrPathUtils = LrPathUtils,
            LrStringUtils = { lower = function(text)
                return (text:gsub("\197\129", "\197\130"):gsub("\195\147", "\195\179")
                    :gsub("\197\185", "\197\186"):lower())
            end },
        })
        local Presets = require 'ExportPresets'
        assert.are.equal("\197\129\195\147D\197\185", Presets.resolve("\197\130\195\179d\197\186").name)
        assert.are.equal("Cafe\204\129", Presets.resolve("caf\195\169").name)
    end)

    it("refuses a preset whose settings would hang the export", function()
        local cases = {
            { 'jpeg_quality = "high"', "invalid setting: jpeg_quality must be a number" },
            { "jpeg_quality = 90", "invalid setting: jpeg_quality must be between 0 and 1" },
            { 'size_maxWidth = "x"', "invalid setting: size_maxWidth must be a number" },
            { "format = 5", "invalid setting: format must be a string" },
            { 'enableHDRDisplay = "true"', "invalid setting: enableHDRDisplay must be true or false" },
            { "maximumCompatibility = 1", "invalid setting: maximumCompatibility must be true or false" },
            { 'size_doConstrain = "yes"', "invalid setting: size_doConstrain must be true or false" },
            { 'size_doConstrain = true, size_resizeType = "percentage"',
                "invalid setting: size_percentage must be above 0" },
            { 'size_doConstrain = true, size_resizeType = "megapixels", size_megapixels = 0',
                "invalid setting: size_megapixels must be above 0" },
        }
        for _, case in ipairs(cases) do
            local files = { [ROOT .. "/F/Bad.lrtemplate"] =
                's = { title = "Bad", type = "Export", value = { ' .. case[1] .. " } }" }
            local Presets = setup({ files = files })
            local listed = Presets.list()[1]
            assert.is_false(listed.usable)
            assert.are.equal(case[2], listed.unusable_reason)
            assert.has_error(function() Presets.resolve("Bad") end,
                "Export preset 'Bad' cannot be used: " .. case[2])
        end
    end)

    it("refuses a preset for another export service", function()
        local Presets = setup()
        assert.has_error(function() Presets.resolve("DxO PureRAW 6") end,
            "Export preset 'Process instantly with DxO PureRAW 6' cannot be used: "
            .. "exports through DxO PureRAW 6, not Hard Drive")
    end)
end)

describe("HandlerExport.exportPhotos with export_preset", function()
    local function photo() return helper.fakePhoto({ id = "1", path = "/a.jpg" }) end

    it("exports with the preset's settings into the given destination", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky" })

        local s = calls[1].exportSettings
        assert.are.equal("JPEG", s.LR_format)
        assert.are.equal(0.80121527777778, s.LR_jpeg_quality)
        assert.are.equal("megapixels", s.LR_size_resizeType)
        assert.are.equal(1, s.LR_size_megapixels)
        assert.is_true(s.LR_outputSharpeningOn)
        assert.is_true(s.LR_removeLocationMetadata)
        assert.are.equal("Bsky - {{com.adobe.title}} {{image_originalName}}", s.LR_tokens)
        assert.are.equal("specificFolder", s.LR_export_destinationType)
        assert.are.equal("/out", s.LR_export_destinationPathPrefix)
        assert.is_false(s.LR_export_useSubfolder)
        assert.are.equal("/out", r.destination)
        assert.are.same({
            name = "BlueSky",
            folder = "User Presets",
            scope = "user",
            file = ROOT .. "/User Presets/BlueSky.lrtemplate",
        }, r.preset)
    end)

    it("never lets the preset prompt or open another application", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky" })
        assert.are.equal("rename", calls[1].exportSettings.LR_collisionHandling)

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "For Editing",
            on_existing = "skip" })
        assert.are.equal("skip", calls[2].exportSettings.LR_collisionHandling)
        assert.are.equal("doNothing", calls[2].exportSettings.LR_export_postProcessing)
    end)

    it("overrides only the settings passed explicitly", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky",
            format = "png", quality = 50, width = 2000 })

        local s = calls[1].exportSettings
        assert.are.equal("PNG", s.LR_format)
        assert.are.equal(0.5, s.LR_jpeg_quality)
        assert.are.equal("wh", s.LR_size_resizeType)
        assert.are.equal(2000, s.LR_size_maxWidth)
        assert.are.equal("sRGB", s.LR_export_colorSpace)
        assert.is_true(s.LR_outputSharpeningOn)
    end)

    describe("sizes", function()
        local function exportWith(value, args, dimensions)
            local files = { [ROOT .. "/F/Size.lrtemplate"] =
                's = { title = "Size", type = "Export", value = { ' .. value .. " } }" }
            local p = helper.fakePhoto({ id = "1", path = "/a.jpg", croppedDimensions = dimensions })
            local _, Handler, calls = setup({ files = files, photos = { p } })
            local request = { photo_ids = { "1" }, destination = "/out", export_preset = "Size" }
            for key, v in pairs(args or {}) do request[key] = v end
            local r = Handler.exportPhotos(request)
            return calls[1] and calls[1].exportSettings, r, calls
        end
        local function settingsOf(value, args, dimensions)
            local _, _, calls = exportWith(value, args, dimensions)
            return calls[1].exportSettings
        end

        it("limits the given edge in pixels and never enlarges", function()
            local s = settingsOf(
                'size_doConstrain = true, size_resizeType = "longEdge", size_maxWidth = 5, size_maxHeight = 5, '
                .. 'size_units = "inch", size_doNotEnlarge = false', { height = 400 })
            assert.are.equal("wh", s.LR_size_resizeType)
            assert.are.equal("pixels", s.LR_size_units)
            assert.are.equal(400, s.LR_size_maxHeight)
            assert.are.equal(65000, s.LR_size_maxWidth)
            assert.is_true(s.LR_size_doNotEnlarge)
        end)

        it("keeps the other edge only of a width and height preset in pixels", function()
            local wh = 'size_doConstrain = true, size_resizeType = "wh", size_maxWidth = 300, size_maxHeight = 600, '
            assert.are.equal(300, settingsOf(wh .. 'size_units = "pixels"', { height = 400 }).LR_size_maxWidth)
            assert.are.equal(600, settingsOf(wh .. 'size_units = "pixels"', { width = 200 }).LR_size_maxHeight)
            assert.are.equal(65000, settingsOf(wh .. 'size_units = "cm"', { height = 400 }).LR_size_maxWidth)
        end)

        it("turns a percentage into a long edge for the photo", function()
            local s = settingsOf('size_doConstrain = true, size_resizeType = "percentage", size_percentage = 25',
                nil, { width = 1000, height = 800 })
            assert.are.equal("longEdge", s.LR_size_resizeType)
            assert.are.equal(250, s.LR_size_maxWidth)
            assert.are.equal(250, s.LR_size_maxHeight)
            assert.are.equal("pixels", s.LR_size_units)
        end)

        it("turns fractional megapixels into a long edge for the photo", function()
            local s = settingsOf('size_doConstrain = true, size_resizeType = "megapixels", size_megapixels = 0.25',
                nil, { width = 1000, height = 1000 })
            assert.are.equal("longEdge", s.LR_size_resizeType)
            assert.are.equal(500, s.LR_size_maxWidth)
        end)

        it("leaves whole megapixels and an unconstrained percentage to Lightroom", function()
            local whole = settingsOf('size_doConstrain = true, size_resizeType = "megapixels", size_megapixels = 2',
                nil, { width = 1000, height = 1000 })
            assert.are.equal("megapixels", whole.LR_size_resizeType)
            local off = settingsOf('size_doConstrain = false, size_resizeType = "percentage", size_percentage = 25',
                nil, { width = 1000, height = 1000 })
            assert.are.equal("percentage", off.LR_size_resizeType)
        end)

        it("reports a photo without dimensions and does not export it", function()
            local _, r, calls = exportWith('size_doConstrain = true, size_resizeType = "percentage", size_percentage = 25')
            assert.are.equal(0, #calls)
            assert.is_false(r.success)
            assert.are.equal("Lightroom reported no dimensions for this photo", r.failed[1].reason)
        end)
    end)

    describe("numbering across photos", function()
        local function exportThree(value)
            local files = { [ROOT .. "/F/Seq.lrtemplate"] =
                's = { title = "Seq", type = "Export", value = { ' .. value .. " } }" }
            local photos = {
                helper.fakePhoto({ id = "1", path = "/1.jpg" }),
                helper.fakePhoto({ id = "2", path = "/2.jpg" }),
                helper.fakePhoto({ id = "3", path = "/3.jpg" }),
            }
            local _, Handler, calls = setup({ files = files, photos = photos })
            Handler.exportPhotos({ photo_ids = { "1", "2", "3" }, destination = "/out", export_preset = "Seq" })
            return calls
        end

        it("continues the sequence from the preset's start number", function()
            local calls = exportThree("initialSequenceNumber = 5")
            assert.are.equal(5, calls[1].exportSettings.LR_initialSequenceNumber)
            assert.are.equal(6, calls[2].exportSettings.LR_initialSequenceNumber)
            assert.are.equal(7, calls[3].exportSettings.LR_initialSequenceNumber)
        end)

        it("starts at 1 without a start number", function()
            assert.are.equal(3, exportThree("")[3].exportSettings.LR_initialSequenceNumber)
        end)

        it("writes the total the sessions cannot know", function()
            local calls = exportThree('tokens = "x_{{naming_sequenceNumber_3Digits}}_{{naming_sequenceTotal_2Digits}}"')
            assert.are.equal("x_{{naming_sequenceNumber_3Digits}}_03", calls[1].exportSettings.LR_tokens)
        end)
    end)

    it("turns off a file size limit when quality is passed", function()
        local files = { [ROOT .. "/F/Limit.lrtemplate"] =
            's = { title = "Limit", type = "Export", value = { jpeg_useLimitSize = true, jpeg_limitSize = 20 } }' }
        local _, Handler, calls = setup({ files = files, photos = { photo() } })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "Limit" })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "Limit", quality = 50 })
        assert.is_true(calls[1].exportSettings.LR_jpeg_useLimitSize)
        assert.is_false(calls[2].exportSettings.LR_jpeg_useLimitSize)
    end)

    it("rejects an invalid quality override", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky", quality = "high" })
        end, "quality must be a number between 0 and 100")
        assert.are.equal(0, #calls)
    end)

    it("does not apply the tool's defaults over the preset", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "For Editing" })

        local s = calls[1].exportSettings
        assert.are.equal("TIFF", s.LR_format)
        assert.is_nil(s.LR_jpeg_quality)
        assert.is_nil(s.LR_tiff_compressionMethod)
        assert.is_nil(s.LR_export_colorSpace)
    end)

    it("creates a preset's missing folder when no destination is given", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        local LrFileUtils = import 'LrFileUtils'
        assert.is_false(LrFileUtils.exists("/prints/Batch"))

        Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "To Prints" })

        assert.are.equal("directory", LrFileUtils.exists("/prints/Batch"))
        assert.are.equal(1, #calls)
    end)

    it("refuses a preset folder path that is a file", function()
        local files = defaultFiles()
        files["/prints/Batch"] = "not a folder"
        local _, Handler, calls = setup({ files = files, photos = { photo() } })

        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "To Prints" })
        end, "destination is not a directory: /prints/Batch")
        assert.are.equal(0, #calls)
    end)

    it("creates no folder for a preset without a specific folder", function()
        local _, Handler = setup({ photos = { photo() } })

        Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "BlueSky" })

        assert.is_false((import 'LrFileUtils').exists("/Users/someone/Desktop"))
    end)

    it("uses the preset's fixed destination when none is given", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "To Prints" })

        local s = calls[1].exportSettings
        assert.are.equal("specificFolder", s.LR_export_destinationType)
        assert.are.equal("/prints", s.LR_export_destinationPathPrefix)
        assert.is_true(s.LR_export_useSubfolder)
        assert.are.equal("Batch", s.LR_export_destinationPathSuffix)
        assert.are.equal("/prints/Batch", r.destination)

        r = Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "BlueSky" })
        assert.are.equal("desktop", calls[2].exportSettings.LR_export_destinationType)
        assert.are.equal("desktop", r.destination)
    end)

    it("requires a destination for a choose-later preset", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "For Editing" })
        end, "Export preset 'For Editing' has no fixed destination (chooseLater); pass destination")
        assert.are.equal(0, #calls)
    end)

    it("still requires a destination without a preset", function()
        local _, Handler = setup({ photos = { photo() } })
        assert.has_error(function() Handler.exportPhotos({ photo_ids = { "1" } }) end,
            "destination is required")
    end)

    it("rejects a folder without a preset name", function()
        local _, Handler = setup({ photos = { photo() } })
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset_folder = "User Presets" })
        end, "export_preset_folder requires export_preset")
    end)

    it("refuses an unusable preset before exporting anything", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "DxO PureRAW 6" })
        end)
        assert.are.equal(0, #calls)
    end)

    it("does not leak one export's overrides into the next", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky", quality = 10 })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky" })
        assert.are.equal(0.80121527777778, calls[2].exportSettings.LR_jpeg_quality)
    end)
end)

describe("ExportPresets preset parser", function()
    local function parse(source)
        local Presets = setup()
        return Presets._parse(source)
    end

    it("reads the literal forms Lightroom writes", function()
        local preset = parse([==[
-- a comment
s = {
	["quoted key"] = 'single \'quoted\'',
	escaped = "tab\tnewline\n\65\\",
	long = [[
line]],
	negative = -2,
	float = 0.80121527777778,
	exponent = 1e3,
	hex = 0x10,
	yes = true, no = false, gone = nil;
	bare = compressionMethod_none,
	title = LOC("$$$/Some/Key=Shown title"),
	--[[ block
	comment ]]
	list = { "a", "b", { nested = 1 }, },
}
]==])
        assert.are.same({
            ["quoted key"] = "single 'quoted'",
            escaped = "tab\tnewline\nA\\",
            long = "line",
            negative = -2,
            float = 0.80121527777778,
            exponent = 1000,
            hex = 16,
            yes = true,
            no = false,
            title = "Shown title",
            list = { "a", "b", { nested = 1 } },
        }, preset)
    end)

    it("reads a line continuation in a file with Windows line ends", function()
        local Presets = setup({ files = {} })
        for _, ending in ipairs({ "\n", "\r\n", "\r" }) do
            local parsed = Presets._parse('s = { title = "a\\' .. ending .. 'b" }')
            assert.are.equal("a\nb", parsed.title)
        end
    end)

    it("reports where a file stops being a preset", function()
        local _, err = parse("s = {\n  a = 1\n  b = 2\n}")
        assert.are.equal("expected ',' or '}' at line 3", err)
        _, err = parse("s = { a = os.exit(1) }")
        assert.truthy(err:find("expected ',' or '}'", 1, true))
        _, err = parse("s = {} os.exit(1)")
        assert.are.equal("unexpected text after the preset at line 1", err)
        _, err = parse("return { }")
        assert.are.equal("expected 's = {' at line 1", err)
        _, err = parse('s = { a = "unfinished }')
        assert.are.equal("unfinished string at line 1", err)
    end)

    it("refuses tables nested deeper than any preset", function()
        local _, err = parse("s = " .. string.rep("{", 40) .. string.rep("}", 40))
        assert.truthy(err:find("nested too deeply", 1, true))
    end)
end)

describe("Lightroom's own localized presets", function()
    it("reads ZSTR titles like LOC", function()
        local files = { [ROOT .. "/Lightroom-Presets/Mail.lrtemplate"] = [[
s = {
	id = "8C7D8A1C-0000-0000-0000-000000000001",
	internalName = "Für E-Mail",
	title = ZSTR "$$$/AgExport/Presets/Email=Für E-Mail",
	type = "Export",
	value = {
		format = "JPEG",
		jpeg_quality = 0.6,
		export_destinationType = "tempFolder",
	},
	version = 0,
}
]] }
        local ExportPresets = setup({ files = files })
        local preset = byName(ExportPresets.list(), "Für E-Mail")
        assert.is_not_nil(preset)
        assert.is_nil(preset.unusable_reason)
        assert.are.equal("JPEG", preset.format)
    end)
end)

describe("ExportPresets.list with settings", function()
    it("adds the plain settings of usable presets only when asked", function()
        local ExportPresets = setup()
        local plain = byName(ExportPresets.list(), "BlueSky")
        assert.is_nil(plain.settings)
        local presets = ExportPresets.list(nil, true)
        local blue = byName(presets, "BlueSky")
        assert.are.equal("JPEG", blue.settings.format)
        assert.are.equal("Bsky - {{com.adobe.title}} {{image_originalName}}", blue.settings.tokens)
        assert.is_true(blue.settings.removeLocationMetadata)
        assert.is_nil(blue.settings.markedPresets)
        assert.is_nil(blue.settings.export_destinationPathPrefix)
        assert.is_nil(blue.settings.collisionHandling)
        assert.is_nil(blue.settings.exportServiceProvider)
        assert.is_nil(byName(presets, "DxOPureRAWv6_proc_inst") and byName(presets, "DxOPureRAWv6_proc_inst").settings)
    end)

    it("round-trips HDR JPEG settings and lets explicit false override the preset", function()
        local files = { [ROOT .. "/F/HDR.lrtemplate"] = [[
            s = { title = "HDR", type = "Export", value = {
                format = "JPEG", enableHDRDisplay = true, maximumCompatibility = true,
                export_colorSpace = "p3_hdr", export_bitDepth = 8,
            } }
        ]] }
        local _, Handler, calls = setup({ files = files,
            photos = { helper.fakePhoto({ id = "1", path = "/1.jpg" }) } })
        local listed = Handler.listExportPresets({ include_settings = true }).presets[1]
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", settings = listed.settings, quality = 80 })
        local s = calls[1].exportSettings
        assert.are.equal("JPEG", s.LR_format)
        assert.is_true(s.LR_enableHDRDisplay)
        assert.is_true(s.LR_maximumCompatibility)
        assert.are.equal("p3_hdr", s.LR_export_colorSpace)
        assert.are.equal(8, s.LR_export_bitDepth)
        assert.are.equal(0.8, s.LR_jpeg_quality)

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "HDR",
            settings = { enableHDRDisplay = false, maximumCompatibility = false, export_colorSpace = "sRGB" } })
        assert.is_false(calls[2].exportSettings.LR_enableHDRDisplay)
        assert.is_false(calls[2].exportSettings.LR_maximumCompatibility)
        assert.are.equal("sRGB", calls[2].exportSettings.LR_export_colorSpace)
    end)

    it("leaves out values settings would refuse, so the rest can be passed back", function()
        local files = defaultFiles()
        files[ROOT .. "/F/Odd.lrtemplate"] =
            's = { title = "Odd", type = "Export", value = { format = "JPEG", tokens = "", '
            .. 'export_bitDepth = 12, extensionCase = "lowercase" } }'
        local ExportPresets, Handler, calls = setup({ files = files,
            photos = { helper.fakePhoto({ id = "1", path = "/1.jpg" }) } })
        local odd = byName(ExportPresets.list(nil, true), "Odd")
        assert.are.same({ format = "JPEG", extensionCase = "lowercase" }, odd.settings)
        local blue = byName(ExportPresets.list(nil, true), "BlueSky")
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", settings = blue.settings })
        assert.are.equal(1, #calls)
    end)

    it("rejects a non-boolean include_settings", function()
        local _, Handler = setup()
        assert.has_error(function() Handler.listExportPresets({ include_settings = "yes" }) end,
            "include_settings must be true or false")
        assert.is_not_nil(byName(Handler.listExportPresets({ include_settings = true }).presets, "BlueSky").settings)
    end)
end)

describe("HandlerExport.exportPhotos with settings", function()
    local function photo(id) return helper.fakePhoto({ id = id or "1", path = "/" .. (id or "1") .. ".jpg" }) end

    it("layers settings over the preset and keeps the rest", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky",
            settings = { embeddedMetadataOption = "copyrightOnly", tokens = "{{com.adobe.title}}",
                outputSharpeningOn = false, export_colorSpace = "AdobeRGB" } })
        local s = calls[1].exportSettings
        assert.are.equal("copyrightOnly", s.LR_embeddedMetadataOption)
        assert.are.equal("{{com.adobe.title}}", s.LR_tokens)
        assert.is_true(s.LR_renamingTokensOn)
        assert.is_false(s.LR_outputSharpeningOn)
        assert.are.equal("AdobeRGB", s.LR_export_colorSpace)
        assert.is_true(s.LR_removeLocationMetadata)
        assert.are.equal("/out", s.LR_export_destinationPathPrefix)
        assert.are.equal("rename", s.LR_collisionHandling)
        assert.are.equal("doNothing", s.LR_export_postProcessing)
    end)

    it("layers settings over the tool's defaults without a preset", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out",
            settings = { format = "DNG", DNG_lossyCompression = true, size_doConstrain = true,
                size_resizeType = "longEdge", size_maxHeight = 2560, size_units = "pixels" } })
        local s = calls[1].exportSettings
        assert.are.equal("DNG", s.LR_format)
        assert.is_true(s.LR_DNG_lossyCompression)
        assert.are.equal("longEdge", s.LR_size_resizeType)
        assert.are.equal(2560, s.LR_size_maxHeight)
    end)

    it("turns off a size limit when jpeg_quality is set alone", function()
        local files = { [ROOT .. "/F/Limit.lrtemplate"] =
            's = { title = "Limit", type = "Export", value = { format = "JPEG", jpeg_useLimitSize = true, jpeg_limitSize = 500 } }' }
        local _, Handler, calls = setup({ files = files, photos = { photo() } })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "Limit",
            settings = { jpeg_quality = 0.7 } })
        assert.are.equal(0.7, calls[1].exportSettings.LR_jpeg_quality)
        assert.is_false(calls[1].exportSettings.LR_jpeg_useLimitSize)
    end)

    it("continues numbering across photos when settings rename them", function()
        local _, Handler, calls = setup({ photos = { photo("1"), photo("2") } })
        Handler.exportPhotos({ photo_ids = { "1", "2" }, destination = "/out",
            settings = { renamingTokensOn = true, tokens = "Job-{{naming_sequenceNumber_3Digits}}", initialSequenceNumber = 10 } })
        assert.are.equal(10, calls[1].exportSettings.LR_initialSequenceNumber)
        assert.are.equal(11, calls[2].exportSettings.LR_initialSequenceNumber)
    end)

    it("refuses bad settings before exporting or creating a folder", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        local function refuses(settings, message, extra)
            local args = { photo_ids = { "1" }, destination = "/new", settings = settings }
            for k, v in pairs(extra or {}) do args[k] = v end
            assert.has_error(function() Handler.exportPhotos(args) end, message)
        end
        refuses({ export_postProcessing = "openInOtherApp" }, 'settings has unknown or unsupported property "export_postProcessing"')
        refuses({ LR_format = "JPEG" }, "settings.LR_format: leave out the LR_ prefix (use format)")
        refuses({ size_doConstrain = "yes" }, "settings.size_doConstrain must be true or false")
        refuses({ enableHDRDisplay = "true" }, "settings.enableHDRDisplay must be true or false")
        refuses({ maximumCompatibility = 1 }, "settings.maximumCompatibility must be true or false")
        refuses({ jpeg_quality = 70 }, "settings.jpeg_quality must be at most 1")
        refuses({ export_bitDepth = 12 }, "settings.export_bitDepth must be one of: 16, 8")
        refuses({ format = "jpeg" }, "settings.format must be one of: DNG, JPEG, ORIGINAL, PNG, PSD, TIFF")
        refuses({ tokens = "a\nb" }, "settings.tokens must not contain control characters")
        refuses({ initialSequenceNumber = 1.5 }, "settings.initialSequenceNumber must be a whole number")
        refuses({ size_maxWidth = 0 }, "settings.size_maxWidth must be above 0")
        refuses({}, "settings must contain at least one setting")
        refuses({ "JPEG" }, "settings must be an object, not an array")
        refuses({ jpeg_quality = 0.5 }, "Pass quality or settings.jpeg_quality, not both", { quality = 50 })
        refuses({ size_maxWidth = 100 }, "Pass width or settings.size_maxWidth, not both", { width = 50 })
        refuses({ format = "PNG" }, "Pass format or settings.format, not both", { format = "png" })
        assert.are.equal(0, #calls)
    end)

    it("refuses a size the merged settings leave incomplete", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out",
                settings = { size_doConstrain = true, size_resizeType = "percentage" } })
        end, "settings: size_percentage must be above 0")
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky",
                settings = { size_megapixels = 0.5, size_resizeType = "percentage" } })
        end, "settings: size_percentage must be above 0")
        assert.are.equal(0, #calls)
    end)
end)

describe("HandlerExport.exportPhotos with photos_per_session", function()
    local function photos(n)
        local list = {}
        for i = 1, n do
            list[i] = helper.fakePhoto({ id = tostring(i), path = "/" .. i .. ".jpg",
                croppedDimensions = { width = 6000, height = 4000 } })
        end
        return list
    end

    it("hands Lightroom groups of photos and continues numbering per group", function()
        local _, Handler, calls = setup({ photos = photos(5) })
        Handler.exportPhotos({ photo_ids = { "1", "2", "3", "4", "5" }, destination = "/out",
            photos_per_session = 2, settings = { renamingTokensOn = true, tokens = "x{{naming_sequenceNumber_3Digits}}" } })
        assert.are.equal(3, #calls)
        assert.are.equal(2, #calls[1].photosToExport)
        assert.are.equal(1, #calls[3].photosToExport)
        assert.are.equal(1, calls[1].exportSettings.LR_initialSequenceNumber)
        assert.are.equal(3, calls[2].exportSettings.LR_initialSequenceNumber)
        assert.are.equal(5, calls[3].exportSettings.LR_initialSequenceNumber)
    end)

    it("keeps one photo per session for a size worked out per photo", function()
        local files = { [ROOT .. "/F/Pct.lrtemplate"] =
            's = { title = "Pct", type = "Export", value = { size_doConstrain = true, size_resizeType = "percentage", size_percentage = 50 } }' }
        local _, Handler, calls = setup({ files = files, photos = photos(3) })
        Handler.exportPhotos({ photo_ids = { "1", "2", "3" }, destination = "/out", export_preset = "Pct",
            photos_per_session = 3 })
        assert.are.equal(3, #calls)
        assert.are.equal(3000, calls[1].exportSettings.LR_size_maxWidth)
    end)

    it("rejects an out-of-range photos_per_session", function()
        local _, Handler = setup({ photos = photos(1) })
        for _, n in ipairs({ 0, 51, 1.5, "2" }) do
            assert.has_error(function()
                Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", photos_per_session = n })
            end, "photos_per_session must be a whole number from 1 to 50")
        end
    end)
end)
