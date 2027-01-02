local helper = require 'spec_helper'

local function sidecar(attributes, rating)
    return '<x:xmpmeta><rdf:RDF><rdf:Description rdf:about="" xmp:Rating="' .. (rating or 0) .. '" '
        .. attributes .. '>\n<crss:SavedSettings><rdf:Description crs:Exposure2012="+4.00"/></crss:SavedSettings>'
        .. '</rdf:Description></rdf:RDF></x:xmpmeta>'
end

local SETTINGS = { Exposure2012 = 0.35, Shadows2012 = 46, WhiteBalance = "As Shot", Temperature = 5200, HasCrop = false }
local MATCHING = sidecar('crs:Exposure2012="+0.35" crs:Shadows2012="+46" crs:WhiteBalance="As Shot" crs:HasCrop="False"', 3)
local STALE = sidecar('crs:Exposure2012="0.00" crs:Shadows2012="+46" crs:WhiteBalance="As Shot"', 3)

-- Files are { text, stamp }. saveMetadata queues opts.writes, which lands after opts.delay polls.
local function setup(opts)
    local photo = helper.fakePhoto({ id = 1, path = "/a.arw", fileFormat = opts.format or "RAW",
        isVirtualCopy = opts.copy or false, rating = 3, developSettings = SETTINGS })
    local catalog = helper.fakeCatalog({ photos = { photo } })
    local files = { ["/a.arw"] = { "raw", 1 }, ["/a.xmp"] = opts.text and { opts.text, 1 } or nil }
    local calls, polls = { save = 0 }, nil
    catalog.getTargetPhotos = function() return { photo } end
    catalog.setSelectedPhotos = function() end
    local read = photo.getRawMetadata
    function photo:getRawMetadata(key)
        if key == "metadataStatus" then
            if not opts.status then error("Unknown key") end
            return opts.status
        end
        if key == "lastEditTime" then return opts.edited end
        return read(self, key)
    end
    function photo:saveMetadata()
        assert.is_false(catalog.isInsideReadAccess())
        calls.save = calls.save + 1
        polls = 0
    end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = { switchToModule = function() end, gridView = function() end },
        LrDate = { currentTime = function() return 0 end },
        LrTasks = { pcall = pcall },
        LrPathUtils = {
            extension = function(path) return path:match("%.(%w+)$") end,
            replaceExtension = function(path, ext) return (path:gsub("%w+$", ext)) end,
        },
        LrFileUtils = {
            exists = function(path) return files[path] and "file" or false end,
            readFile = function(path) return files[path][1] end,
            fileAttributes = function(path)
                return { fileSize = #files[path][1], fileModificationDate = files[path][2] }
            end,
        },
    })
    package.loaded.DevelopSession = {
        run = function(_, _, _, body) return body({}) end,
        activate = function() return true end,
        waitFor = function(predicate)
            for _ = 1, 5 do
                if predicate() then return true end
                if polls then
                    polls = polls + 1
                    if opts.writes and polls == (opts.delay or 1) then files["/a.xmp"] = { opts.writes, 2 } end
                end
            end
            return false
        end,
    }
    package.loaded.PhotoLookup = nil
    package.loaded.HandlerXmp = nil
    local Handler = require 'HandlerXmp'
    return function(mode, confirm, context)
        return Handler.saveXmpMetadata({ photo_ids = { 1 }, mode = mode, confirm = confirm }, context)
    end, calls
end

describe("HandlerXmp.saveXmpMetadata", function()
    local session = package.loaded.DevelopSession
    after_each(function()
        package.loaded.DevelopSession = session
        package.loaded.HandlerXmp = nil
        package.loaded.PhotoLookup = nil
    end)

    it("checks without saving and lists what differs", function()
        local run, calls = setup({ text = STALE })
        local r = run("check")
        assert.is_false(r.success)
        assert.are.equal("differs", r.results[1].status)
        assert.are.same({ { key = "Exposure2012", catalog = "0.35", xmp = "0.00" } }, r.results[1].differences)
        assert.are.equal(0, calls.save)
        assert.are.equal("matches", (setup({ text = MATCHING }))("check").results[1].status)
        assert.are.equal("no_sidecar", (setup({}))("check").results[1].status)
    end)

    it("waits for the delayed file and verifies its values", function()
        local run, calls = setup({ text = STALE, status = "hasBeenChanged", writes = MATCHING, delay = 3 })
        local r = run("save")
        assert.is_true(r.success)
        assert.are.equal("verified", r.results[1].status)
        assert.are.equal(1, calls.save)
        assert.are.equal("verified", (setup({ writes = MATCHING }))("save").results[1].status)
    end)

    it("reports a file that never changes or still differs", function()
        assert.are.equal("unverified", (setup({ text = STALE, status = "hasBeenChanged" }))("save").results[1].status)
        local r = (setup({ text = STALE, status = "hasBeenChanged", writes = STALE }))("save")
        assert.is_false(r.success)
        assert.are.equal("differs", r.results[1].status)
    end)

    it("needs confirmation when the sidecar may be newer", function()
        for _, status in ipairs({ "changedOnDisk", "conflict", false }) do
            local run, calls = setup({ text = STALE, status = status or nil, writes = MATCHING })
            assert.are.equal("needs_confirm", run("save").results[1].status)
            assert.are.equal(0, calls.save)
            assert.are.equal("verified", run("save", true).results[1].status)
        end
    end)

    it("compares dates when Lightroom reports no status", function()
        local run, calls = setup({ text = STALE, edited = 5, writes = MATCHING })
        assert.are.equal("catalog_newer", run("check").results[1].metadata_status)
        assert.are.equal("verified", run("save").results[1].status)
        assert.are.equal(1, calls.save)
        run, calls = setup({ text = STALE, edited = 0.5, writes = MATCHING })
        assert.are.equal("needs_confirm", run("save").results[1].status)
        run, calls = setup({ text = MATCHING, edited = 0.5, writes = MATCHING })
        assert.are.equal("unchanged", run("save").results[1].status)
        assert.are.equal(0, calls.save)
        assert.are.equal("verified", run("save", true).results[1].status)
    end)

    it("accepts a sidecar without settings only for an unedited photo", function()
        setup({})
        local Handler = require 'HandlerXmp'
        local function differs(settings)
            local _, found = Handler.compare(settings, 0, sidecar('crs:RawFileName="a.arw"'))
            return #found
        end
        assert.are.equal(0, differs({ Sharpness = 40, ColorNoiseReduction = 25 }))
        assert.are.equal(1, differs({ Sharpness = 30, ColorNoiseReduction = 25 }))
        assert.are.equal(1, differs({ Sharpness = 40, Highlights2012 = -15 }))
    end)

    it("leaves a current sidecar alone and skips photos without one", function()
        local run, calls = setup({ text = MATCHING, status = "upToDate" })
        assert.are.equal("unchanged", run("save").results[1].status)
        assert.are.equal(0, calls.save)
        assert.are.equal("skipped", (setup({ copy = true }))("save").results[1].status)
        assert.are.equal("skipped", (setup({ format = "TIFF" }))("save").results[1].status)
    end)

    it("stops on cancel and returns the rest", function()
        local r = (setup({ text = STALE }))("check", nil, { isCanceled = function() return true end })
        assert.is_false(r.complete)
        assert.are.same({ "1" }, r.remaining_ids)
    end)

    it("allows only the rounding of the printed digits", function()
        setup({})
        local Handler = require 'HandlerXmp'
        local function differs(settings, attributes)
            local _, found = Handler.compare(settings, 0, sidecar(attributes))
            return #found
        end
        assert.are.equal(0, differs({ CropAngle = 1.38004 }, 'crs:CropAngle="1.38"'))
        assert.are.equal(1, differs({ CropAngle = 1.39 }, 'crs:CropAngle="1.38"'))
        assert.are.equal(1, differs({ Texture = 12 }, 'crs:Exposure2012="0.00"'))
        assert.are.equal(0, differs({ Texture = 0, Version = "18.1" }, 'crs:Exposure2012="0.00" crs:Version="14.4"'))
        assert.are.equal(0, differs({ Texture = 0 }, 'crs:Exposure2012="0.00"'))
    end)
end)
