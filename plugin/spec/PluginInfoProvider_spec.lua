local helper = require 'spec_helper'

-- Stub everything PluginInfoProvider / PluginInit pull in so requiring them
-- has no real side effects. The lifecycle logic under test lives in the
-- module body + resetForReload + PluginInit wiring; none of it binds a
-- socket at load time (binding happens only inside startServer).
local HANDLER_MODULES = {
    'HandlerRotation',
    'JSON', 'HandlerLensBlur', 'HandlerDevelopRange', 'HandlerSearch', 'HandlerCollections', 'HandlerFolders', 'HandlerCatalog', 'HandlerKeywords', 'HandlerMetadata', 'HandlerMetadataPresets', 'HandlerSmartPreviews', 'HandlerStyleSummary', 'HandlerAiMetadata',
    'HandlerOrganization', 'HandlerUndo', 'HandlerImport', 'HandlerRemoveFromCatalog', 'HandlerExport', 'HandlerPublish', 'HandlerVirtualCopies', 'HandlerCompareEdits', 'HandlerUpright',
    'HandlerSelection', 'HandlerDevelop', 'HandlerSnapshots', 'HandlerMasks', 'HandlerSpots', 'HandlerDust', 'HandlerMaskDelete', 'HandlerMaskAdjustments', 'HandlerMaskRead', 'HandlerMaskCurves', 'HandlerMaskPointColors', 'HandlerMaskInvert', 'HandlerMaskVisibility', 'HandlerMaskCreate', 'HandlerMaskCombine', 'HandlerGradientMasks', 'HandlerBrushMasks', 'HandlerRangeMasks', 'HandlerAiMasks', 'HandlerMaskBatch', 'HandlerPreview',
}

-- opts (all optional) let a test drive the otherwise-async server task:
--   runTask        -- actually execute the postAsyncTaskWithContext body
--   cleanups       -- array; each registered cleanup handler is appended
--   socketOps      -- array; "close"/"reconnect" calls on bound sockets land here
--   stopLoopOnSleep -- flip running=false on the first LrTasks.sleep so the
--                      monitor loop exits after a single tick
--   capturedBinds  -- array; each LrSocket.bind opts table is appended, in
--                      bind order (request socket first, then response), so
--                      a test can invoke onConnected/onMessage/etc directly
--   onSleep        -- called with the shared state on each LrTasks.sleep, so a
--                      test can flip flags between monitor-loop ticks
--   sends          -- array; every line written to a bound socket lands here
--   onBind         -- called with each LrSocket.bind opts table before bind
--                      returns, so a test can fire a callback synchronously
local function installStubs(prefs, asyncTasks, opts)
    opts = opts or {}
    helper.installImport({
        LrApplication = { activeCatalog = function() return helper.fakeCatalog({}) end },
        LrProgressScope = function()
            return { setCancelable = function() end, setPortionComplete = function() end,
                setCaption = function() end, isCanceled = function() return false end, done = function() end }
        end,
        LrTasks = {
            startAsyncTask = function(fn)
                if asyncTasks then
                    table.insert(asyncTasks, fn)
                else
                    fn()
                end
            end,
            sleep = function(seconds)
                if opts.sleeps then table.insert(opts.sleeps, seconds) end
                if opts.stopLoopOnSleep and _G.LightroomMCP_State then
                    _G.LightroomMCP_State.running = false
                end
                if opts.onSleep then opts.onSleep(_G.LightroomMCP_State) end
            end,
            pcall = pcall,
        },
        LrLogger = helper.defaultLrLogger(),
        LrDialogs = { message = function() end },
        LrFunctionContext = {
            postAsyncTaskWithContext = function(_, fn)
                if not opts.runTask then return end
                local context = {
                    addCleanupHandler = function(_, handler)
                        if opts.cleanups then table.insert(opts.cleanups, handler) end
                    end,
                }
                fn(context)
            end,
        },
        LrSocket = {
            bind = function(bindOpts)
                if opts.capturedBinds then table.insert(opts.capturedBinds, bindOpts) end
                if opts.onBind then opts.onBind(bindOpts) end
                return {
                    close = function()
                        if opts.socketOps then table.insert(opts.socketOps, "close") end
                    end,
                    reconnect = function()
                        if opts.socketOps then table.insert(opts.socketOps, "reconnect") end
                        if opts.reconnectError then error(opts.reconnectError) end
                    end,
                    send = function(_, line)
                        if opts.sends then table.insert(opts.sends, line) end
                    end,
                }
            end,
        },
        LrPrefs = { prefsForPlugin = function() return prefs or {} end },
        LrView = { bind = function() end },
        LrUUID = { generateUUID = function() return "0000-0000" end },
        LrPathUtils = {
            child = function(a, b) return a .. "/" .. b end,
            getStandardFilePath = function() return "/home" end,
        },
        LrFileUtils = { createAllDirectories = function() end },
    })
    for _, name in ipairs(HANDLER_MODULES) do
        package.loaded[name] = {}
    end
end

-- Simulate Lightroom loading the InfoProvider file fresh (panel render) or
-- PluginInit requiring it: clear the module cache and re-run its body while
-- _G persists across the load (same Lua state).
local function loadInfoProvider()
    package.loaded.PluginInfoProvider = nil
    return require 'PluginInfoProvider'
end

local function loadPluginInit()
    package.loaded.PluginInfoProvider = nil
    package.loaded.PluginInit = nil
    require 'PluginInit'
end

describe("PluginInfoProvider lifecycle", function()
    before_each(function()
        _G.LightroomMCP_State = nil
        installStubs()
    end)

    it("creates fresh state on first load", function()
        loadInfoProvider()
        assert.is_not_nil(_G.LightroomMCP_State)
        assert.is_false(_G.LightroomMCP_State.running)
    end)

    it("preserves a running server across a Plug-in Manager render", function()
        loadInfoProvider()
        -- Simulate a live server, then a panel render that re-runs the body.
        _G.LightroomMCP_State.running = true
        local sock = { close = function() error("must not close on render") end }
        _G.LightroomMCP_State.requestSocket = sock
        local stateBefore = _G.LightroomMCP_State

        loadInfoProvider()

        assert.are.equal(stateBefore, _G.LightroomMCP_State)
        assert.is_true(_G.LightroomMCP_State.running)
        assert.are.equal(sock, _G.LightroomMCP_State.requestSocket)
    end)

    it("resetForReload stops a stale running instance", function()
        local mod = loadInfoProvider()
        local closed = { request = false, response = false }
        local s = _G.LightroomMCP_State
        s.running = true
        s.token = "tok"
        s.sendConnected = true
        s.receiveConnected = true
        s.requestSocket = { close = function() closed.request = true end }
        s.responseSocket = { close = function() closed.response = true end }

        mod.resetForReload()

        assert.is_false(s.running)
        assert.is_nil(s.requestSocket)
        assert.is_nil(s.responseSocket)
        assert.is_false(s.sendConnected)
        assert.is_false(s.receiveConnected)
        assert.is_nil(s.token)
        assert.is_true(closed.request)
        assert.is_true(closed.response)
    end)

    it("resetForReload is a no-op when nothing is running", function()
        local mod = loadInfoProvider()
        assert.has_no.errors(function() mod.resetForReload() end)
        assert.is_false(_G.LightroomMCP_State.running)
    end)
end)

-- Auto-start scheduling itself is covered by PluginInit_spec.lua; here we
-- only assert that PluginInit wires the reload teardown into the real module.
describe("PluginInit reload reset", function()
    before_each(function()
        _G.LightroomMCP_State = nil
    end)

    it("resets a surviving running instance on reload", function()
        installStubs({ autoStartServer = false })
        local closed = false
        _G.LightroomMCP_State = {
            running = true,
            requestSocket = { close = function() closed = true end },
            responseSocket = nil,
            sendConnected = true,
            receiveConnected = false,
            requestsProcessed = 7,
            lastEvent = "12:00:00",
            requestPort = 12345,
            responseNeedsRebind = true,
            log = {},
            token = "tok",
        }

        loadPluginInit()

        assert.is_false(_G.LightroomMCP_State.running)
        assert.is_nil(_G.LightroomMCP_State.requestSocket)
        assert.is_true(closed)
        -- Transient state returns to fresh-state defaults (Copilot #141).
        assert.are.equal(0, _G.LightroomMCP_State.requestsProcessed)
        assert.is_nil(_G.LightroomMCP_State.lastEvent)
        assert.is_nil(_G.LightroomMCP_State.requestPort)
        assert.is_false(_G.LightroomMCP_State.responseNeedsRebind)
    end)
end)

-- Drives the real startServer task body (binds, cleanup handler, monitor
-- loop) to cover the concurrency-sensitive teardown that the in-place
-- resetForReload refactor put at risk.
describe("PluginInfoProvider server task", function()
    local realOpen
    before_each(function()
        _G.LightroomMCP_State = nil
        -- startServer writes a token file; stub ONLY the write so it never
        -- touches disk. Delegate every other open to the real io.open --
        -- under CI's luarocks `require` loader, manifest reads call
        -- io.open(path):read(), and a fake handle there breaks module loading.
        realOpen = io.open
        io.open = function(path, mode, ...)
            if mode and mode:find("w", 1, true) then
                return { write = function() end, close = function() end }
            end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function()
        io.open = realOpen
    end)

    describe("undecodable requests", function()
        local function startServerCapturing(sends)
            local binds = {}
            installStubs(nil, nil, {
                runTask = true, stopLoopOnSleep = true, cleanups = {},
                capturedBinds = binds, sends = sends,
            })
            package.loaded.JSON = nil
            local mod = loadInfoProvider()
            mod.startServer()
            _G.LightroomMCP_State.sendConnected = true
            return binds
        end

        local function malformed(token)
            return '{"hello":"' .. token .. '","id":"req_1","action":"ping","params":{"x":"\\q"}}'
        end

        it("answers an authenticated client instead of leaving it to time out", function()
            local sends = {}
            local binds = startServerCapturing(sends)

            binds[1].onMessage(nil, malformed(_G.LightroomMCP_State.token))

            assert.is_not_nil(sends[1])
            assert.is_nil(sends[2])
            assert.is_not_nil(sends[1]:find('"id":"req_1"', 1, true))
            assert.is_not_nil(sends[1]:find('Malformed request', 1, true))
        end)

        it("answers a well-formed request with a wrong token", function()
            local sends = {}
            local binds = startServerCapturing(sends)

            binds[1].onMessage(nil, '{"hello":"not-the-token","id":"req_1","action":"ping"}')

            assert.is_not_nil(sends[1])
            assert.is_not_nil(sends[1]:find('"id":"req_1"', 1, true))
            assert.is_not_nil(sends[1]:find('token does not match', 1, true))
        end)

        it("stays silent when the salvaged token does not match", function()
            local sends = {}
            local binds = startServerCapturing(sends)

            binds[1].onMessage(nil, malformed("not-the-token"))

            assert.is_nil(sends[1])
        end)

        it("stays silent when no id can be salvaged", function()
            local sends = {}
            local binds = startServerCapturing(sends)

            binds[1].onMessage(nil, '{"hello":"' .. _G.LightroomMCP_State.token .. '","action":"ping"')

            assert.is_nil(sends[1])
        end)
    end)

    describe("handler errors", function()
        local function dispatchError(message, level)
            local binds, sends = {}, {}
            installStubs(nil, nil, {
                runTask = true, stopLoopOnSleep = true, cleanups = {},
                capturedBinds = binds, sends = sends,
            })
            package.loaded.JSON = nil
            package.loaded.HandlerSearch = {
                searchPhotos = function() error(message, level) end,
            }
            local mod = loadInfoProvider()
            mod.startServer()
            local state = _G.LightroomMCP_State
            state.sendConnected = true
            binds[1].onMessage(nil, '{"hello":"' .. state.token .. '","id":"e1","action":"search_photos"}')
            return require('JSON'):decode(sends[1]).error
        end

        it("removes only the leading Lua position from a raised handler error", function()
            assert.are.equal("photo_ids is required", dispatchError("photo_ids is required", 1))
        end)

        it("removes abbreviated Lua source paths containing spaces", function()
            local compile = loadstring or load
            local handler = assert(compile('error("photo_ids is required")',
                "@/Users/person/Documents/Lightroom Plug-ins/LightroomMCP.lrplugin/HandlerOrganization.lua"))
            local _, message = pcall(handler)
            assert.is_not_nil(message:match("^%.%.%."))
            assert.are.equal("photo_ids is required", dispatchError(message, 0))
        end)

        it("removes the source position of a chunk Lightroom names [string]", function()
            local compile = loadstring or load
            local handler = assert(compile('error("No photos matched photo_ids")', "HandlerVirtualCopies.lua"))
            local _, message = pcall(handler)
            assert.are.equal('[string "HandlerVirtualCopies.lua"]:1: No photos matched photo_ids', message)
            assert.are.equal("No photos matched photo_ids", dispatchError(message, 0))
        end)

        it("keeps a later [string] position in a message", function()
            local message = 'Cannot read [string "Other.lua"]:3: bad'
            assert.are.equal(message, dispatchError(message, 0))
        end)

        it("keeps plain messages and embedded Lua file names unchanged", function()
            for _, message in ipairs({ "photo_ids is required", "Cannot read settings.lua:42: invalid file", "file.jpg:42: missing" }) do
                assert.are.equal(message, dispatchError(message, 0))
            end
        end)
    end)

    it("can start again after a stop, without a reload in between", function()
        installStubs(nil, nil, { runTask = false, cleanups = {} })
        local mod = loadInfoProvider()

        mod.startServer()
        assert.is_true(_G.LightroomMCP_State.running)

        mod.stopServer()
        assert.is_false(_G.LightroomMCP_State.running)

        mod.startServerFromPanel()
        assert.is_true(_G.LightroomMCP_State.running)
    end)

    it("bumps instanceId on every start", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()

        mod.startServer()
        assert.are.equal(1, _G.LightroomMCP_State.instanceId)
        mod.startServer()
        assert.are.equal(2, _G.LightroomMCP_State.instanceId)
    end)

    it("ignores a superseded instance's cleanup handler", function()
        local cleanups = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = cleanups })
        local mod = loadInfoProvider()

        mod.startServer() -- instance 1: binds, loop exits (stopLoopOnSleep)
        local staleCleanup = cleanups[1]

        mod.startServer() -- instance 2 supersedes
        local liveReq = _G.LightroomMCP_State.requestSocket
        local liveResp = _G.LightroomMCP_State.responseSocket
        local liveToken = _G.LightroomMCP_State.token

        -- Old context cleanup fires late (after the new instance rebound).
        staleCleanup()

        assert.are.equal(liveReq, _G.LightroomMCP_State.requestSocket)
        assert.are.equal(liveResp, _G.LightroomMCP_State.responseSocket)
        assert.are.equal(liveToken, _G.LightroomMCP_State.token)
    end)

    it("tears down its own sockets when not superseded", function()
        local cleanups = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = cleanups })
        local mod = loadInfoProvider()

        mod.startServer()
        cleanups[1]()

        assert.is_nil(_G.LightroomMCP_State.requestSocket)
        assert.is_nil(_G.LightroomMCP_State.responseSocket)
        assert.is_nil(_G.LightroomMCP_State.token)
    end)

    it("does not churn freshly bound sockets when recovery flags are stale", function()
        local ops = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, socketOps = ops })
        local mod = loadInfoProvider()

        -- Simulate flags left true by a client disconnect just before reload.
        _G.LightroomMCP_State.requestNeedsReconnect = true
        _G.LightroomMCP_State.responseNeedsRebind = true
        _G.LightroomMCP_State.responseNeedsReconnect = true

        mod.startServer()

        assert.are.equal(0, #ops)
        assert.is_false(_G.LightroomMCP_State.requestNeedsReconnect)
        assert.is_false(_G.LightroomMCP_State.responseNeedsRebind)
        assert.is_false(_G.LightroomMCP_State.responseNeedsReconnect)
    end)

    local function bindsInMode(binds, mode)
        local found = {}
        for _, b in ipairs(binds) do
            if b.mode == mode then found[#found + 1] = b end
        end
        return found
    end

    local function runTicks(opts, onTick, lastTick)
        local binds, ops, cleanups, ticks = {}, {}, {}, 0
        installStubs(nil, nil, {
            runTask = true, cleanups = cleanups, capturedBinds = binds, socketOps = ops,
            reconnectError = opts.reconnectError,
            onBind = opts.onBind,
            sleeps = opts.sleeps,
            onSleep = function(state)
                ticks = ticks + 1
                onTick(ticks, binds, cleanups, state)
                if ticks >= lastTick then state.running = false end
            end,
        })
        loadInfoProvider().startServer()
        return binds, ops
    end

    local function contains(list, value)
        for _, v in ipairs(list) do
            if v == value then return true end
        end
        return false
    end

    it("rebinds the request listener after Lightroom closes both listeners with no client", function()
        local binds, ops = runTicks({}, function(tick, b)
            if tick == 1 then
                b[2].onClosed()
                b[1].onClosed()
            end
        end, 6)

        local requests = bindsInMode(binds, "receive")
        assert.are.equal(2, #requests)
        assert.are.equal(58763, requests[2].port)
        assert.is_true(#bindsInMode(binds, "send") >= 2)
        assert.is_true(contains(ops, "close"))
        assert.is_false(contains(ops, "reconnect"))
        assert.is_false(_G.LightroomMCP_State.requestNeedsRebind)
        assert.is_false(_G.LightroomMCP_State.responseNeedsRebind)

        requests[1].onClosed()
        assert.is_false(_G.LightroomMCP_State.requestNeedsRebind)
    end)

    -- While a closing Lightroom still holds the port, LrSocket.bind calls
    -- onClosed before it returns (live on LrC 16.0.1 after a catalog relaunch).
    local function closedDuringBind(mode, times)
        local failures = 0
        return function(bindOpts)
            if bindOpts.mode == mode and failures < times then
                failures = failures + 1
                bindOpts.onClosed()
            end
        end
    end

    it("keeps rebinding the request listener while Lightroom closes it during the bind", function()
        local binds = runTicks({ onBind = closedDuringBind("receive", 2) }, function() end, 12)

        assert.are.equal(3, #bindsInMode(binds, "receive"))
        assert.is_false(_G.LightroomMCP_State.requestNeedsRebind)
    end)

    it("keeps rebinding the response listener while Lightroom closes it during the bind", function()
        local binds = runTicks({ onBind = closedDuringBind("send", 2) }, function() end, 12)

        assert.are.equal(3, #bindsInMode(binds, "send"))
        assert.is_false(_G.LightroomMCP_State.responseNeedsRebind)
    end)

    it("waits a second before retrying a bind that closed at once and logs it once", function()
        local sleeps = {}
        -- The first bind is the startup bind; the next two are loop retries.
        runTicks({ sleeps = sleeps, onBind = closedDuringBind("receive", 3) }, function() end, 14)

        local retries = 0
        for _, seconds in ipairs(sleeps) do
            if seconds == 1 then retries = retries + 1 end
        end
        assert.are.equal(2, retries)
        local closed, failed, rebound = 0, 0, 0
        for _, line in ipairs(_G.LightroomMCP_State.log) do
            if line:find("REQUEST socket closed", 1, true) then closed = closed + 1 end
            if line:find("REQUEST port 58763 failed to open (closed while binding", 1, true) then failed = failed + 1 end
            if line:find("REQUEST rebound", 1, true) then rebound = rebound + 1 end
        end
        assert.are.equal(1, closed)
        assert.are.equal(1, failed)
        assert.are.equal(1, rebound)
    end)

    it("rebinds the request listener when reconnecting it fails", function()
        local binds, ops = runTicks({ reconnectError = "socket closed" }, function(tick, b)
            if tick == 1 then b[1].onError(nil, "timeout") end
        end, 6)

        assert.are.equal(2, #bindsInMode(binds, "receive"))
        assert.is_true(contains(ops, "reconnect"))
        assert.is_false(_G.LightroomMCP_State.requestNeedsRebind)
    end)

    it("rebinds the response listener when reconnecting it fails", function()
        local binds, ops = runTicks({ reconnectError = "socket closed" }, function(tick)
            if tick == 1 then _G.LightroomMCP_State.responseNeedsReconnect = true end
        end, 6)

        assert.are.equal(2, #bindsInMode(binds, "send"))
        assert.is_true(contains(ops, "reconnect"))
    end)

    it("leaves the running flag alone when a newer instance replaced this loop", function()
        runTicks({}, function(tick)
            if tick == 1 then _G.LightroomMCP_State.instanceId = _G.LightroomMCP_State.instanceId + 1 end
        end, 50)

        assert.is_true(_G.LightroomMCP_State.running)
    end)

    it("clears running when the live server task's context is cleaned up", function()
        local runningAfterCleanup
        runTicks({}, function(tick, _, cleanups, state)
            if tick == 1 then
                cleanups[1]()
                runningAfterCleanup = state.running
            end
        end, 3)

        assert.is_false(runningAfterCleanup)
    end)
end)


describe("stale-connection follow-up fixes (PR #151 re-review)", function()
    local realOpen
    before_each(function()
        _G.LightroomMCP_State = nil
        realOpen = io.open
        io.open = function(path, mode, ...)
            if mode and mode:find("w", 1, true) then
                return { write = function() end, close = function() end }
            end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function()
        io.open = realOpen
    end)

    it("clears a stale lastRequestTime on a fresh REQUEST connect so it doesn't leak into the new idle clock", function()
        local binds = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds })
        local mod = loadInfoProvider()

        mod.startServer()
        -- Simulate a prior session's activity timestamp surviving past a
        -- manual Stop/Start (or any reconnect) that happens long after it
        -- sat idle. Without clearing it here, the monitor loop's very next
        -- tick would see a huge idle value and restart immediately.
        _G.LightroomMCP_State.lastRequestTime = os.time() - 999
        binds[1].onConnected()

        assert.is_nil(_G.LightroomMCP_State.lastRequestTime)
        assert.is_not_nil(_G.LightroomMCP_State.lastConnectedTime)
    end)

    it("keeps a request counted in-flight until sendResponse actually completes, not just until the handler returns", function()
        package.loaded.JSON = nil -- exercise the real encoder/decoder, not the empty stub
        local binds = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds })
        local mod = loadInfoProvider()

        mod.startServer()
        local state = _G.LightroomMCP_State
        state.sendConnected = true
        state.responseSocket = {
            send = function()
                -- If inFlightRequests were decremented right after the
                -- handler returns (the pre-fix behavior), the monitor loop
                -- could see 0 in-flight and restart the server while this
                -- send is still happening — defeating the blast-radius fix.
                assert.are.equal(1, state.inFlightRequests)
            end,
        }

        binds[1].onMessage(nil, '{"id":1,"action":"ping","hello":"' .. state.token .. '"}')

        assert.are.equal(0, state.inFlightRequests)
    end)

    it("gives a chunked write a cancel context that a cancel frame reaches mid-call", function()
        local binds, sent, seen = {}, {}, {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds })
        package.loaded.JSON = nil
        package.loaded.HandlerOrganization = {
            setKeywords = function(_, context)
                seen.hasContext = context ~= nil
                seen.before = context:isCanceled()
                context:report(50, 200, "Set Keywords: 50 of 200")
                binds[1].onMessage(nil, '{"action":"cancel","hello":"' .. _G.LightroomMCP_State.token
                    .. '","params":{"request_id":"r7"}}')
                seen.after = context:isCanceled()
                return { updated = 50, cancelled = true }
            end,
        }
        local mod = loadInfoProvider()

        mod.startServer()
        local state = _G.LightroomMCP_State
        state.sendConnected = true
        state.responseSocket = { send = function(_, line) sent[#sent + 1] = line end }

        binds[1].onMessage(nil, '{"id":"r7","action":"set_keywords","reportProgress":true,"params":{},"hello":"'
            .. state.token .. '"}')

        assert.is_true(seen.hasContext)
        assert.is_false(seen.before)
        assert.is_true(seen.after)
        local progress = false
        for _, line in ipairs(sent) do
            if line:find('"progressFor":"r7"', 1, true) then progress = true end
        end
        assert.is_true(progress)
    end)

    for _, case in ipairs({
        { action = "apply_develop_preset", handler = "applyDevelopPreset" },
        { action = "copy_develop_settings", handler = "copyDevelopSettings" },
    }) do
        it("gives " .. case.action .. " a progress scope and a cancel context", function()
            local binds, sent, seen = {}, {}, {}
            package.loaded.OperationStatus = nil
            installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds })
            package.loaded.JSON = nil
            package.loaded.HandlerDevelop = {
                [case.handler] = function(_, context)
                    seen.scoped = context ~= nil and context.scope ~= nil
                    context:report(10, 30, "10 of 30")
                    binds[1].onMessage(nil, '{"action":"cancel","hello":"' .. _G.LightroomMCP_State.token
                        .. '","params":{"request_id":"d1"}}')
                    seen.cancelled = context:isCanceled()
                    return { complete = false, pending_ai_ids = { 7 }, remaining_ids = { "8" } }
                end,
            }
            local mod = loadInfoProvider()

            mod.startServer()
            local state = _G.LightroomMCP_State
            state.sendConnected = true
            state.responseSocket = { send = function(_, line) sent[#sent + 1] = line end }

            binds[1].onMessage(nil, '{"id":"d1","action":"' .. case.action
                .. '","reportProgress":true,"params":{"operation_id":"' .. string.rep("a", 32) .. '"},"hello":"' .. state.token .. '"}')

            assert.is_true(seen.scoped)
            assert.is_true(seen.cancelled)
            local progress = false
            for _, line in ipairs(sent) do
                if line:find('"progressFor":"d1"', 1, true) then progress = true end
            end
            assert.is_true(progress)
            -- A new bridge has no pending request for the original reply.
            sent = {}
            binds[1].onMessage(nil, '{"id":"s1","action":"get_operation_status","params":{"operation_id":"'
                .. string.rep("a", 32) .. '"},"hello":"' .. state.token .. '"}')
            local recovered = require('JSON'):decode(sent[1]).result
            assert.are.equal("partial", recovered.status)
            assert.same({ 7 }, recovered.result.pending_ai_ids)
            assert.same({ "8" }, recovered.result.remaining_ids)
        end)
    end
end)

describe("superseded instance after Reload Plug-in (issue #225)", function()
    local realOpen
    local fileToken
    local writeFails

    before_each(function()
        _G.LightroomMCP_State = nil
        fileToken = nil
        writeFails = false
        realOpen = io.open
        io.open = function(path, mode, ...)
            if mode and mode:find("w", 1, true) then
                if writeFails then return nil, "permission denied" end
                return { write = function(_, data) fileToken = data end, close = function() end }
            end
            if path:find("lightroom-mcp/token", 1, true) then
                if fileToken == nil then return nil end
                return { read = function() return fileToken end, close = function() end }
            end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function()
        io.open = realOpen
    end)

    it("treats only a readable, different token as proof of a newer instance", function()
        local mod = loadInfoProvider()
        assert.is_true(mod.isSuperseded("mine", "theirs"))
        assert.is_false(mod.isSuperseded("mine", "mine"))
        assert.is_false(mod.isSuperseded("mine", nil))
        assert.is_false(mod.isSuperseded("mine", ""))
        assert.is_false(mod.isSuperseded(nil, "theirs"))
    end)

    -- Drives the monitor loop for up to maxTicks sleeps; `swapAt` rewrites the
    -- token file mid-run the way a reloaded instance's startServer does.
    local function runLoop(maxTicks, swapAt)
        local ticks = 0
        local cleanups = {}
        installStubs(nil, nil, {
            runTask = true,
            cleanups = cleanups,
            onSleep = function(state)
                ticks = ticks + 1
                if swapAt and ticks == swapAt then fileToken = "newer-instance" end
                if ticks >= maxTicks then state.running = false end
            end,
        })
        local mod = loadInfoProvider()
        mod.startServer()
        return ticks, cleanups
    end

    it("stops the loop once a newer instance rewrites the token file", function()
        local ticks = runLoop(50, 2)
        assert.is_true(ticks < 50)
        assert.is_false(_G.LightroomMCP_State.running)
        local log = _G.LightroomMCP_State.log
        local found = false
        for _, line in ipairs(log) do
            if line:find("Superseded by a newer plugin instance", 1, true) then found = true end
        end
        assert.is_true(found)
    end)

    it("keeps serving while the token file still holds its own token", function()
        local ticks = runLoop(50, nil)
        assert.are.equal(50, ticks)
        assert.are.equal(_G.LightroomMCP_State.token, fileToken)
    end)

    it("never stops itself when its own token write failed", function()
        writeFails = true
        fileToken = "predecessor"
        local ticks = runLoop(50, nil)
        assert.are.equal(50, ticks)
    end)
end)

describe("heartbeat / stale-connection blast radius (PR #151 review)", function()
    before_each(function()
        _G.LightroomMCP_State = nil
        installStubs()
    end)

    it("ping handler is a pure liveness no-op returning pong=true", function()
        local mod = loadInfoProvider()
        assert.are.same({ pong = true }, mod.handlePing({}))
    end)

    it("derives the soft/hard thresholds from the heartbeat interval", function()
        local mod = loadInfoProvider()
        assert.are.equal(30, mod.HEARTBEAT_INTERVAL_SECONDS)
        assert.are.equal(90, mod.STALE_RECONNECT_SECONDS)
        assert.are.equal(120, mod.STALE_RESTART_HARD_CAP_SECONDS)
    end)

    describe("logBindFailure", function()
        local function lastLog()
            local log = _G.LightroomMCP_State.log
            return log[#log]
        end

        it("names the port so a foreign listener is visible in the log", function()
            local mod = loadInfoProvider()
            assert.is_true(mod.logBindFailure("RESPONSE", 58764, "failed to open localhost:58764", 1000))
            assert.truthy(lastLog():find("RESPONSE port 58764 failed to open", 1, true))
        end)

        it("throttles repeats per side within the interval", function()
            local mod = loadInfoProvider()
            local interval = mod.BIND_FAILURE_LOG_INTERVAL_SECONDS
            assert.is_true(mod.logBindFailure("RESPONSE", 58764, "failed to open", 2000))
            assert.is_false(mod.logBindFailure("RESPONSE", 58764, "failed to open", 2000 + interval - 1))
            assert.is_true(mod.logBindFailure("REQUEST", 58763, "failed to open", 2000 + interval - 1))
            assert.is_true(mod.logBindFailure("RESPONSE", 58764, "failed to open", 2000 + interval))
        end)

        it("keeps the non-Windows hint free of the Windows port reservation", function()
            local mod = loadInfoProvider()
            mod.logBindFailure("REQUEST", 58763, "failed to open localhost:58763", 3000)
            assert.truthy(lastLog():find("another process or a leftover pre-reload instance holds it", 1, true))
            assert.is_nil(lastLog():find("excludedportrange", 1, true))
        end)

        it("names the Windows excluded port range and the env vars on Windows", function()
            _G.WIN_ENV = true
            local ok, err = pcall(function()
                local mod = loadInfoProvider()
                mod.logBindFailure("REQUEST", 58763, "failed to open localhost:58763", 4000)
                local line = lastLog()
                assert.truthy(line:find("leftover pre-reload instance holds it", 1, true))
                assert.truthy(line:find("netsh int ipv4 show excludedportrange protocol=tcp", 1, true))
                assert.truthy(line:find("Plug-in Manager", 1, true))
                assert.truthy(line:find("LIGHTROOM_MCP_REQUEST_PORT / LIGHTROOM_MCP_RESPONSE_PORT", 1, true))
            end)
            _G.WIN_ENV = nil
            assert(ok, err)
        end)
    end)

    describe("shouldRestartForStaleConnection", function()
        it("does not restart while idle is within the soft threshold", function()
            local mod = loadInfoProvider()
            local restart, suffix = mod.shouldRestartForStaleConnection(
                89, 0, mod.STALE_RECONNECT_SECONDS, mod.STALE_RESTART_HARD_CAP_SECONDS)
            assert.is_false(restart)
            assert.are.equal("", suffix)
        end)

        it("restarts once idle passes the soft threshold with nothing in flight", function()
            local mod = loadInfoProvider()
            local restart, suffix = mod.shouldRestartForStaleConnection(
                91, 0, mod.STALE_RECONNECT_SECONDS, mod.STALE_RESTART_HARD_CAP_SECONDS)
            assert.is_true(restart)
            assert.are.equal("", suffix)
        end)

        it("defers the restart past the soft threshold while a request is genuinely in flight (blast radius fix)", function()
            local mod = loadInfoProvider()
            local restart, suffix = mod.shouldRestartForStaleConnection(
                91, 1, mod.STALE_RECONNECT_SECONDS, mod.STALE_RESTART_HARD_CAP_SECONDS)
            assert.is_false(restart)
            assert.are.equal("", suffix)
        end)

        it("still restarts past the hard cap even if a request is in flight, to bound the wait", function()
            local mod = loadInfoProvider()
            local restart, suffix = mod.shouldRestartForStaleConnection(
                121, 1, mod.STALE_RECONNECT_SECONDS, mod.STALE_RESTART_HARD_CAP_SECONDS)
            assert.is_true(restart)
            assert.are.equal(" [hard cap, request still in flight]", suffix)
        end)

        it("treats exactly-at-threshold idle as not yet past it (strict greater-than)", function()
            local mod = loadInfoProvider()
            local restart = mod.shouldRestartForStaleConnection(
                90, 0, mod.STALE_RECONNECT_SECONDS, mod.STALE_RESTART_HARD_CAP_SECONDS)
            assert.is_false(restart)
        end)
    end)
end)

describe("cooperative shutdown at Lightroom quit (issue 195)", function()
    local realOpen
    local logOpens
    before_each(function()
        _G.LightroomMCP_State = nil
        logOpens = 0
        realOpen = io.open
        io.open = function(path, mode, ...)
            if path and path:find("LightroomMCP.log", 1, true) then
                logOpens = logOpens + 1
            end
            if mode and mode:find("w", 1, true) then
                return { write = function() end, close = function() end }
            end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function()
        io.open = realOpen
        package.preload.PluginInfoProvider = nil
    end)

    local function requestFor(state, action)
        return '{"id":1,"action":"' .. action .. '","hello":"' .. state.token .. '"}'
    end

    it("clears connection state without blocking on sockets or the log file", function()
        local ops = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, socketOps = ops })
        local mod = loadInfoProvider()

        mod.startServer()
        logOpens = 0
        mod.shutdown()

        local state = _G.LightroomMCP_State
        assert.is_true(state.shuttingDown)
        assert.is_false(state.running)
        assert.is_false(state.sendConnected)
        assert.is_false(state.receiveConnected)
        assert.is_nil(state.token)
        assert.are.same({}, ops)
        assert.are.equal(0, logOpens)
    end)

    it("leaves the sockets for the server task to release", function()
        local ops, cleanups = {}, {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = cleanups, socketOps = ops })
        local mod = loadInfoProvider()

        mod.startServer()
        mod.shutdown()

        assert.is_not_nil(_G.LightroomMCP_State.requestSocket)
        assert.is_not_nil(_G.LightroomMCP_State.responseSocket)

        cleanups[1]()

        assert.are.same({ "close", "close" }, ops)
        assert.is_nil(_G.LightroomMCP_State.requestSocket)
        assert.is_nil(_G.LightroomMCP_State.responseSocket)
    end)

    it("is a cheap no-op when the server never started", function()
        local ops = {}
        installStubs(nil, nil, { socketOps = ops })
        local mod = loadInfoProvider()

        assert.has_no.errors(function() mod.shutdown() end)
        assert.are.same({}, ops)
        assert.is_true(_G.LightroomMCP_State.shuttingDown)
    end)

    it("PluginShutdown.lua stops the server and reports done at once", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()
        mod.startServer()
        local state = _G.LightroomMCP_State
        state.running = true
        state.requestNeedsRebind = true

        package.loaded.PluginShutdown = nil
        local shutdownModule = require 'PluginShutdown'
        local done = false
        shutdownModule.LrShutdownFunction(function() done = true end)

        assert.is_true(done)
        assert.is_true(state.shuttingDown)
        assert.is_false(state.running)
        assert.is_false(state.requestNeedsRebind)
    end)

    it("PluginShutdown.lua tolerates Lightroom omitting the callbacks", function()
        installStubs(nil, nil, { runTask = false })
        loadInfoProvider()

        package.loaded.PluginShutdown = nil
        local shutdownModule = require 'PluginShutdown'

        assert.has_no.errors(function() shutdownModule.LrShutdownFunction() end)
    end)

    it("PluginShutdown.lua leaves a plugin that never built its state alone", function()
        _G.LightroomMCP_State = nil
        package.loaded.PluginShutdown = nil
        package.loaded.PluginInfoProvider = nil

        local shutdownModule = require 'PluginShutdown'
        local done = false
        shutdownModule.LrShutdownFunction(function() done = true end)

        assert.is_true(done)
        assert.is_nil(_G.LightroomMCP_State)
        assert.is_nil(package.loaded.PluginInfoProvider)
    end)

    it("Info.lua registers PluginShutdown.lua as the LrShutdownApp script", function()
        local info = dofile("plugin/LightroomMCP.lrplugin/Info.lua")

        assert.are.equal("PluginShutdown.lua", info.LrShutdownApp)
        assert.is_nil(info.LrShutdownPlugin)
    end)

    it("leaves the monitor loop on the first tick after quit begins", function()
        local ticks = 0
        installStubs(nil, {}, {
            runTask = true,
            cleanups = {},
            onSleep = function(state)
                ticks = ticks + 1
                if ticks == 1 then
                    state.shuttingDown = true
                else
                    state.running = false
                end
            end,
        })
        local mod = loadInfoProvider()

        mod.startServer()

        assert.are.equal(1, ticks)
    end)

    it("does not bind a new response listener when quit lands inside the rebind yield", function()
        local binds = {}
        local ticks = 0
        installStubs(nil, {}, {
            runTask = true,
            cleanups = {},
            capturedBinds = binds,
            onSleep = function(state)
                ticks = ticks + 1
                if ticks == 1 then
                    state.responseNeedsRebind = true
                elseif ticks == 2 then
                    state.shuttingDown = true
                else
                    state.running = false
                end
            end,
        })
        local mod = loadInfoProvider()

        mod.startServer()

        assert.is_table(binds[2])
        assert.is_nil(binds[3])
    end)

    it("queues no dispatch task for a message that arrives during quit", function()
        local binds, asyncTasks = {}, {}
        installStubs(nil, asyncTasks, {
            runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds,
        })
        package.loaded.JSON = nil
        local mod = loadInfoProvider()

        mod.startServer()
        local state = _G.LightroomMCP_State
        state.shuttingDown = true
        binds[1].onMessage(nil, requestFor(state, "ping"))

        assert.is_nil(asyncTasks[1])
    end)

    it("does not run a handler whose dispatch task was queued before quit", function()
        local binds, asyncTasks = {}, {}
        local handlerCalls = 0
        installStubs(nil, asyncTasks, {
            runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds,
        })
        package.loaded.JSON = nil
        package.loaded.HandlerSearch = {
            searchPhotos = function()
                handlerCalls = handlerCalls + 1
                return { photos = {} }
            end,
        }
        local mod = loadInfoProvider()

        mod.startServer()
        local state = _G.LightroomMCP_State
        binds[1].onMessage(nil, requestFor(state, "search_photos"))
        state.shuttingDown = true
        asyncTasks[1]()

        assert.are.equal(0, handlerCalls)
    end)

    it("drops the response of a handler that finished after quit began", function()
        local binds, sent = {}, {}
        installStubs(nil, nil, {
            runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds,
        })
        package.loaded.JSON = nil
        package.loaded.HandlerSearch = {
            searchPhotos = function()
                _G.LightroomMCP_State.shuttingDown = true
                return { photos = {} }
            end,
        }
        local mod = loadInfoProvider()

        mod.startServer()
        local state = _G.LightroomMCP_State
        state.sendConnected = true
        state.responseSocket = { send = function() table.insert(sent, true) end }

        binds[1].onMessage(nil, requestFor(state, "search_photos"))

        assert.are.same({}, sent)
    end)

    it("stops waiting for the send socket as soon as quit begins", function()
        local binds = {}
        local waitSleeps = 0
        local waiting = false
        installStubs(nil, nil, {
            runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds,
            onSleep = function(state)
                if not waiting then return end
                waitSleeps = waitSleeps + 1
                if waitSleeps == 2 then state.shuttingDown = true end
            end,
        })
        package.loaded.JSON = nil
        local mod = loadInfoProvider()

        mod.startServer()
        local state = _G.LightroomMCP_State
        state.sendConnected = false
        waiting = true

        binds[1].onMessage(nil, requestFor(state, "ping"))

        assert.are.equal(2, waitSleeps)
    end)

    it("abandons a pending stale-connection restart", function()
        local asyncTasks = {}
        local ticks = 0
        installStubs(nil, asyncTasks, {
            runTask = true,
            cleanups = {},
            onSleep = function(state)
                ticks = ticks + 1
                if ticks == 1 then
                    state.needsFullRestart = true
                else
                    state.running = false
                end
            end,
        })
        local mod = loadInfoProvider()

        mod.startServer()
        local instanceBefore = _G.LightroomMCP_State.instanceId
        _G.LightroomMCP_State.shuttingDown = true
        local pendingRestart = asyncTasks[1]
        assert.is_function(pendingRestart)
        pendingRestart()

        assert.are.equal(instanceBefore, _G.LightroomMCP_State.instanceId)
    end)

    it("refuses an auto-start that wakes after quit began", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()

        mod.shutdown()
        mod.startServer()

        assert.is_false(_G.LightroomMCP_State.running)
        assert.is_nil(_G.LightroomMCP_State.token)
    end)

    it("lets the Plug-in Manager Start button supersede an earlier shutdown", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()

        mod.startServer()
        mod.shutdown()
        mod.startServerFromPanel()

        assert.is_false(_G.LightroomMCP_State.shuttingDown)
        assert.is_not_nil(_G.LightroomMCP_State.token)
    end)

    it("clears the shutdown flag on reload so the fresh instance can bind", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()

        mod.startServer()
        mod.shutdown()
        mod.resetForReload()
        mod.startServer()

        assert.is_false(_G.LightroomMCP_State.shuttingDown)
        assert.is_not_nil(_G.LightroomMCP_State.token)
    end)

end)

describe("Plug-in Manager section (issue 531)", function()
    local prefs

    -- Minimal property table: stores values and fires observers on assignment,
    -- like LrBinding.makePropertyTable.
    local function makePropertyTable()
        local values, observers = {}, {}
        local mt = {}
        local tbl = setmetatable({}, mt)
        mt.__index = function(_, key)
            if key == "addObserver" then
                return function(_, name, fn)
                    observers[name] = observers[name] or {}
                    table.insert(observers[name], fn)
                end
            end
            return values[key]
        end
        mt.__newindex = function(_, key, value)
            values[key] = value
            for _, fn in ipairs(observers[key] or {}) do fn(tbl, key, value) end
        end
        return tbl
    end

    local viewFactory = setmetatable({}, {
        __index = function(_, kind)
            return function(_, args)
                args = args or {}
                args.kind = kind
                return args
            end
        end,
    })

    before_each(function()
        _G.LightroomMCP_State = nil
        prefs = {}
        installStubs(prefs)
    end)

    it("binds the section to the property table so its fields resolve", function()
        local mod = loadInfoProvider()
        local props = makePropertyTable()
        local sections = mod.sectionsForTopOfDialog(viewFactory, props)
        assert.are.equal(props, sections[1].bind_to_object)
    end)

    it("shows the saved ports and auto-start value", function()
        prefs.requestPort = 48763
        prefs.responsePort = 48764
        prefs.autoStartServer = false
        local mod = loadInfoProvider()
        local props = makePropertyTable()
        mod.sectionsForTopOfDialog(viewFactory, props)
        assert.are.equal(48763, props.requestPort)
        assert.are.equal(48764, props.responsePort)
        assert.is_false(props.autoStartServer)
    end)

    it("saves edited ports and auto-start to the plug-in prefs", function()
        local mod = loadInfoProvider()
        local props = makePropertyTable()
        mod.sectionsForTopOfDialog(viewFactory, props)
        props.requestPort = 48763
        props.responsePort = "48764"
        props.autoStartServer = false
        assert.are.equal(48763, prefs.requestPort)
        assert.are.equal(48764, prefs.responsePort)
        assert.is_false(prefs.autoStartServer)
    end)

    it("ignores an invalid port", function()
        local mod = loadInfoProvider()
        local props = makePropertyTable()
        mod.sectionsForTopOfDialog(viewFactory, props)
        props.requestPort = 70000
        assert.is_nil(prefs.requestPort)
    end)
end)
