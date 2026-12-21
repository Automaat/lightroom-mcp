-- Research only. Bind the clone directory in a disposable bundle, never from a request.
local App = import 'LrApplication'
local Files = import 'LrFileUtils'
local Strings = import 'LrStringUtils'
local Tasks = import 'LrTasks'
local JSON = require 'JSON'
local fingerprint = require('BatchReceipt').fingerprint

local edge = 512
local fixtures = { chart = "chart.png", sky = "sky.ARW" }

local function snapshot(catalog, photo)
    local settings, state
    catalog:withReadAccessDo(function()
        settings = assert(photo:getDevelopSettings())
        state = {
            fingerprint = fingerprint(settings),
            exposure = settings.Exposure2012,
            orientation = assert(photo:getRawMetadata("orientation")),
            exported = photo:getRawMetadata("isExported"),
            editCount = photo:getRawMetadata("editCount"),
            lastEditTime = photo:getRawMetadata("lastEditTime"),
        }
    end)
    return settings, state
end

local function attempt(photo, settings, orientation, guard)
    local request, negative
    local delivered, thumbnailError = false, nil
    local stage = "thumbnail"
    local ok, result = Tasks.pcall(function()
        guard()
        request = photo:requestJpegThumbnail(edge, edge, function(_, message)
            delivered, thumbnailError = true, message
        end)
        guard()
        stage = "negative"
        local info = request.requestSet:loadNegativeInfo(edge, edge)
        negative = info and info.negative
        if not negative then return { outcome = "no_negative" } end
        stage = "quality"
        if negative:isFinalQuality() ~= true then return { outcome = "not_final" } end
        guard()
        stage = "parameters"
        local parameters = negative:makeParametersFromSettings(settings, true)
        if not parameters then return { outcome = "no_parameters" } end
        guard()
        stage = "render"
        local blob, w, h = negative:renderToJPEGBlob({
            width = edge, height = edge, orientation = orientation, parameters = parameters,
            bitDepth = 8, colorSpace = "sRGB", quality = 85, allowUpsampling = false,
            includeMetadata = false, includeColorProfile = true,
        })
        if not blob then return { outcome = "no_blob" } end
        assert(w > 0 and h > 0 and w <= edge and h <= edge, "invalid dimensions")
        local data = tostring(blob)
        assert(#data <= 3500000 and data:sub(1, 2) == "\255\216", "invalid JPEG")
        return { outcome = "candidate", width = w, height = h, jpeg = Strings.encodeBase64(data) }
    end)

    -- Attempt both releases even if rendering or the first release raised.
    local released = not negative or Tasks.pcall(function() negative:invalidateReference() end)
    -- The public request contract only promises a callback. Keep the handle
    -- alive until it arrives if this request has no cancellation method.
    local finished, disposition = Tasks.pcall(function()
        if not request then return "no_request" end
        if type(request.cancel) == "function" then
            assert(request:cancel() ~= false, "cancellation refused")
            return "cancelled"
        end
        for _ = 1, 200 do
            if delivered then break end
            Tasks.sleep(0.05)
        end
        assert(delivered, "thumbnail callback timed out")
        return "callback"
    end)
    if not released or not finished then
        return { outcome = "cleanup_failed", stage = stage, released = released,
            requestCleanup = tostring(disposition) }
    end
    if not ok then result = { outcome = "error", stage = stage, reason = tostring(result) } end
    result.requestCleanup = disposition
    result.thumbnailError = thumbnailError
    return result
end

return function(root)
    assert(root:match("^/.+/lrmcp%-616%-%w+$"), "expected a private clone directory")
    local path = root .. "/render616.lrcat"
    return function(args)
        local version = App.versionTable()
        assert(tostring(version.build) == "202611171809", "untested Lightroom build")
        local file = root .. "/" .. assert(fixtures[args.fixture], "unknown fixture")
        local marker = root .. "/lrmcp-live-catalog.json"
        local raw = assert(Files.readFile(marker))
        local manifest = JSON:decode(raw)
        assert(manifest.catalogPath == path, "wrong marker")
        local target = manifest.render616[args.fixture]
        assert(type(target.uuid) == "string" and target.uuid ~= "" and type(target.id) == "number",
            "missing fixture identity")
        local catalog = App.activeCatalog()
        assert(catalog:getPath() == path, "wrong catalog")
        local photo = assert(catalog:getPhotoByLocalId(target.id))
        local function guard()
            assert(App.activeCatalog():getPath() == path and Files.readFile(marker) == raw, "clone changed")
            assert(photo:getRawMetadata("uuid") == target.uuid and photo:getRawMetadata("path") == file
                and not photo:getRawMetadata("isVirtualCopy"), "wrong source")
        end
        guard()
        local settings, before = snapshot(catalog, photo)
        local input = {}
        for key, value in pairs(settings) do input[key] = value end
        if args.exposure ~= nil then
            assert(args.exposure == -1 or args.exposure == 1, "unexpected exposure")
            input.Exposure2012 = args.exposure
        end
        local result = attempt(photo, input, before.orientation, guard)
        guard()
        local _, after = snapshot(catalog, photo)
        result.before, result.after = before, after
        result.inputExposure = input.Exposure2012
        return result
    end
end
