local helper = require 'spec_helper'

local function setup(opts)
    opts = opts or {}
    local exportSessionCalls = {}
    local catalog = helper.fakeCatalog({ photos = opts.photos or {} })
    -- path -> false | "file" | "directory", as LrFileUtils.exists answers; unlisted paths are directories
    local paths = opts.paths or {}
    local createdDirs = {}
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrFileUtils = {
            fileAttributes = opts.fileAttributes,
            exists = function(path)
                if paths[path] == nil then return "directory" end
                return paths[path]
            end,
            createAllDirectories = function(path)
                table.insert(createdDirs, path)
                if not opts.createFails then paths[path] = "directory" end
            end,
        },
        LrPathUtils = {
            child = function(dir, name) return dir .. "/" .. name end,
            getStandardFilePath = function() return "/home/u" end,
        },
        LrExportSession = function(args)
            table.insert(exportSessionCalls, args)
            return {
                doExportOnCurrentTask = function() end,
                renditions = function() return (opts.renditions or helper.fakeRenditions)(args) end,
            }
        end,
    })
    if opts.clock then
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrLogger = helper.defaultLrLogger(),
            LrDate = { currentTime = opts.clock },
            LrFileUtils = { exists = function() return "directory" end },
            LrPathUtils = {},
            LrExportSession = function(args)
                table.insert(exportSessionCalls, args)
                return {
                    doExportOnCurrentTask = function() end,
                    renditions = function() return helper.fakeRenditions(args) end,
                }
            end,
        })
    end
    package.loaded.ExportPresets = nil
    package.loaded.HandlerExport = nil
    return catalog, require 'HandlerExport', exportSessionCalls, createdDirs
end

describe("HandlerExport.exportPhotos", function()
    describe("opt-in manifest", function()
        local function writeFixture(path, bytes)
            local file = assert(io.open(path, "wb"))
            assert(file:write(bytes))
            assert(file:close())
        end

        local function render(id, path, message)
            return {
                photo = id and { localIdentifier = id },
                destinationPath = "/out/guessed.jpg",
                waitForRender = function() return not message, message or path end,
            }
        end

        local function batch(renders, paths)
            local master = helper.fakePhoto({ id = "1", path = "/a/same.jpg" })
            local copy = helper.fakePhoto({ id = "2", path = "/a/same.jpg", masterPhoto = master,
                isVirtualCopy = true, uuid = "copy-uuid" })
            local other = helper.fakePhoto({ id = "3", path = "/b/same.jpg" })
            local _, handler, calls, created = setup({
                photos = { master, copy, other }, paths = paths,
                renditions = function() return ipairs(renders) end,
                fileAttributes = function(path)
                    local file = assert(io.open(path, "rb"))
                    local bytes = file:seek("end")
                    file:close()
                    return { fileSize = bytes }
                end,
            })
            return handler, { destination = "/out", photo_ids = { "1", "99", "2", "3" },
                include_manifest = true, photos_per_session = 3 }, calls, created
        end

        it("uses final renamed paths and measured dimensions in input order across skips and copies", function()
            local base = os.tmpname()
            local first, second = base .. "-proof.jpg", base .. "-proof-2.png"
            local jpeg = "\255\216\255\225\0\4ab\255\192\0\11\8\0\200\1\44\1\1\17\0"
            local png = "\137PNG\r\n\26\n\0\0\0\13IHDR\0\0\1\0\0\0\0\128"
            writeFixture(first, jpeg)
            writeFixture(second, png)
            local handler, args, calls = batch({ render(2, second), render(1, first) },
                { [first] = "file", [second] = "file" })
            args.settings = { renamingTokensOn = true, tokens = "proof" }
            args.on_existing = "skip"
            local ok, r = pcall(handler.exportPhotos, args)
            os.remove(first)
            os.remove(second)
            os.remove(base)
            assert.is_true(ok, tostring(r))
            assert.are.equal("skip", calls[1].exportSettings.LR_collisionHandling)
            assert.are.equal("proof", calls[1].exportSettings.LR_tokens)
            assert.are.equal(string.rep("a", 64), r.catalog_id)
            assert.are.same({
                { id = "1", uuid = "uuid-1", status = "exported", path = first, format = "jpeg",
                    width = 300, height = 200, bytes = #jpeg },
                { status = "missing" },
                { id = "2", uuid = "copy-uuid", status = "exported", path = second, format = "png",
                    width = 256, height = 128, bytes = #png },
                { id = "3", uuid = "uuid-3", status = "skipped" },
            }, r.manifest)
            assert.are.same({ 2, 1, { "99" } }, { r.exported, r.skipped, r.missing })
        end)

        it("leaves failures and cancelled rows without output paths", function()
            local handler, args = batch({ render(2, "/out/gone.jpg"), render(1, nil, "disk full") },
                { ["/out/gone.jpg"] = false })
            args.photos_per_session = 2
            local started = false
            local r = handler.exportPhotos(args, {
                isCanceled = function() return started end, report = function() started = true end,
            })
            assert.are.same({ { id = "2", reason = "Lightroom wrote no file" },
                { id = "1", reason = "disk full" } }, r.failed)
            assert.are.equal("failed", r.manifest[1].status)
            assert.are.equal("failed", r.manifest[3].status)
            assert.is_nil(r.manifest[3].path)
            assert.are.equal("not_attempted", r.manifest[4].status)
            assert.are.same({ "3" }, r.remaining_ids)
        end)

        it("recovers a retry id only for one anonymous failure and one unmatched photo", function()
            local renders = { render(nil, nil, "disk full") }
            local handler, args = batch(renders)
            args.photo_ids = { "1" }
            local single = handler.exportPhotos(args)
            assert.are.same({ { id = "1", reason = "disk full" } }, single.failed)
            assert.are.equal("failed", single.manifest[1].status)
            assert.is_nil(single.unmatched_renditions)

            args.photo_ids = { "1", "2" }
            args.on_existing = "skip"
            local ambiguous = handler.exportPhotos(args)
            assert.is_nil(ambiguous.failed[1].id)
            assert.are.equal(1, ambiguous.unmatched_renditions)
            assert.are.equal("uncertain", ambiguous.manifest[1].status)
            assert.are.equal("uncertain", ambiguous.manifest[2].status)

            renders[2] = render(2, nil, "offline")
            local grouped = handler.exportPhotos(args)
            assert.are.same({ { id = "1", reason = "disk full" }, { id = "2", reason = "offline" } }, grouped.failed)
            assert.are.equal("failed", grouped.manifest[1].status)
            assert.is_nil(grouped.manifest[1].path)
            assert.is_nil(grouped.unmatched_renditions)
        end)

        it("does not guess missing, foreign, or duplicate rendition identities", function()
            local path = "/out/ambiguous.jpg"
            for _, renders in ipairs({
                { render(nil, path) }, { render(77, path) }, { render(1, path), render(1, path) },
            }) do
                local handler, args = batch(renders, { [path] = "file" })
                args.on_existing = "skip"
                local r = handler.exportPhotos(args)
                assert.are.equal(#renders, r.exported)
                assert.are.equal(#renders, r.unmatched_renditions)
                assert.are.equal(0, r.skipped)
                for _, i in ipairs({ 1, 3, 4 }) do
                    assert.are.equal("uncertain", r.manifest[i].status)
                    assert.is_nil(r.manifest[i].path)
                end
            end
        end)

        it("keeps a verified path when the output header cannot supply dimensions", function()
            local path = os.tmpname()
            local handler, args = batch({ render(1, path) }, { [path] = "file" })
            local r = handler.exportPhotos(args)
            os.remove(path)
            assert.are.equal("exported", r.manifest[1].status)
            assert.are.equal(path, r.manifest[1].path)
            assert.is_true(r.manifest[1].metadata_incomplete)
            assert.is_nil(r.manifest[1].width)
        end)

        it("measures a little-endian TIFF and avoids the preview in a DNG", function()
            local base = os.tmpname()
            local tif, dng = base .. ".tif", base .. ".dng"
            local header = "II\42\0\8\0\0\0\2\0"
                .. "\0\1\3\0\1\0\0\0\0\4\0\0"
                .. "\1\1\4\0\1\0\0\0\0\3\0\0"
            writeFixture(tif, header)
            writeFixture(dng, header)
            local handler, args = batch({ render(1, tif), render(2, dng) }, { [tif] = "file", [dng] = "file" })
            local r = handler.exportPhotos(args)
            os.remove(tif)
            os.remove(dng)
            os.remove(base)
            assert.are.equal(1024, r.manifest[1].width)
            assert.are.equal(768, r.manifest[1].height)
            assert.are.equal("tiff", r.manifest[1].format)
            assert.is_nil(r.manifest[3].width)
            assert.is_true(r.manifest[3].metadata_incomplete)
        end)

        it("invalidates both proofs if the same output path is overwritten", function()
            local path = "/out/shared.jpg"
            local handler, args = batch({ render(1, path), render(2, path) }, { [path] = "file" })
            args.on_existing = "overwrite"
            local r = handler.exportPhotos(args)
            assert.are.equal("uncertain", r.manifest[1].status)
            assert.is_nil(r.manifest[1].path)
            assert.are.equal("uncertain", r.manifest[3].status)
            assert.are.equal("failed", r.manifest[4].status)
        end)

        it("bounds opt-in calls before creating a folder and leaves ordinary exports unchanged", function()
            local handler, args, calls, created = batch({}, { ["/out"] = false })
            for i = 1, 101 do args.photo_ids[i] = "1" end
            assert.has_error(function() handler.exportPhotos(args) end, "include_manifest accepts at most 100 photo_ids")
            args.include_manifest = 1
            assert.has_error(function() handler.exportPhotos(args) end, "include_manifest must be a boolean")
            assert.are.same({}, calls)
            assert.are.same({}, created)
            args.include_manifest = false
            local r = handler.exportPhotos(args)
            assert.is_nil(r.manifest)
            assert.is_nil(r.catalog_id)
            assert.are.equal("rename", calls[1].exportSettings.LR_collisionHandling)
        end)
    end)

    it("converts quality to Lightroom's 0 to 1 scale", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", quality = 50 })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })
        assert.are.equal(0.5, calls[1].exportSettings.LR_jpeg_quality)
        assert.are.equal(0.9, calls[2].exportSettings.LR_jpeg_quality)
    end)

    it("refuses a second export while one runs, and frees the lock afterwards", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })
        local secondError
        local context = {
            isCanceled = function()
                local ok, message = pcall(Handler.exportPhotos, { photo_ids = { "1" }, destination = "/out" })
                secondError = not ok and message or nil
                return false
            end,
            report = function() end,
        }
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" }, context)
        assert.is_truthy(secondError:find("export_photos is already running; wait for it to finish, then call again", 1, true))

        assert.has_error(function() Handler.exportPhotos({ photo_ids = { "1" } }) end, "destination is required")
        assert.are.equal(1, Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" }).exported)
    end)

    it("stops waiting for an export stuck on one photo", function()
        local now = 1000
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p }, clock = function() return now end })
        local outcomes = {}
        local function retryAfter(seconds)
            now = now + seconds
            local ok = pcall(Handler.exportPhotos, { photo_ids = { "1" }, destination = "/out" })
            table.insert(outcomes, ok)
        end
        local called = false
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" }, {
            isCanceled = function()
                if called then return false end
                called = true
                retryAfter(299)
                retryAfter(1)
                return false
            end,
            report = function() end,
        })
        assert.are.same({ false, true }, outcomes)
    end)

    it("counts each photo of a group and reports one Lightroom did not render", function()
        local photos = { helper.fakePhoto({ id = "1", path = "/1.jpg" }), helper.fakePhoto({ id = "2", path = "/2.jpg" }),
            helper.fakePhoto({ id = "3", path = "/3.jpg" }) }
        local _, Handler, calls = setup({ photos = photos })
        local r = Handler.exportPhotos({ photo_ids = { "1", "2", "3" }, destination = "/out", photos_per_session = 3 })
        assert.are.equal(1, #calls)
        assert.are.equal(3, r.exported)

        local original = helper.fakeRenditions
        helper.fakeRenditions = function(session)
            local onlyFirst = { photosToExport = { session.photosToExport[1] }, exportSettings = session.exportSettings }
            return original(onlyFirst)
        end
        local ok, result = pcall(Handler.exportPhotos, { photo_ids = { "1", "2" }, destination = "/out", photos_per_session = 2 })
        helper.fakeRenditions = original
        assert.is_true(ok, tostring(result))
        assert.are.equal(1, result.exported)
        assert.are.same({ { id = "2", reason = "Lightroom rendered no file" } }, result.failed)
    end)

    it("matches a rendition to its photo by id, not by position", function()
        local photos = { helper.fakePhoto({ id = "1", path = "/1.jpg" }), helper.fakePhoto({ id = "2", path = "/2.jpg" }) }
        local _, Handler = setup({ photos = photos })
        local original = helper.fakeRenditions
        helper.fakeRenditions = function(session)
            -- Lightroom rendered only photo 2 and names it with its own object.
            local onlySecond = { photosToExport = { { localIdentifier = session.photosToExport[2].localIdentifier } },
                exportSettings = session.exportSettings }
            return original(onlySecond)
        end
        local ok, result = pcall(Handler.exportPhotos, { photo_ids = { "1", "2" }, destination = "/out",
            photos_per_session = 2 })
        helper.fakeRenditions = original
        assert.is_true(ok, tostring(result))
        assert.are.equal(1, result.exported)
        assert.are.same({ { id = "1", reason = "Lightroom rendered no file" } }, result.failed)
    end)

    it("keeps the lock longer for a group of photos", function()
        local now = 1000
        local photos = {}
        for i = 1, 3 do photos[i] = helper.fakePhoto({ id = tostring(i), path = "/" .. i .. ".jpg" }) end
        local _, Handler = setup({ photos = photos, clock = function() return now end })
        local outcomes = {}
        local function retryAfter(seconds)
            now = now + seconds
            local ok = pcall(Handler.exportPhotos, { photo_ids = { "1" }, destination = "/out" })
            table.insert(outcomes, ok)
        end
        local called = false
        Handler.exportPhotos({ photo_ids = { "1", "2", "3" }, destination = "/out", photos_per_session = 3 }, {
            isCanceled = function()
                if called then return false end
                called = true
                return false
            end,
            report = function(_, done)
                if done == 0 then
                    retryAfter(300)
                    retryAfter(59)
                    retryAfter(1)
                end
            end,
        })
        assert.are.same({ false, false, true }, outcomes)
    end)

    it("checks photos_per_session before creating the folder", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls, createdDirs = setup({ photos = { p }, paths = { ["/new"] = false } })
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/new", photos_per_session = 0 })
        end, "photos_per_session must be a whole number from 1 to 50")
        assert.are.equal(0, #createdDirs)
        assert.are.equal(0, #calls)
    end)

    it("lists ids that match no photo", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })
        local r = Handler.exportPhotos({ photo_ids = { "1", "999" }, destination = "/out" })
        assert.are.equal(1, r.exported)
        assert.are.same({ "999" }, r.missing)
    end)

    describe("rendition results", function()
        local function exportWith(renditions, args)
            local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
            local catalog = helper.fakeCatalog({ photos = { p } })
            helper.installImport({
                LrApplication = { activeCatalog = function() return catalog end },
                LrLogger = helper.defaultLrLogger(),
                LrFileUtils = { exists = function(path) return path == "/out" and "directory" or false end },
                LrPathUtils = { child = function(dir, name) return dir .. "/" .. name end },
                LrExportSession = function()
                    return {
                        doExportOnCurrentTask = function() end,
                        renditions = function()
                            local index = 0
                            return function()
                                index = index + 1
                                if renditions[index] then return index, renditions[index] end
                            end
                        end,
                    }
                end,
            })
            package.loaded.HandlerExport = nil
            local request = { photo_ids = { "1" }, destination = "/out" }
            for key, value in pairs(args or {}) do request[key] = value end
            return require('HandlerExport').exportPhotos(request)
        end

        it("counts a skipped existing file as skipped, not exported", function()
            local r = exportWith({}, { on_existing = "skip" })
            assert.is_true(r.success)
            assert.are.equal(0, r.exported)
            assert.are.equal(1, r.skipped)
        end)

        it("reports a render Lightroom refused", function()
            local r = exportWith({ { waitForRender = function() return false, "could not be written" end } })
            assert.is_false(r.success)
            assert.are.equal(0, r.exported)
            assert.are.same({ { id = "1", reason = "could not be written" } }, r.failed)
        end)

        it("reports a render that left no file", function()
            local r = exportWith({ { waitForRender = function() return true, "/out/a.jpg" end } })
            assert.is_false(r.success)
            assert.are.equal("Lightroom wrote no file", r.failed[1].reason)
        end)

        it("reports no rendition when not skipping", function()
            local r = exportWith({})
            assert.is_false(r.success)
            assert.are.equal(0, r.skipped)
        end)
    end)

    it("reports rising progress with the photo currently being exported", function()
        local photos = {
            helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg" }),
            helper.fakePhoto({ id = "2", path = "/b.jpg", fileName = "b.jpg" }),
        }
        local _, Handler, calls = setup({ photos = photos })
        local progress = {}
        local context = {
            isCanceled = function() return false end,
            report = function(_, completed, total, message)
                progress[#progress + 1] = { completed, total, message, exported = #calls }
            end,
        }

        Handler.exportPhotos({ photo_ids = { "1", "2" }, destination = "/out" }, context)

        assert.are.same({
            { 0, 2, "a.jpg", exported = 0 },
            { 1, 2, "b.jpg", exported = 1 },
            { 2, 2, "b.jpg", exported = 2 },
        }, progress)
    end)

    it("cancel keeps finished exports and leaves later photos untouched", function()
        local photos = {
            helper.fakePhoto({ id = "1", path = "/a.jpg" }),
            helper.fakePhoto({ id = "2", path = "/b.jpg" }),
            helper.fakePhoto({ id = "3", path = "/c.jpg" }),
            helper.fakePhoto({ id = "4", path = "/d.jpg" }),
            helper.fakePhoto({ id = "5", path = "/e.jpg" }),
        }
        local _, Handler, calls = setup({ photos = photos })
        local context = { isCanceled = function() return #calls >= 2 end, report = function() end }

        local r = Handler.exportPhotos({ photo_ids = { "1", "2", "3", "4", "5" }, destination = "/out" }, context)

        assert.are.equal(2, r.exported)
        assert.is_nil(r.message)
        assert.is_false(r.complete)
        assert.are.same({ "3", "4", "5" }, r.remaining_ids)
        assert.are.equal(2, #calls)
    end)

    it("exports found photos with default JPEG settings", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })

        assert.is_true(r.success)
        assert.are.equal(1, r.exported)
        assert.are.equal("/out", r.destination)
        assert.are.equal("JPEG", calls[1].exportSettings.LR_format)
        assert.are.equal("sRGB", calls[1].exportSettings.LR_export_colorSpace)
        assert.is_nil(calls[1].exportSettings.LR_enableHDRDisplay)
        assert.is_nil(calls[1].exportSettings.LR_maximumCompatibility)
        -- Lightroom's jpeg_quality is 0-1; the tool's quality is 0-100.
        assert.are.equal(0.9, calls[1].exportSettings.LR_jpeg_quality)
    end)

    it("creates a missing destination folder before exporting", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls, createdDirs = setup({ photos = { p }, paths = { ["/out/new"] = false } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out/new" })

        assert.is_true(r.success)
        assert.are.same({ "/out/new" }, createdDirs)
        assert.are.equal("/out/new", calls[1].exportSettings.LR_export_destinationPathPrefix)
    end)

    it("leaves an existing destination folder alone", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, _, createdDirs = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })

        assert.are.same({}, createdDirs)
    end)

    it("rejects a destination that is a file, without exporting", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p }, paths = { ["/out.jpg"] = "file" } })

        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out.jpg" })
        end, "destination is not a directory: /out.jpg")
        assert.are.equal(0, #calls)
    end)

    it("says the folder could not be created when creating it fails", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p }, paths = { ["/ro/sub"] = false }, createFails = true })

        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/ro/sub" })
        end, "could not create destination folder: /ro/sub")
        assert.are.equal(0, #calls)
    end)

    it("creates no folder when another argument is rejected", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        for _, bad in ipairs({
            { format = "gif", err = "format must be one of: jpeg, png, tiff, original" },
            { on_existing = "bogus", err = "on_existing must be one of: rename, overwrite, skip" },
            { quality = "high", err = "quality must be a number between 0 and 100" },
            { quality = 101, err = "quality must be a number between 0 and 100" },
            { quality = -1, err = "quality must be a number between 0 and 100" },
        }) do
            local _, Handler, calls, createdDirs = setup({ photos = { p }, paths = { ["/out/new"] = false } })

            assert.has_error(function()
                Handler.exportPhotos({
                    photo_ids = { "1" }, destination = "/out/new", format = bad.format,
                    on_existing = bad.on_existing, quality = bad.quality,
                })
            end, bad.err)
            assert.are.same({}, createdDirs)
            assert.are.equal(0, #calls)
        end
    end)

    it("rejects an empty, relative or control-character destination before creating anything", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        for destination, err in pairs({
            [""] = "destination is required",
            ["  "] = "destination is required",
            ["relative/x"] = "destination must be an absolute path",
            ["~x"] = "destination must be an absolute path",
            ["/out/a\nb"] = "destination must not contain control characters",
        }) do
            local _, Handler, calls, createdDirs = setup({ photos = { p }, paths = { [destination] = false } })

            assert.has_error(function()
                Handler.exportPhotos({ photo_ids = { "1" }, destination = destination })
            end, err)
            assert.are.same({}, createdDirs)
            assert.are.equal(0, #calls)
        end
    end)

    it("expands a leading ~/ to the home folder", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls, createdDirs = setup({ photos = { p }, paths = { ["/home/u/out"] = false } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "~/out" })

        assert.are.same({ "/home/u/out" }, createdDirs)
        assert.are.equal("/home/u/out", calls[1].exportSettings.LR_export_destinationPathPrefix)
        assert.are.equal("/home/u/out", r.destination)
    end)

    it("accepts only Windows absolute paths on Windows", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })
        _G.WIN_ENV = true
        local results = {}
        for _, path in ipairs({ "C:\\out", "C:/out", "\\\\srv\\s", "C:out", "/out" }) do
            results[path] = pcall(Handler.exportPhotos, { photo_ids = { "1" }, destination = path })
        end
        _G.WIN_ENV = nil

        assert.are.same({
            ["C:\\out"] = true,
            ["C:/out"] = true,
            ["\\\\srv\\s"] = true,
            ["C:out"] = false,
            ["/out"] = false,
        }, results)
    end)

    it("never lets Lightroom prompt about existing files", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })
        assert.are.equal("rename", calls[1].exportSettings.LR_collisionHandling)

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", on_existing = "overwrite" })
        assert.are.equal("overwrite", calls[2].exportSettings.LR_collisionHandling)

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", on_existing = "skip" })
        assert.are.equal("skip", calls[3].exportSettings.LR_collisionHandling)
    end)

    it("rejects an unknown on_existing mode, including Lightroom's own ask", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })

        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", on_existing = "ask" })
        end, "on_existing must be one of: rename, overwrite, skip")
    end)

    it("rejects an unsupported format instead of silently exporting another", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })

        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", format = "bmp" })
        end, "format must be one of: jpeg, png, tiff, original")
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", format = 7 })
        end, "format must be one of: jpeg, png, tiff, original")
    end)

    it("applies width/height constraint", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", width = 2000 })

        local s = calls[1].exportSettings
        assert.is_true(s.LR_size_doConstrain)
        assert.are.equal("wh", s.LR_size_resizeType)
        assert.are.equal("pixels", s.LR_size_units)
        assert.are.equal(2000, s.LR_size_maxWidth)
        assert.are.equal(65000, s.LR_size_maxHeight)
        assert.is_true(s.LR_size_doNotEnlarge)
    end)

    it("maps format strings", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", format = "tiff" })
        assert.are.equal("TIFF", calls[1].exportSettings.LR_format)
    end)

    it("requires photo_ids and destination", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.exportPhotos({ destination = "/x" }) end)
        assert.has_error(function() Handler.exportPhotos({ photo_ids = { "1" } }) end)
    end)

    it("errors when no photos match", function()
        local _, Handler = setup({ photos = {} })
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "missing" }, destination = "/out" })
        end)
    end)

    it("resolves photos OUTSIDE the read-access gate", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ photos = { p } })

        local r = Handler.exportPhotos({ photo_ids = { "/a.jpg" }, destination = "/out" })

        assert.are.equal(1, r.exported)
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("runs the export after releasing catalog read access", function()
        -- Holding read access for the whole export wedged the bridge on
        -- macOS (issue #128). The lock must be released before
        -- doExportOnCurrentTask runs.
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local insideReadAccess = false
        local exportRanInsideReadAccess = nil
        local catalog = helper.fakeCatalog({ photos = { p } })
        local realWithRead = catalog.withReadAccessDo
        catalog.withReadAccessDo = function(self, fn)
            insideReadAccess = true
            realWithRead(self, fn)
            insideReadAccess = false
        end
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrLogger = helper.defaultLrLogger(),
            LrFileUtils = { exists = function() return "directory" end },
            LrPathUtils = {},
            LrExportSession = function()
                return {
                    doExportOnCurrentTask = function()
                        exportRanInsideReadAccess = insideReadAccess
                    end,
                    renditions = function() return helper.fakeRenditions({ photosToExport = { "x" }, exportSettings = {} }) end,
                }
            end,
        })
        package.loaded.ExportPresets = nil
        package.loaded.HandlerExport = nil
        local Handler = require 'HandlerExport'

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })

        assert.is_true(r.success)
        assert.are.equal(1, r.exported)
        assert.is_false(exportRanInsideReadAccess)
    end)
end)

describe("HandlerExport.exportPhotoMetadata", function()
    local JSON = require 'JSON'
    local createdDirs

    local function setupMetadata(opts)
        opts = opts or {}
        createdDirs = {}
        local catalog = helper.fakeCatalog({
            photos = opts.photos or {}, targetPhotos = opts.targetPhotos, targetPhoto = opts.targetPhoto,
        })
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrLogger = helper.defaultLrLogger(),
            LrFileUtils = {
                exists = function(path)
                    if opts.existingDir == path then return "directory" end
                    if opts.missingDir == path then return false end
                    local f = io.open(path, "r")
                    if f then f:close() return "file" end
                    return false
                end,
                createAllDirectories = function(path) table.insert(createdDirs, path) end,
                delete = function(path) os.remove(path) end,
            },
            LrPathUtils = {
                parent = function(path) return (path:match("^(.*)[/\\][^/\\]*$")) end,
                child = function(dir, name) return dir .. "/" .. name end,
                getStandardFilePath = function() return opts.home or "/home/u" end,
            },
            LrExportSession = function() return { doExportOnCurrentTask = function() end } end,
        })
        package.loaded.ExportPresets = nil
        package.loaded.HandlerExport = nil
        return catalog, require 'HandlerExport'
    end

    local function tempJson()
        local base = os.tmpname()
        os.remove(base)
        return base .. ".json"
    end

    local function readJson(path)
        local file = assert(io.open(path, "r"))
        local text = file:read("*a")
        file:close()
        os.remove(path)
        return JSON:decode(text)
    end

    local function photoOne()
        local places = helper.fakeKeyword("Places")
        local paris = helper.fakeKeyword("Paris", { parent = places })
        return helper.fakePhoto({
            id = 11,
            uuid = "UUID-11",
            path = "/p/a.dng",
            fileName = "a.dng",
            fileFormat = "DNG",
            isVirtualCopy = false,
            dateTimeOriginalISO8601 = "2016-03-13T15:03:39",
            dimensions = { width = 3648, height = 5472 },
            croppedDimensions = { width = 3000, height = 4500 },
            rating = 4,
            title = "A title",
            caption = "",
            gps = { latitude = 51.5, longitude = -0.12 },
            gpsAltitude = 14,
            city = "London",
            keywords = { paris, helper.fakeKeyword("summer") },
        })
    end

    it("writes the given photos' metadata, with keyword paths, to the file", function()
        local p1 = photoOne()
        local p2 = helper.fakePhoto({ id = 12, path = "/p/b.jpg", fileName = "b.jpg", keywords = {} })
        local _, Handler = setupMetadata({ photos = { p1, p2 } })
        local out = tempJson()

        local r = Handler.exportPhotoMetadata({ photo_ids = { 11, 12 }, destination = out })
        assert.are.equal("photo_ids", r.scope)
        assert.is_nil(r.message)

        assert.is_true(r.success)
        assert.are.equal(2, r.exported)
        assert.are.same({}, r.missing)

        local data = readJson(out)
        assert.are.equal(1, data.version)
        assert.are.equal(2, data.count)
        local a = data.photos[1]
        assert.are.equal(11, a.id)
        assert.are.equal("UUID-11", a.uuid)
        assert.are.equal("/p/a.dng", a.path)
        assert.are.equal("a.dng", a.filename)
        assert.are.equal("2016-03-13T15:03:39", a.captureTime)
        assert.are.same({ width = 3648, height = 5472 }, a.dimensions)
        assert.are.same({ width = 3000, height = 4500 }, a.croppedDimensions)
        assert.are.equal(4, a.rating)
        assert.are.equal("A title", a.title)
        assert.are.same({ latitude = 51.5, longitude = -0.12, altitude = 14 }, a.gps)
        assert.are.equal("London", a.location.city)
        assert.are.same({ "Paris", "summer" }, a.keywords)
        assert.are.same({ "Places|Paris", "summer" }, a.keywordPaths)
        assert.is_nil(a.developSettings)

        local b = data.photos[2]
        assert.are.equal(12, b.id)
        assert.is_nil(b.gps)
        assert.is_nil(b.location)
        assert.are.same({}, b.keywordPaths)
    end)

    it("exports the current selection when photo_ids is omitted", function()
        local p1 = photoOne()
        local p2 = helper.fakePhoto({ id = 12, path = "/p/b.jpg", fileName = "b.jpg", keywords = {} })
        local catalog, Handler = setupMetadata({ photos = { p1, p2 }, targetPhotos = { p2 }, targetPhoto = p2 })
        local out = tempJson()

        local r = Handler.exportPhotoMetadata({ destination = out })

        assert.are.equal("selection", r.scope)
        assert.are.equal(1, r.exported)
        assert.are.equal(12, readJson(out).photos[1].id)
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("reports filmstrip scope when no photo is selected", function()
        local catalog, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()
        local r = Handler.exportPhotoMetadata({ destination = out })
        assert.are.equal("filmstrip", r.scope)
        assert.are.equal(11, readJson(out).photos[1].id)
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("reports unknown ids and still writes the photos it found", function()
        local _, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()

        local r = Handler.exportPhotoMetadata({ photo_ids = { 11, "nope" }, destination = out })

        assert.are.equal(1, r.exported)
        assert.are.same({ "nope" }, r.missing)
        assert.are.equal(1, readJson(out).count)
    end)

    it("creates the destination folder when it does not exist", function()
        local out = tempJson()
        local dir = out:match("^(.*)[/\\][^/\\]*$")
        local _, Handler = setupMetadata({ photos = { photoOne() }, missingDir = dir })

        Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = out })
        os.remove(out)

        assert.are.same({ dir }, createdDirs)
    end)

    it("validates destination and photo_ids, and refuses an empty export", function()
        local _, Handler = setupMetadata({ photos = { photoOne() }, targetPhotos = {} })
        local out = tempJson()

        assert.has_error(function() Handler.exportPhotoMetadata({}) end, "destination is required")
        assert.has_error(function() Handler.exportPhotoMetadata({ destination = "/tmp/out.txt" }) end,
            "destination must be a .json file path")
        assert.has_error(function()
            Handler.exportPhotoMetadata({ destination = out, photo_ids = {} })
        end, "photo_ids must be a non-empty array when given")
        assert.has_error(function() Handler.exportPhotoMetadata({ destination = out }) end,
            "No photos found to export metadata for")
        assert.has_error(function()
            Handler.exportPhotoMetadata({ destination = out, photo_ids = { "nope" } })
        end, "No photos found to export metadata for (not found: nope)")
        assert.has_error(function()
            Handler.exportPhotoMetadata({ destination = "out.json", photo_ids = { 11 } })
        end, "destination must be an absolute path")
        assert.has_error(function()
            Handler.exportPhotoMetadata({ destination = "/tmp/.zshrc\0.json", photo_ids = { 11 } })
        end, "destination must not contain control characters")
        assert.has_error(function()
            Handler.exportPhotoMetadata({ destination = "/tmp/a\nb.json", photo_ids = { 11 } })
        end, "destination must not contain control characters")
        assert.has_error(function()
            Handler.exportPhotoMetadata({ destination = out, photo_ids = { 11 }, overwrite = "yes" })
        end, "overwrite must be a boolean")
    end)

    it("refuses to replace an existing file unless overwrite is true", function()
        local _, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()
        local f = assert(io.open(out, "w"))
        f:write("previous")
        f:close()

        assert.has_error(function()
            Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = out })
        end, "destination already exists: " .. out .. " (pass overwrite: true to replace it)")
        local kept = assert(io.open(out, "r"))
        assert.are.equal("previous", kept:read("*a"))
        kept:close()

        Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = out, overwrite = true })

        assert.are.equal(1, readJson(out).count)
    end)

    it("refuses a file that appears at the destination while photos are read", function()
        local catalog, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()
        local read = catalog.withReadAccessDo
        catalog.withReadAccessDo = function(self, fn)
            read(self, fn)
            local f = assert(io.open(out, "w"))
            f:write("raced")
            f:close()
        end

        assert.has_error(function()
            Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = out })
        end, "destination already exists: " .. out .. " (pass overwrite: true to replace it)")
        local kept = assert(io.open(out, "r"))
        assert.are.equal("raced", kept:read("*a"))
        kept:close()
        os.remove(out)
    end)

    it("accepts only Windows absolute paths on Windows", function()
        local _, Handler = setupMetadata({ photos = { photoOne() }, targetPhotos = {} })
        _G.WIN_ENV = true
        local results = {}
        for _, path in ipairs({ "C:\\x.json", "C:/x.json", "\\\\srv\\s\\x.json", "C:x.json", "/x.json" }) do
            local ok, err = pcall(Handler.exportPhotoMetadata, { destination = path })
            results[path] = ok or tostring(err):match("absolute path") == nil
        end
        _G.WIN_ENV = nil

        -- Accepted paths get past the path check and fail later on the empty selection.
        assert.are.same({
            ["C:\\x.json"] = true,
            ["C:/x.json"] = true,
            ["\\\\srv\\s\\x.json"] = true,
            ["C:x.json"] = false,
            ["/x.json"] = false,
        }, results)
    end)

    it("removes a partial file it created when the write fails", function()
        local _, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()
        local realOpen = io.open
        io.open = function(path, mode)
            local f = realOpen(path, mode)
            if path ~= out or not f then return f end
            return setmetatable({
                write = function(_, text) f:write(text:sub(1, 5)) return nil, "No space left on device" end,
                close = function() return f:close() end,
            }, {})
        end

        local ok, err = pcall(Handler.exportPhotoMetadata, { photo_ids = { 11 }, destination = out })
        io.open = realOpen

        assert.is_false(ok)
        assert.truthy(tostring(err):find("No space left on device", 1, true))
        assert.is_nil(realOpen(out, "r"))
    end)

    it("refuses a directory as destination", function()
        local _, Handler = setupMetadata({ photos = { photoOne() }, existingDir = "/data/dir.json" })

        assert.has_error(function()
            Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = "/data/dir.json", overwrite = true })
        end, "destination is a directory: /data/dir.json")
    end)

    it("expands ~/ to the home folder", function()
        local out = tempJson()
        local home, name = out:match("^(.*)/([^/]*)$")
        local _, Handler = setupMetadata({ photos = { photoOne() }, home = home })

        local r = Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = "~/" .. name })

        assert.are.equal(out, r.destination)
        assert.are.equal(1, readJson(out).count)
    end)

    it("writes a photo named twice, by id and by path, once", function()
        local _, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()

        local r = Handler.exportPhotoMetadata({ photo_ids = { 11, 11, "/p/a.dng" }, destination = out })

        assert.are.equal(1, r.exported)
        assert.are.equal(1, readJson(out).count)
    end)

    it("refuses a selection larger than the per-call cap before reading it", function()
        local many = {}
        for i = 1, 1001 do
            many[i] = helper.fakePhoto({ id = i, path = "/p/" .. i .. ".jpg" })
        end
        local catalog, Handler = setupMetadata({ photos = {}, targetPhotos = many })
        local out = tempJson()

        assert.has_error(function()
            Handler.exportPhotoMetadata({ destination = out })
        end, "1001 photos are selected (or in the filmstrip); export at most 1000 at a time "
            .. "by selecting fewer or passing photo_ids")
        assert.are.equal(0, catalog.getReadAccessCount())
    end)
end)

describe("HandlerExport.exportDevelopSettings", function()
    local JSON = require 'JSON'

    local function load(photos)
        local catalog = helper.fakeCatalog({ photos = photos })
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrLogger = helper.defaultLrLogger(),
            LrFileUtils = {
                exists = function(path)
                    local f = io.open(path, "r")
                    if f then f:close() return "file" end
                    return false
                end,
                createAllDirectories = function() end,
                delete = function(path) os.remove(path) end,
            },
            LrPathUtils = {
                parent = function(path) return (path:match("^(.*)[/\\][^/\\]*$")) end,
                child = function(dir, name) return dir .. "/" .. name end,
                getStandardFilePath = function() return "/home/u" end,
            },
            LrExportSession = function() return { doExportOnCurrentTask = function() end } end,
        })
        package.loaded.ExportPresets = nil
        package.loaded.HandlerExport = nil
        return catalog, require 'HandlerExport'
    end

    local function tempJson()
        local base = os.tmpname()
        os.remove(base)
        return base .. ".json"
    end

    local function readText(path)
        local file = assert(io.open(path, "r"))
        local text = file:read("*a")
        file:close()
        os.remove(path)
        return text
    end

    local function photos()
        return {
            helper.fakePhoto({ id = 11, path = "/p/a.dng", fileName = "a.dng", developSettings = {
                Exposure2012 = 0.5, Tint = 4, WhiteBalance = "Custom",
                ToneCurvePV2012 = { 0, 0, 255, 255 },
            } }),
            helper.fakePhoto({ id = 12, path = "/p/b.jpg", fileName = "b.jpg", developSettings = { Tint = -2 } }),
        }
    end

    it("writes every photo's settings in one read gate, resolving ids outside it", function()
        local catalog, Handler = load(photos())
        local out = tempJson()

        local r = Handler.exportDevelopSettings({ photo_ids = { 11, "nope", 12 }, destination = out })

        assert.are.same({ success = true, exported = 2, destination = out, missing = { "nope" } }, r)
        local data = JSON:decode(readText(out))
        assert.are.equal(1, data.version)
        assert.are.equal(2, data.count)
        assert.are.same({
            id = 11,
            filename = "a.dng",
            settings = { Exposure2012 = 0.5, Tint = 4, WhiteBalance = "Custom", ToneCurvePV2012 = { 0, 0, 255, 255 } },
        }, data.photos[1])
        assert.are.same({ id = 12, filename = "b.jpg", settings = { Tint = -2 } }, data.photos[2])
        assert.are.equal(1, catalog.getReadAccessCount())
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("keeps only the listed keys and writes a photo without any of them as an object", function()
        local _, Handler = load(photos())
        local out = tempJson()

        Handler.exportDevelopSettings({ photo_ids = { 11, 12 }, keys = { "Exposure2012", "Clarity2012" },
            destination = out })

        local text = readText(out)
        assert.truthy(text:find('"id":12,"filename":"b.jpg","settings":{}', 1, true))
        local data = JSON:decode(text)
        assert.are.same({ Exposure2012 = 0.5 }, data.photos[1].settings)
    end)

    it("writes non-finite numbers as strings so the file stays valid JSON", function()
        local p = helper.fakePhoto({ id = 11, path = "/p/a.dng", fileName = "a.dng", developSettings = {
            Odd = 0 / 0, Nested = { High = math.huge, Low = -math.huge, Plain = 2 },
        } })
        local _, Handler = load({ p })
        local out = tempJson()

        Handler.exportDevelopSettings({ photo_ids = { 11 }, destination = out })

        local settings = JSON:decode(readText(out)).photos[1].settings
        assert.are.same({ Odd = "NaN", Nested = { High = "Infinity", Low = "-Infinity", Plain = 2 } }, settings)
    end)

    it("writes a photo named twice, by id and by path, once", function()
        local _, Handler = load(photos())
        local out = tempJson()

        local r = Handler.exportDevelopSettings({ photo_ids = { 11, "/p/a.dng" }, destination = out })

        assert.are.equal(1, r.exported)
        assert.are.equal(1, JSON:decode(readText(out)).count)
    end)

    it("refuses to replace an existing file unless overwrite is true", function()
        local _, Handler = load(photos())
        local out = tempJson()
        local f = assert(io.open(out, "w"))
        f:write("previous")
        f:close()

        assert.has_error(function()
            Handler.exportDevelopSettings({ photo_ids = { 11 }, destination = out })
        end, "destination already exists: " .. out .. " (pass overwrite: true to replace it)")

        Handler.exportDevelopSettings({ photo_ids = { 11 }, destination = out, overwrite = true })
        assert.are.equal(1, JSON:decode(readText(out)).count)
    end)

    it("validates arguments before reading any photo", function()
        local catalog, Handler = load(photos())
        local out = tempJson()
        local many = {}
        for i = 1, 3001 do many[i] = i end

        for _, case in ipairs({
            { { destination = out }, "photo_ids must be an array of 1 to 3000 photo IDs or paths" },
            { { destination = out, photo_ids = {} }, "photo_ids must be an array of 1 to 3000 photo IDs or paths" },
            { { destination = out, photo_ids = many }, "photo_ids must be an array of 1 to 3000 photo IDs or paths" },
            { { destination = out, photo_ids = { 11 }, keys = {} }, "keys must be an array of 1 to 500 setting names" },
            { { destination = out, photo_ids = { 11 }, keys = { "" } }, "keys must hold non-empty setting names" },
            { { destination = out, photo_ids = { 11 }, overwrite = 1 }, "overwrite must be a boolean" },
            { { destination = "/tmp/out.txt", photo_ids = { 11 } }, "destination must be a .json file path" },
            { { destination = "out.json", photo_ids = { 11 } }, "destination must be an absolute path" },
            { { destination = out, photo_ids = { "nope" } },
                "No photos found to export develop settings for (not found: nope)" },
        }) do
            assert.has_error(function() Handler.exportDevelopSettings(case[1]) end, case[2])
        end
        assert.are.equal(0, catalog.getReadAccessCount())
        assert.is_nil(io.open(out, "r"))
    end)
end)

describe("HandlerExport.renderJpeg", function()
    local deleted

    local function load(renderOk)
        deleted = {}
        helper.installImport({
            LrApplication = { activeCatalog = function() return helper.fakeCatalog({}) end },
            LrLogger = helper.defaultLrLogger(),
            LrDate = { currentTime = function() return 1000 end },
            LrTasks = { pcall = pcall },
            LrFileUtils = {
                createAllDirectories = function() end,
                exists = function() return "directory" end,
                readFile = function() return "JPEGDATA" end,
                delete = function(path) deleted[#deleted + 1] = path end,
            },
            LrPathUtils = {
                child = function(dir, name) return dir .. "/" .. name end,
                getStandardFilePath = function() return "/tmp" end,
            },
            LrExportSession = function()
                return {
                    doExportOnCurrentTask = function() end,
                    renditions = function()
                        local done = false
                        return function()
                            if done then return nil end
                            done = true
                            return 1, { waitForRender = function()
                                if renderOk() then return true, "/tmp/render/out.jpg" end
                                return false, "disk full"
                            end }
                        end
                    end,
                }
            end,
        })
        package.loaded.ExportPresets = nil
        package.loaded.HandlerExport = nil
        return require 'HandlerExport'
    end

    it("releases the export lock and removes its temp folder after a failed render", function()
        local succeed = false
        local Handler = load(function() return succeed end)
        local photo = helper.fakePhoto({ id = "1" })

        assert.has_error(function() Handler.renderJpeg(photo, 512) end, "Lightroom could not render the photo: disk full")
        assert.are.equal(1, #deleted)
        assert.truthy(deleted[1]:find("LightroomMCP-render-", 1, true))

        succeed = true
        assert.are.equal("JPEGDATA", Handler.renderJpeg(photo, 512))
        assert.are.equal("/tmp/render/out.jpg", deleted[2])
        assert.truthy(deleted[3]:find("LightroomMCP-render-", 1, true))
    end)
end)
