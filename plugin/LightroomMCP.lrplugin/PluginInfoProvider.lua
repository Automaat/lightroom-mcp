local LrTasks = import 'LrTasks'
local LrProgressScope = import 'LrProgressScope'
local LrDialogs = import 'LrDialogs'
local LrFunctionContext = import 'LrFunctionContext'
local LrSocket = import 'LrSocket'
local LrPrefs = import 'LrPrefs'
local LrView = import 'LrView'
local LrUUID = import 'LrUUID'
local LrPathUtils = import 'LrPathUtils'
local LrFileUtils = import 'LrFileUtils'

local JSON = require 'JSON'
local HandlerSearch = require 'HandlerSearch'
local HandlerCollections = require 'HandlerCollections'
local HandlerPublish = require 'HandlerPublish'
local HandlerFavorites = require 'HandlerFavorites'
local HandlerAudit = require 'HandlerAudit'
local HandlerFolders = require 'HandlerFolders'
local HandlerCatalog = require 'HandlerCatalog'
local OperationStatus = require 'OperationStatus'
local HandlerKeywords = require 'HandlerKeywords'
local HandlerMetadata = require 'HandlerMetadata'
local HandlerXmp = require 'HandlerXmp'
local HandlerMetadataPresets = require 'HandlerMetadataPresets'
local HandlerSmartPreviews = require 'HandlerSmartPreviews'
local HandlerRotation = require 'HandlerRotation'
local HandlerStyleSummary = require 'HandlerStyleSummary'
local HandlerLensBlur = require 'HandlerLensBlur'
local HandlerDevelopRange = require 'HandlerDevelopRange'
local HandlerAiMetadata = require 'HandlerAiMetadata'
local HandlerOrganization = require 'HandlerOrganization'
local HandlerUndo = require 'HandlerUndo'
local HandlerImport = require 'HandlerImport'
local HandlerRemoveFromCatalog = require 'HandlerRemoveFromCatalog'
local HandlerExport = require 'HandlerExport'
local HandlerSelection = require 'HandlerSelection'
local HandlerPreview = require 'HandlerPreview'
local HandlerCompareEdits = require 'HandlerCompareEdits'
local HandlerDevelop = require 'HandlerDevelop'
local HandlerSnapshots = require 'HandlerSnapshots'
local HandlerVirtualCopies = require 'HandlerVirtualCopies'
local HandlerUpright = require 'HandlerUpright'
local HandlerMasks = require 'HandlerMasks'
local HandlerSpots = require 'HandlerSpots'
local HandlerGradientMasks = require 'HandlerGradientMasks'
local HandlerBrushMasks = require 'HandlerBrushMasks'
local HandlerRangeMasks = require 'HandlerRangeMasks'
local HandlerMaskDelete = require 'HandlerMaskDelete'
local HandlerMaskAdjustments = require 'HandlerMaskAdjustments'
local HandlerMaskRead = require 'HandlerMaskRead'
local HandlerMaskInvert = require 'HandlerMaskInvert'
local HandlerMaskVisibility = require 'HandlerMaskVisibility'
local HandlerMaskCurves = require 'HandlerMaskCurves'
local HandlerMaskPointColors = require 'HandlerMaskPointColors'
local HandlerMaskCreate = require 'HandlerMaskCreate'
local HandlerMaskBatch = require 'HandlerMaskBatch'
local HandlerMaskCombine = require 'HandlerMaskCombine'
local Log = require 'Log'

local DEFAULT_REQUEST_PORT = 58763
local DEFAULT_RESPONSE_PORT = 58764

-- LrSocket fires these on its accept-loop when no client is attached yet.
-- Both are benign listen-side states, not real failures.
local function isNoClientError(errStr)
    if errStr == "timeout" then return true end
    if errStr:find("failed to open", 1, true) then return true end
    return false
end

local function validPort(n)
    return type(n) == "number" and n == math.floor(n) and n >= 1 and n <= 65535
end

local function readPortPrefs()
    local prefs = LrPrefs.prefsForPlugin()
    local req = tonumber(prefs.requestPort)
    local res = tonumber(prefs.responsePort)
    if not validPort(req) then req = DEFAULT_REQUEST_PORT end
    if not validPort(res) then res = DEFAULT_RESPONSE_PORT end
    return req, res
end

-- State on _G so it survives across re-execution of this module body
-- within the same Lua state. This body runs BOTH when PluginInit requires
-- it AND every time Lightroom loads it as the InfoProvider to render the
-- Plug-in Manager panel. A render must NOT disturb a running server, so we
-- only ever CREATE state here (when absent) — never tear it down. Teardown
-- of a stale prior instance on Reload Plug-in is handled by resetForReload,
-- which PluginInit calls (PluginInit's LrInitPlugin runs on load/reload but
-- NOT on a plain panel render). Tearing down from this body — as earlier
-- versions did when running == true — killed the live server every time the
-- Plug-in Manager was opened (issues #121, #137).
if not _G.LightroomMCP_State then
    _G.LightroomMCP_State = {
        running = false,
        shuttingDown = false,
        requestSocket = nil,
        responseSocket = nil,
        sendConnected = false,
        receiveConnected = false,
        requestsProcessed = 0,
        lastEvent = nil,
        log = {},
        token = nil,
        lastRequestTime = nil,
        lastConnectedTime = nil,
        needsFullRestart = false,
        freshRestart = false,
        inFlightRequests = 0,
    }
end

local pluginState = _G.LightroomMCP_State

local function shutdownRequested()
    return pluginState.shuttingDown == true
end

local function tokenDir()
    return LrPathUtils.child(LrPathUtils.getStandardFilePath("home"), ".config")
end

local function tokenFilePath()
    return LrPathUtils.child(LrPathUtils.child(tokenDir(), "lightroom-mcp"), "token")
end

-- "failed to open" is also what LrSocket reports when something else already
-- listens on the port: another process, or a pre-reload instance of this
-- plugin that Reload Plug-in left running. Recovery stays the same
-- (reconnect), but a persistent one must be visible: otherwise the bridge
-- connects to that listener, requests or responses vanish, and the log shows
-- nothing (issue #225). Both instances share the log file, so each line
-- carries its instance's load time.
local BIND_FAILURE_LOG_INTERVAL_SECONDS = 10
local LOADED_AT = os.date("%H:%M:%S")
local lastBindFailureLog = {}

local function isBindFailure(errStr)
    return errStr:find("failed to open", 1, true) ~= nil
end

local function addLog(msg)
    table.insert(pluginState.log, os.date("%H:%M:%S") .. " - " .. msg)
    if #pluginState.log > 100 then
        table.remove(pluginState.log, 1)
    end
    Log.info(msg)
end

local function logBindFailure(side, port, errStr, now)
    now = now or os.time()
    local last = lastBindFailureLog[side]
    if last and now - last < BIND_FAILURE_LOG_INTERVAL_SECONDS then return false end
    lastBindFailureLog[side] = now
    local hint = "; if this repeats, another process or a leftover pre-reload instance holds it"
    if WIN_ENV then
        -- Hyper-V/WinNAT reserve port ranges that refuse a bind with no owner.
        hint = hint .. ", or Windows reserves it (netsh int ipv4 show excludedportrange"
            .. " protocol=tcp): pick other ports in Plug-in Manager and set"
            .. " LIGHTROOM_MCP_REQUEST_PORT / LIGHTROOM_MCP_RESPONSE_PORT to match"
    end
    addLog(side .. " port " .. tostring(port) .. " failed to open (" .. errStr
        .. ", instance loaded " .. LOADED_AT .. ")" .. hint)
    return true
end

local function generateToken()
    -- Two UUIDs (32 hex chars each after stripping dashes) → 256 bits of entropy.
    local u1 = LrUUID.generateUUID():gsub("-", "")
    local u2 = LrUUID.generateUUID():gsub("-", "")
    return (u1 .. u2):lower()
end

local function writeTokenFile(token)
    local dir = LrPathUtils.child(tokenDir(), "lightroom-mcp")
    LrFileUtils.createAllDirectories(dir)
    local path = tokenFilePath()
    local fh, openErr = io.open(path, "w")
    if not fh then
        addLog("Token write failed: " .. tostring(openErr))
        return false
    end
    fh:write(token)
    fh:close()
    -- Lightroom's Lua sandbox has no os.execute, so chmod is impossible here.
    -- On macOS single-user installs ~/.config/ inherits home-dir privacy (700).
    -- On Linux/multi-user systems run: chmod 700 ~/.config/lightroom-mcp
    -- See README "Security" section. Token gates localhost only; threat is
    -- local-user access on the same machine.
    return true
end

local function readTokenFile()
    local fh = io.open(tokenFilePath(), "r")
    if not fh then return nil end
    local content = fh:read("*a")
    fh:close()
    return content
end

-- Reload Plug-in loads a fresh Lua state and does NOT reliably cancel the
-- previous instance's server task (observed on LrC 15.5.1 macOS: the old
-- loop kept running and held a port until Lightroom quit). The two instances
-- share nothing but the disk, and every start rewrites the token file, so a
-- token that is no longer ours means a newer instance took over. An absent
-- or unreadable file proves nothing and must not stop a live server.
local function isSuperseded(myToken, fileToken)
    return myToken ~= nil and fileToken ~= nil and fileToken ~= "" and fileToken ~= myToken
end

local SUPERSEDED_CHECK_TICKS = 5
-- Pause before binding again when a bind closed before it returned (the port
-- is still held), so the monitor loop does not retry every tick.
local BIND_RETRY_SECONDS = 1

local DISPATCH = {
    -- Heartbeat no-op. The MCP server pings on this action every
    -- HEARTBEAT_INTERVAL_SECONDS (server/src/index.ts) so the plugin can
    -- tell a healthy-but-idle session apart from a genuinely dead one
    -- without waiting out a long fixed timer. It travels through the same
    -- auth + dispatch path as any other action, so consumeMessage's
    -- lastRequestTime update (below) already treats it as liveness — no
    -- separate heartbeat bookkeeping needed. See STALE_RECONNECT_SECONDS.
    ping = function(_params) return { pong = true } end,
    search_photos = HandlerSearch.searchPhotos,
    search_visual_index = HandlerSearch.searchPhotos,
    suggest_photo_metadata = HandlerAiMetadata.previewSuggestions,
    apply_photo_suggestions = HandlerAiMetadata.applySuggestions,
    search_immich = HandlerFolders.matchOriginals,
    update_visual_index = HandlerPreview.indexPreview,
    suggest_corrections = HandlerPreview.correctionPreview,
    resolve_photo_uuids = HandlerSearch.resolvePhotoUuids,
    get_catalog_info = HandlerCatalog.getCatalogInfo,
    audit_catalog = HandlerAudit.auditCatalog,
    get_operation_status = OperationStatus.get,
    list_folders = HandlerFolders.listFolders,
    get_folder_photos = HandlerFolders.getFolderPhotos,
    resolve_photo_ids = HandlerFolders.resolvePhotoIds,
    list_collections = HandlerCollections.listCollections,
    get_publish_status = HandlerPublish.getPublishStatus,
    preview_favorites = HandlerFavorites.preview,
    create_favorites_collection = HandlerFavorites.create,
    create_collection = HandlerCollections.createCollection,
    create_smart_collection = HandlerCollections.createSmartCollection,
    get_smart_collection_rules = HandlerCollections.getSmartCollectionRules,
    set_smart_collection_rules = HandlerCollections.setSmartCollectionRules,
    rename_collection = HandlerCollections.renameCollection,
    move_collection = HandlerCollections.moveCollection,
    add_to_collection = HandlerCollections.addToCollection,
    get_collection_photos = HandlerCollections.getCollectionPhotos,
    remove_from_collection = HandlerCollections.removeFromCollection,
    delete_collection = HandlerCollections.deleteCollection,
    delete_collection_set = HandlerCollections.deleteCollectionSet,
    get_point_colors = HandlerMaskPointColors.getPointColors,
    edit_point_colors = HandlerMaskPointColors.editPointColors,
    get_lens_blur = HandlerLensBlur.get,
    set_lens_blur = HandlerLensBlur.set,
    get_develop_range = HandlerDevelopRange.get,
    get_photo_metadata = HandlerMetadata.getPhotoMetadata,
    build_smart_previews = HandlerSmartPreviews.build,
    remove_smart_previews = HandlerSmartPreviews.remove,
    rotate_photos = HandlerRotation.rotate,
    summarize_develop_settings = HandlerStyleSummary.summarize,
    get_photo_preview = HandlerPreview.getPhotoPreview,
    get_photo_previews = HandlerPreview.getPhotoPreviews,
    get_culling_board = HandlerPreview.getCullingBoard,
    find_duplicate_groups = HandlerPreview.findDuplicateGroups,
    get_photo_stats = HandlerPreview.getPhotoStats,
    set_gps = HandlerMetadata.setGps,
    set_location = HandlerMetadata.setLocation,
    set_metadata = HandlerMetadata.setMetadata,
    save_xmp_metadata = HandlerXmp.saveXmpMetadata,
    list_metadata_presets = HandlerMetadataPresets.listMetadataPresets,
    apply_metadata_preset = HandlerMetadataPresets.applyMetadataPreset,
    set_ai_metadata = HandlerAiMetadata.setAiMetadata,
    get_ai_metadata = HandlerAiMetadata.getAiMetadata,
    set_keywords = HandlerOrganization.setKeywords,
    remove_keyword_subtree = HandlerOrganization.removeKeywordSubtree,
    list_keywords = HandlerKeywords.listKeywords,
    rename_keyword = HandlerKeywords.renameKeyword,
    set_keyword_synonyms = HandlerKeywords.setKeywordSynonyms,
    set_rating_and_flag = HandlerOrganization.setRatingAndFlag,
    undo_last_step = HandlerUndo.undoLastStep,
    remove_photos_from_catalog = HandlerRemoveFromCatalog.removePhotos,
    set_color_label = HandlerOrganization.setColorLabel,
    import_photos = HandlerImport.importPhotos,
    export_photos = HandlerExport.exportPhotos,
    export_photo_metadata = HandlerExport.exportPhotoMetadata,
    export_develop_settings = HandlerExport.exportDevelopSettings,
    list_export_presets = HandlerExport.listExportPresets,
    get_selected_photos = HandlerSelection.getSelectedPhotos,
    -- Test-only, no matching MCP tool contract: only the raw TCP probe
    -- (manual-test.mjs / the e2e playbook) can reach it. See HandlerSelection.
    set_selection = HandlerSelection.setSelection,
    list_develop_presets = HandlerDevelop.listDevelopPresets,
    get_develop_preset = HandlerDevelop.getDevelopPreset,
    compare_develop_presets = HandlerDevelop.compareDevelopPresets,
    create_develop_preset = HandlerDevelop.createDevelopPreset,
    export_develop_preset = HandlerDevelop.exportDevelopPreset,
    apply_develop_preset = HandlerDevelop.applyDevelopPreset,
    copy_develop_settings = HandlerDevelop.copyDevelopSettings,
    resume_operation = HandlerDevelop.resumeOperation,
    match_photo_style = HandlerDevelop.matchPhotoStyle,
    set_develop_settings = HandlerDevelop.setDevelopSettings,
    preview_batch = HandlerDevelop.previewBatch,
    approve_batch = HandlerDevelop.approveBatch,
    set_crop = HandlerDevelop.setCrop,
    set_process_version = HandlerDevelop.setProcessVersion,
    set_upright_guides = HandlerUpright.setGuides,
    list_develop_snapshots = HandlerSnapshots.list,
    create_virtual_copies = HandlerVirtualCopies.create,
    compare_edits = HandlerCompareEdits.compare,
    create_develop_snapshot = HandlerSnapshots.create,
    apply_develop_snapshot = HandlerSnapshots.apply,
    delete_develop_snapshot = HandlerSnapshots.delete,
    update_ai_settings = HandlerDevelop.updateAISettings,
    apply_denoise = HandlerDevelop.applyDenoise,
    reset_develop_adjustments = HandlerDevelop.resetDevelopAdjustments,
    apply_auto_adjustments = HandlerDevelop.applyAutoAdjustments,
    list_masks = HandlerMasks.listMasks,
    list_spots = HandlerSpots.list,
    update_spot = HandlerSpots.update,
    delete_spot = HandlerSpots.delete,
    create_gradient_mask = HandlerGradientMasks.createGradientMask,
    update_gradient_mask = HandlerGradientMasks.updateGradientMask,
    create_brush_mask = HandlerBrushMasks.createBrushMask,
    add_brush_strokes = HandlerBrushMasks.addBrushStrokes,
    create_range_mask = HandlerRangeMasks.createRangeMask,
    delete_masks = HandlerMaskDelete.deleteMasks,
    set_mask_adjustments = HandlerMaskAdjustments.setMaskAdjustments,
    get_mask = HandlerMaskRead.getMask,
    invert_mask = HandlerMaskInvert.invertMask,
    set_mask_visibility = HandlerMaskVisibility.setMaskVisibility,
    set_mask_curves = HandlerMaskCurves.setMaskCurves,
    edit_mask_point_colors = HandlerMaskPointColors.editMaskPointColors,
    create_mask = HandlerMaskCreate.createMask,
    create_mask_batch = HandlerMaskBatch.createMaskBatch,
    combine_mask = HandlerMaskCombine.combineMask,
}

-- Generous wait so the very first response after handshake doesn't get
-- dropped while LrSocket is still settling sendConnected on the response
-- side. Must stay below the server's dispatcher timeout (30s) so a real
-- send-side outage still surfaces as a server-side timeout, not silent
-- success.
local SEND_WAIT_SECONDS = 25
-- After this many seconds of waiting for sendConnected, request a fresh
-- response-side rebind. Recovers from states where the response listener
-- ended up bound-but-clientless without responseNeedsRebind being set —
-- observed on Windows in issue #110, where the post-rebind onConnected
-- fires but sendConnected is later false by the time sendResponse runs
-- and no event sets the rebind flag again.
local SEND_REBIND_TRIGGER_SECONDS = 5
-- The MCP server pings every HEARTBEAT_INTERVAL_SECONDS (server/src/index.ts).
-- Treat the connection as stale only after missing roughly three pings in a
-- row, rather than the old fixed 300s idle window. This is what lets a
-- healthy-but-quiet interactive session run indefinitely without tripping a
-- full restart (Automaat review, PR #151: "idle and stale connections are
-- indistinguishable") while still detecting a genuinely dead peer (Windows
-- onClosed unreliability, issue #134) in under two minutes.
local HEARTBEAT_INTERVAL_SECONDS = 30
local STALE_RECONNECT_SECONDS = HEARTBEAT_INTERVAL_SECONDS * 3
-- If a request is in flight when the soft threshold above is hit, give it a
-- chance to finish rather than yanking the socket out from under it — but
-- only up to this hard cap past the soft threshold. If the peer is truly
-- dead the in-flight request was already unrecoverable, so the hard cap
-- guarantees we still restart instead of waiting forever on a hung handler.
-- Bounds the blast radius of a stale-triggered restart (Automaat review,
-- PR #151: "a tool call landing in the restart window loses its response").
local STALE_RESTART_HARD_CAP_SECONDS = STALE_RECONNECT_SECONDS + 30

-- Pure decision extracted from the monitor loop so it can be unit tested
-- without driving the full async LrTasks loop (see PluginInfoProvider_spec.lua).
-- Returns whether to restart and, if so, a log-suffix noting whether the
-- hard cap (not just the soft threshold) is what triggered it.
local function shouldRestartForStaleConnection(idle, inFlightRequests, softSeconds, hardCapSeconds)
    local inFlight = (inFlightRequests or 0) > 0
    local pastSoft = idle > softSeconds
    local pastHard = idle > hardCapSeconds
    local restart = pastSoft and (not inFlight or pastHard)
    local suffix = (inFlight and pastHard) and " [hard cap, request still in flight]" or ""
    return restart, suffix
end

local TOKEN_MISMATCH_MESSAGE = "The Lightroom MCP token does not match the running plug-in. "
    .. "Click Stop Server, then Start Server in Plug-in Manager, and check LIGHTROOM_MCP_TOKEN_PATH if it is set."

local function sendResponse(response)
    if shutdownRequested() then
        addLog("Drop response (shutting down) id=" .. tostring(response.id))
        return
    end
    local waited = 0
    local selfHealRequested = false
    while not pluginState.sendConnected and waited < SEND_WAIT_SECONDS do
        if shutdownRequested() then
            addLog("Drop response (shutting down) id=" .. tostring(response.id))
            return
        end
        if not selfHealRequested and waited >= SEND_REBIND_TRIGGER_SECONDS then
            addLog("sendResponse stalled " .. SEND_REBIND_TRIGGER_SECONDS .. "s, requesting rebind id=" .. tostring(response.id))
            pluginState.responseNeedsRebind = true
            selfHealRequested = true
        end
        LrTasks.sleep(0.1)
        waited = waited + 0.1
    end
    if not pluginState.responseSocket or not pluginState.sendConnected then
        addLog("Drop response (send socket disconnected after " .. SEND_WAIT_SECONDS .. "s) id=" .. tostring(response.id))
        return
    end
    local ok, payload = pcall(function() return JSON:encode(response) end)
    if not ok then
        addLog("JSON encode failed: " .. tostring(payload))
        return
    end
    pluginState.responseSocket:send(payload .. "\n")
    pluginState.requestsProcessed = pluginState.requestsProcessed + 1
end

local activeRequests = {}
local LONG_ACTIONS = {
    compare_edits = true,
    build_smart_previews = true, remove_smart_previews = true,
    rotate_photos = true,
    set_process_version = true, export_photos = true, import_photos = true, apply_denoise = true,
    update_ai_settings = true, save_xmp_metadata = true,
    approve_batch = true,
    create_mask_batch = true, reset_develop_adjustments = true,
    apply_develop_preset = true, copy_develop_settings = true,
    resume_operation = true,
}
-- Bulk metadata writes run in chunks (CatalogWrite.lua). They get a cancel
-- context so a call the server gave up on stops at the next chunk instead of
-- holding the catalog for the rest of the batch, but no progress dialog: most
-- of these calls touch a handful of photos.
local CHUNKED_ACTIONS = {
    audit_catalog = true,
    set_develop_settings = true,
    preview_batch = true,
    set_keywords = true, set_location = true, set_gps = true, set_metadata = true,
    apply_metadata_preset = true,
}
local function isCancellable(action)
    return LONG_ACTIONS[action] or CHUNKED_ACTIONS[action]
end

local function dispatchAction(request)
    if shutdownRequested() then return end
    local id = request.id
    local action = request.action
    local params = request.params or {}

    if request.undecodable then
        addLog("Rejecting undecodable request id=" .. tostring(id))
        sendResponse({ id = id, error = "Malformed request: " .. request.undecodable })
        return
    end

    -- Heartbeat pings arrive every 30s and are pure liveness noise once the
    -- connection is healthy; skip them here so they don't dominate the
    -- 100-line ring buffer used by the status panel and drown out real
    -- request activity.
    local isHeartbeat = (action == "ping")
    if not isHeartbeat then
        addLog("Request id=" .. tostring(id) .. " action=" .. tostring(action))
    end

    -- Tracked so the stale-connection monitor can defer a restart while a
    -- real request is in flight. Held through sendResponse (not just the
    -- handler call) so the monitor can't yank the socket while a response
    -- is still queued waiting on sendConnected (see STALE_RESTART_HARD_CAP_SECONDS).
    pluginState.inFlightRequests = (pluginState.inFlightRequests or 0) + 1

    local handler = DISPATCH[action]
    if not handler then
        sendResponse({ id = id, error = "Unknown action: " .. tostring(action) })
        pluginState.inFlightRequests = math.max(0, pluginState.inFlightRequests - 1)
        return
    end

    -- xpcall, debug.traceback, and os.getenv aren't reliably exposed by
    -- Lightroom's Lua sandbox: using them in the dispatcher's error path
    -- turns a handler error into a silent nil-call that never reaches the
    -- client. Stick to LrTasks.pcall.
    local context
    if LONG_ACTIONS[action] then
        local scope = LrProgressScope { title = action, caption = "Starting" }
        scope:setCancelable(true)
        context = activeRequests[id] or { cancelled = false }
        context.lastProgress = -1
        function context:isCanceled() return self.cancelled or scope:isCanceled() end
        function context:report(progress, total, message)
            scope:setPortionComplete(progress, math.max(total, 1))
            scope:setCaption(tostring(message))
            if request.reportProgress and progress > self.lastProgress then
                self.lastProgress = progress
                sendResponse({ progressFor = id, progress = { progress = progress, total = total, message = tostring(message) } })
            end
        end
        context.scope = scope
        activeRequests[id] = context
    elseif CHUNKED_ACTIONS[action] then
        context = activeRequests[id] or { cancelled = false }
        context.lastProgress = -1
        function context:isCanceled() return self.cancelled end
        function context:report(progress, total, message)
            if request.reportProgress and progress > self.lastProgress then
                self.lastProgress = progress
                sendResponse({ progressFor = id, progress = { progress = progress, total = total, message = tostring(message) } })
            end
        end
        activeRequests[id] = context
    end
    local operation
    local execOk, resultOrErr = LrTasks.pcall(function()
        if action ~= 'get_operation_status' and params.operation_id ~= nil then
            operation = OperationStatus.start(action, params.operation_id)
            params.operation_id = nil
        end
        return handler(params, context)
    end)
    if operation then OperationStatus.finish(operation, execOk, resultOrErr) end
    activeRequests[id] = nil
    if context then
        if context:isCanceled() then addLog("Cancelled " .. action .. " id=" .. tostring(id)) end
        if context.scope then context.scope:done() end
    end
    if execOk then
        sendResponse({ id = id, result = resultOrErr })
    else
        addLog("Handler " .. action .. " error: " .. tostring(resultOrErr))
        local message = tostring(resultOrErr)
        -- Lightroom names plug-in chunks [string "Handler.lua"].
        local chunkDetail = message:match('^%[string "[^"\r\n]-%.lua"%]:%d+: (.*)$')
        local source, detail = message:match("^([^\r\n]-%.lua):%d+: (.*)$")
        if chunkDetail then
            message = chunkDetail
        elseif source and (source:match("^%S+%.lua$") or source:match("^[/\\]")
            or source:match("^%a:[/\\]") or source:match("^%.%.%.")) then
            message = detail
        end
        sendResponse({ id = id, error = message })
    end
    pluginState.inFlightRequests = math.max(0, pluginState.inFlightRequests - 1)
end

-- Runs SYNCHRONOUSLY in onMessage. Every request must carry the current
-- token in `hello`; we authenticate per-message so connection-state
-- races (reload, dual-instance, reconnect) can't desync auth from the
-- live token.
local function consumeMessage(message)
    pluginState.lastEvent = os.date("%H:%M:%S")
    pluginState.lastRequestTime = os.time()  -- track for stale connection detection; a
                                              -- heartbeat ping counts as activity same as
                                              -- any other message.

    local parsedOk, request = pcall(function() return JSON:decode(message) end)
    if not parsedOk or type(request) ~= "table" then
        addLog("JSON decode failed: " .. tostring(message))
        -- A client that cannot be decoded still deserves an answer, or it sits
        -- there until its own 30s timeout with no clue why. Salvage id+token by
        -- pattern: only an authenticated caller gets the error back, so
        -- unauthenticated garbage stays silent as before.
        local salvagedToken = message:match('"hello"%s*:%s*"([^"]*)"')
        local salvagedId = message:match('"id"%s*:%s*"([^"]*)"')
        if salvagedId and pluginState.token and salvagedToken == pluginState.token then
            return { id = salvagedId, undecodable = tostring(request) }
        end
        return nil
    end

    if not pluginState.token or request.hello ~= pluginState.token then
        -- sendResponse uses LrTasks.sleep and onMessage cannot yield.
        addLog("Auth failed (token mismatch) id=" .. tostring(request.id))
        if request.id then
            LrTasks.startAsyncTask(function()
                sendResponse({ id = request.id, error = TOKEN_MISMATCH_MESSAGE })
            end)
        end
        return nil
    end

    if request.action == "cancel" then
        local target = request.params and request.params.request_id
        if target and activeRequests[target] then activeRequests[target].cancelled = true end
        return nil
    end
    if isCancellable(request.action) and request.id then activeRequests[request.id] = { cancelled = false } end
    return request
end

local function startServer()
    if shutdownRequested() then
        addLog("Start ignored (shutting down)")
        return
    end
    if pluginState.running then
        addLog("Already running")
        return
    end
    -- Set running immediately after the guard so check-and-set is atomic.
    -- generateToken/writeTokenFile/readPortPrefs below can yield the
    -- cooperative LrTasks scheduler (token file I/O), and a second caller
    -- waking in that window would otherwise pass the guard too and bind a
    -- second pair of LrSocket listeners on the same ports.
    pluginState.running = true

    pluginState.token = generateToken()
    local tokenWritten = writeTokenFile(pluginState.token)
    if tokenWritten then
        addLog("Token written to " .. tokenFilePath())
    end

    local requestPort, responsePort = readPortPrefs()
    pluginState.requestPort = requestPort
    pluginState.responsePort = responsePort

    -- Tag this invocation. resetForReload reuses the same _G state table in
    -- place, so a prior instance's async context-cleanup handler (registered
    -- below) and this fresh start share one table. If that old cleanup fires
    -- AFTER we rebind here it would close the new sockets and wipe the new
    -- token, leaving a dead-but-running server (issues #121, #137). The
    -- handler captures this id and skips teardown once superseded (mirrors
    -- responseGen). Bumped in the synchronous prologue so the id is live
    -- before the old cleanup can interleave with the new binds.
    pluginState.instanceId = (pluginState.instanceId or 0) + 1
    local instanceId = pluginState.instanceId
    addLog("Starting LrSocket servers")

    LrFunctionContext.postAsyncTaskWithContext("LightroomMCPServer", function(context)
        context:addCleanupHandler(function()
            if pluginState.instanceId ~= instanceId then
                -- A newer startServer superseded this instance; its sockets
                -- and token now own the shared state table. Tearing them down
                -- here would kill the live server, so leave them be.
                addLog("Stale cleanup skipped (instance " .. instanceId .. " superseded)")
                return
            end
            addLog("Server task context cleanup")
            pluginState.running = false
            if pluginState.requestSocket then
                pcall(function() pluginState.requestSocket:close() end)
            end
            if pluginState.responseSocket then
                pcall(function() pluginState.responseSocket:close() end)
            end
            pluginState.requestSocket = nil
            pluginState.responseSocket = nil
            pluginState.sendConnected = false
            pluginState.receiveConnected = false
            pluginState.token = nil
        end)

        local function bindRequest(myGen)
            local function isLive() return pluginState.requestGen == myGen end
            return LrSocket.bind {
                functionContext = context,
                plugin = _PLUGIN,
                port = requestPort,
                mode = "receive",
                onConnected = function()
                    if not isLive() then return end
                    pluginState.receiveConnected = true
                    pluginState.lastConnectedTime = os.time()
                    -- A stale lastRequestTime from a prior session (e.g. user
                    -- Stop/Start after the connection sat idle >90s) must not
                    -- leak into this connection's idle clock, or the monitor
                    -- loop sees a huge idle value on the very first tick and
                    -- restarts immediately. Idle now starts from
                    -- lastConnectedTime until the first real message arrives.
                    pluginState.lastRequestTime = nil
                    if pluginState.freshRestart then
                        -- Sockets were fully closed and rebound by the stale-detection
                        -- restart (issue #134 Windows workaround). The response listener
                        -- already accepted a fresh MCP client; no stale send-side
                        -- connection to flush. Skipping the rebind prevents the
                        -- request->response->request cycling that delays the first
                        -- post-restart response past the 30 s MCP timeout.
                        pluginState.freshRestart = false
                        addLog("REQUEST socket connected (post-restart)")
                    else
                        -- New request client on a live server = new MCP session. Force
                        -- a response-side rebind: LrSocket send-mode does not reliably
                        -- notice client disconnect on Windows, so sendConnected can stay
                        -- true pointing at a dead socket and :send() writes to the void.
                        pluginState.sendConnected = false
                        pluginState.responseNeedsRebind = true
                        addLog("REQUEST socket connected")
                    end
                end,
                onMessage = function(_, message)
                    if shutdownRequested() then return end
                    local request = consumeMessage(message)
                    if request then
                        LrTasks.startAsyncTask(function()
                            dispatchAction(request)
                        end)
                    end
                end,
                onClosed = function()
                    if not isLive() then return end
                    pluginState.receiveConnected = false
                    pluginState.requestNeedsRebind = true
                    -- A close during the bind is logged, throttled, by the loop.
                    if not pluginState.requestBinding then
                        addLog("REQUEST socket closed (gen=" .. myGen .. ")")
                    end
                end,
                onError = function(_, err)
                    if not isLive() then return end
                    local errStr = tostring(err)
                    if isBindFailure(errStr) then
                        logBindFailure("REQUEST", requestPort, errStr)
                    end
                    if isNoClientError(errStr) then
                        if not pluginState.receiveConnected then
                            pluginState.requestNeedsReconnect = true
                        end
                    else
                        pluginState.receiveConnected = false
                        pluginState.requestNeedsRebind = true
                        addLog("REQUEST socket error: " .. errStr)
                    end
                end,
            }
        end

        -- Each rebind bumps a generation. Old-listener callbacks compare
        -- their captured gen to the live one and ignore themselves if
        -- stale. Without this, an onError/onClosed from the just-closed
        -- listener can flag rebind AGAIN immediately after we just
        -- finished rebinding, looping us out of the new client.
        pluginState.responseGen = 0
        -- Clear loop-control flags so a reused state table (in-place
        -- resetForReload, or a panel Stop->Start) doesn't enter the monitor
        -- loop with a stale reconnect/rebind pending and churn the sockets we
        -- just bound on the first tick.
        pluginState.requestGen = 0
        pluginState.requestNeedsReconnect = false
        pluginState.requestNeedsRebind = false
        pluginState.responseNeedsRebind = false
        pluginState.responseNeedsReconnect = false

        -- bindResponse takes myGen explicitly so callers can pre-bump the
        -- generation BEFORE calling :close() on the prior listener. On
        -- platforms where LrSocket invokes onClosed synchronously during
        -- close (suspected on Windows, per issue #110), a stale callback
        -- would otherwise see isLive()==true and re-set responseNeedsRebind
        -- after we just cleared it.
        local function bindResponse(myGen)
            local function isLive() return pluginState.responseGen == myGen end
            return LrSocket.bind {
                functionContext = context,
                plugin = _PLUGIN,
                port = responsePort,
                mode = "send",
                onConnected = function()
                    if not isLive() then return end
                    pluginState.sendConnected = true
                    addLog("RESPONSE socket connected")
                end,
                onClosed = function()
                    if not isLive() then return end
                    pluginState.sendConnected = false
                    pluginState.responseNeedsRebind = true
                    if not pluginState.responseBinding then
                        addLog("RESPONSE socket closed (gen=" .. myGen .. ")")
                    end
                end,
                onError = function(_, err)
                    if not isLive() then return end
                    local errStr = tostring(err)
                    if isBindFailure(errStr) then
                        logBindFailure("RESPONSE", responsePort, errStr)
                    end
                    if isNoClientError(errStr) then
                        if not pluginState.sendConnected then
                            pluginState.responseNeedsReconnect = true
                        end
                    else
                        pluginState.sendConnected = false
                        pluginState.responseNeedsRebind = true
                        addLog("RESPONSE socket error: " .. errStr)
                    end
                end,
            }
        end

        -- Bump first, then bind, so the initial listener owns gen=1 (any
        -- pre-existing stale callbacks from a Reload Plug-in cycle were
        -- bound against gen=0 and stay ignored).
        pluginState.responseGen = pluginState.responseGen + 1
        pluginState.requestGen = pluginState.requestGen + 1
        pluginState.requestSocket = bindRequest(pluginState.requestGen)
        addLog("REQUEST bound on " .. requestPort .. " gen=" .. pluginState.requestGen)
        pluginState.responseSocket = bindResponse(pluginState.responseGen)
        addLog("RESPONSE bound on " .. responsePort .. " gen=" .. pluginState.responseGen)

        -- Without our own token on disk the file still holds a predecessor's,
        -- which would read as "superseded" and stop this live server.
        local myToken = tokenWritten and pluginState.token or nil
        local ticks = 0
        -- A bind retry waits BIND_RETRY_SECONDS, so the tick count no longer
        -- tracks time; check right after such a wait as well.
        local checkSupersededNow = false
        while pluginState.running and pluginState.instanceId == instanceId and not shutdownRequested() do
            ticks = ticks + 1
            local checkSuperseded = checkSupersededNow or ticks % SUPERSEDED_CHECK_TICKS == 0
            if ticks % 60 == 0 then OperationStatus.prune() end
            checkSupersededNow = false
            if checkSuperseded and isSuperseded(myToken, readTokenFile()) then
                addLog("Superseded by a newer plugin instance (token file changed), releasing ports")
                pluginState.running = false
                break
            end
            if pluginState.requestNeedsRebind then
                pluginState.requestGen = pluginState.requestGen + 1
                local newGen = pluginState.requestGen
                if pluginState.requestSocket then
                    pcall(function() pluginState.requestSocket:close() end)
                end
                pluginState.receiveConnected = false
                LrTasks.sleep(0.1)
                if shutdownRequested() then break end
                -- Clear the flags before binding: while the port is still held
                -- (a relaunch into another catalog, with the closing Lightroom
                -- holding it), LrSocket.bind calls onClosed before it returns,
                -- and the rebind that sets must stay pending. Clearing after the
                -- bind left nothing listening and nothing logged (LrC 16.0.1).
                pluginState.requestNeedsRebind = false
                pluginState.requestNeedsReconnect = false
                pluginState.requestBinding = true
                pluginState.requestSocket = bindRequest(newGen)
                pluginState.requestBinding = false
                if pluginState.requestNeedsRebind then
                    -- Closed at once: retried after a pause, not every tick.
                    logBindFailure("REQUEST", requestPort, "closed while binding")
                    LrTasks.sleep(BIND_RETRY_SECONDS)
                    checkSupersededNow = true
                else
                    addLog("REQUEST rebound on " .. requestPort .. " gen=" .. newGen)
                end
            elseif pluginState.requestNeedsReconnect and pluginState.requestSocket then
                pluginState.requestNeedsReconnect = false
                local reconnected, reconnectErr = LrTasks.pcall(function() pluginState.requestSocket:reconnect() end)
                if not reconnected then
                    addLog("REQUEST reconnect failed, rebinding: " .. tostring(reconnectErr))
                    pluginState.requestNeedsRebind = true
                end
            end
            -- Response socket has two recovery paths:
            -- - rebind: full close+rebind for true client disconnect
            -- - reconnect: cheap reconnect for listen-side timeouts
            if pluginState.responseNeedsRebind then
                -- Pre-bump gen BEFORE close so any synchronous onClosed
                -- callback fired during close() sees isLive()==false and
                -- ignores itself. Without this, the OLD listener's close
                -- callback re-sets responseNeedsRebind after we clear it
                -- below, looping the rebind on the next tick. Issue #110
                -- suspected Windows trigger.
                pluginState.responseGen = pluginState.responseGen + 1
                local newGen = pluginState.responseGen
                if pluginState.responseSocket then
                    pcall(function() pluginState.responseSocket:close() end)
                end
                pluginState.sendConnected = false
                -- Brief yield so any kernel cleanup of the just-closed
                -- listener completes before we try to bind the same port
                -- again. The actual server-side reconnect takes ~1s, so
                -- 100ms here doesn't meaningfully delay recovery.
                LrTasks.sleep(0.1)
                if shutdownRequested() then break end
                -- Cleared before binding, as for the request listener above.
                pluginState.responseNeedsRebind = false
                pluginState.responseNeedsReconnect = false
                pluginState.responseBinding = true
                pluginState.responseSocket = bindResponse(newGen)
                pluginState.responseBinding = false
                if pluginState.responseNeedsRebind then
                    logBindFailure("RESPONSE", responsePort, "closed while binding")
                    LrTasks.sleep(BIND_RETRY_SECONDS)
                    checkSupersededNow = true
                else
                    addLog("RESPONSE rebound on " .. responsePort .. " gen=" .. newGen)
                end
            elseif pluginState.responseNeedsReconnect and pluginState.responseSocket then
                pluginState.responseNeedsReconnect = false
                local reconnected, reconnectErr = LrTasks.pcall(function() pluginState.responseSocket:reconnect() end)
                if not reconnected then
                    addLog("RESPONSE reconnect failed, rebinding: " .. tostring(reconnectErr))
                    pluginState.responseNeedsRebind = true
                end
            end
            -- Full restart requested by stale detection
            if pluginState.needsFullRestart then
                pluginState.needsFullRestart = false
                LrTasks.startAsyncTask(function()
                    addLog("Restarting server (stale connection recovery)")
                    -- stopServer() is declared after startServer() in this file
                    -- and is not an upvalue here; inline its effect directly.
                    pluginState.running = false
                    LrTasks.sleep(0.5)
                    startServer()
                end)
            end
            -- Stale connection detection: Windows LrSocket does not reliably
            -- fire onClosed when the remote MCP server process exits (issue #134).
            -- The MCP server pings every HEARTBEAT_INTERVAL_SECONDS, so as long as
            -- the connection is genuinely alive, lastRequestTime keeps advancing
            -- even with no real tool calls in flight. If receiveConnected is true
            -- but nothing (including a heartbeat) has arrived for
            -- STALE_RECONNECT_SECONDS, the peer is actually gone, not just idle.
            -- Defer past that soft threshold while a real request is in flight,
            -- up to STALE_RESTART_HARD_CAP_SECONDS, so we don't yank the socket
            -- out from under a response that's about to be sent.
            if pluginState.receiveConnected then
                local ref = pluginState.lastRequestTime or pluginState.lastConnectedTime
                if ref then
                    local idle = os.time() - ref
                    local restart, suffix = shouldRestartForStaleConnection(
                        idle, pluginState.inFlightRequests, STALE_RECONNECT_SECONDS, STALE_RESTART_HARD_CAP_SECONDS)
                    if restart then
                        addLog("Stale connection: " .. idle .. "s since last heartbeat, scheduling restart" .. suffix)
                        pluginState.lastRequestTime = nil
                        pluginState.lastConnectedTime = nil
                        pluginState.needsFullRestart = true
                        pluginState.freshRestart = true
                    end
                end
            end
            LrTasks.sleep(0.2)
        end

        addLog("Server loop exiting")
        -- Socket cleanup runs in context:addCleanupHandler above.
    end)
end

local function startServerFromPanel()
    pluginState.shuttingDown = false
    startServer()
end

local function stopServer()
    if not pluginState.running then
        addLog("Not running")
        return
    end
    addLog("Stopping LrSocket servers")
    pluginState.running = false
    for _, activeRequest in pairs(activeRequests) do activeRequest.cancelled = true end
end

-- Called by PluginInit on plugin load/reload (never on a Plug-in Manager
-- render). Reload re-runs PluginInit while a prior instance's state may
-- still live on _G in the same Lua state, with `running` stale-true and
-- its task context already cancelled by Lightroom. Clear the flag so the
-- subsequent startServer() isn't blocked by its "Already running" guard,
-- and signal any surviving monitor loop to exit. Reset IN PLACE (not a new
-- table) so this module's pluginState and the old loop's closure keep
-- pointing at the same table — flipping running here is what stops it.
local function resetForReload()
    pluginState.shuttingDown = false
    if not pluginState.running then return end
    addLog("Reload detected - resetting previous server instance")
    pluginState.running = false
    if pluginState.requestSocket then
        pcall(function() pluginState.requestSocket:close() end)
    end
    if pluginState.responseSocket then
        pcall(function() pluginState.responseSocket:close() end)
    end
    pluginState.requestSocket = nil
    pluginState.responseSocket = nil
    pluginState.sendConnected = false
    pluginState.receiveConnected = false
    pluginState.token = nil
    -- Return the rest of the transient runtime state to fresh-state defaults
    -- so the Plug-in Manager reports honest status after a reload (no
    -- carried-over lastEvent / counters / ports) and the next startServer
    -- can't inherit a stale reconnect/rebind request. instanceId is
    -- deliberately NOT reset -- it must keep advancing so a superseded
    -- instance's cleanup handler stays a no-op (see startServer).
    pluginState.requestNeedsReconnect = false
    pluginState.requestNeedsRebind = false
    pluginState.responseNeedsRebind = false
    pluginState.responseNeedsReconnect = false
    pluginState.lastEvent = nil
    pluginState.requestsProcessed = 0
    pluginState.requestPort = nil
    pluginState.responsePort = nil
    pluginState.lastRequestTime = nil
    pluginState.lastConnectedTime = nil
    pluginState.needsFullRestart = false
    pluginState.freshRestart = false
    pluginState.inFlightRequests = 0
end

local function shutdown()
    pluginState.shuttingDown = true
    pluginState.running = false
    pluginState.requestNeedsReconnect = false
    pluginState.requestNeedsRebind = false
    pluginState.responseNeedsRebind = false
    pluginState.responseNeedsReconnect = false
    pluginState.needsFullRestart = false
    pluginState.freshRestart = false
    pluginState.sendConnected = false
    pluginState.receiveConnected = false
    pluginState.token = nil
end

addLog("PluginInfoProvider loaded")

local PluginInfoProvider = {
    startServer = startServer,
    startServerFromPanel = startServerFromPanel,
    stopServer = stopServer,
    shutdown = shutdown,
    resetForReload = resetForReload,
    -- Exposed for PluginInfoProvider_spec.lua only; not used elsewhere in the plugin.
    shouldRestartForStaleConnection = shouldRestartForStaleConnection,
    logBindFailure = logBindFailure,
    isSuperseded = isSuperseded,
    BIND_FAILURE_LOG_INTERVAL_SECONDS = BIND_FAILURE_LOG_INTERVAL_SECONDS,
    handlePing = DISPATCH.ping,
    HEARTBEAT_INTERVAL_SECONDS = HEARTBEAT_INTERVAL_SECONDS,
    STALE_RECONNECT_SECONDS = STALE_RECONNECT_SECONDS,
    STALE_RESTART_HARD_CAP_SECONDS = STALE_RESTART_HARD_CAP_SECONDS,
}

function PluginInfoProvider.sectionsForTopOfDialog(f, propertyTable)
    local prefs = LrPrefs.prefsForPlugin()
    if prefs.autoStartServer == nil then
        prefs.autoStartServer = true
    end
    propertyTable.autoStartServer = prefs.autoStartServer
    propertyTable:addObserver('autoStartServer', function(_, _, value)
        prefs.autoStartServer = value
    end)

    local cfgRequestPort, cfgResponsePort = readPortPrefs()
    propertyTable.requestPort = cfgRequestPort
    propertyTable.responsePort = cfgResponsePort
    propertyTable:addObserver('requestPort', function(_, _, value)
        local n = tonumber(value)
        if validPort(n) then prefs.requestPort = n end
    end)
    propertyTable:addObserver('responsePort', function(_, _, value)
        local n = tonumber(value)
        if validPort(n) then prefs.responsePort = n end
    end)

    local activeRequest = pluginState.requestPort or cfgRequestPort
    local activeResponse = pluginState.responsePort or cfgResponsePort

    local statusText = "=== Lightroom MCP Status ===\n\n"
    statusText = statusText .. "Running: " .. tostring(pluginState.running) .. "\n"
    statusText = statusText .. "Request socket connected: " .. tostring(pluginState.receiveConnected) .. "\n"
    statusText = statusText .. "Response socket connected: " .. tostring(pluginState.sendConnected) .. "\n"
    statusText = statusText .. "Last event: " .. (pluginState.lastEvent or "Never") .. "\n"
    statusText = statusText .. "Requests processed: " .. pluginState.requestsProcessed .. "\n"
    statusText = statusText .. "Request port: " .. activeRequest .. " (mode=receive)\n"
    statusText = statusText .. "Response port: " .. activeResponse .. " (mode=send)\n"
    statusText = statusText .. "Log file: " .. (Log.filePath() or "(unavailable)") .. "\n"
    statusText = statusText .. "\nRecent logs:\n"
    local startIdx = math.max(1, #pluginState.log - 15)
    for i = startIdx, #pluginState.log do
        statusText = statusText .. "  " .. pluginState.log[i] .. "\n"
    end

    return {
        {
            title = "Lightroom MCP Server Status",
            -- Without it, LrC 16.1 resolves the bindings to nothing: the fields
            -- render empty and edits never reach the observers.
            bind_to_object = propertyTable,
            f:static_text {
                title = statusText,
                fill_horizontal = 1,
                width_in_chars = 70,
                height_in_lines = 25,
            },
            f:checkbox {
                title = "Auto-start server on Lightroom launch",
                value = LrView.bind('autoStartServer'),
            },
            f:row {
                f:static_text { title = "Request port:", width = 110 },
                f:edit_field {
                    value = LrView.bind('requestPort'),
                    width_in_chars = 7,
                    precision = 0,
                    min = 1,
                    max = 65535,
                },
                f:static_text { title = "(default 58763)" },
            },
            f:row {
                f:static_text { title = "Response port:", width = 110 },
                f:edit_field {
                    value = LrView.bind('responsePort'),
                    width_in_chars = 7,
                    precision = 0,
                    min = 1,
                    max = 65535,
                },
                f:static_text { title = "(default 58764)" },
            },
            f:static_text {
                title = "Port changes apply on next Start. Server env vars must match: LIGHTROOM_MCP_REQUEST_PORT / LIGHTROOM_MCP_RESPONSE_PORT.",
                fill_horizontal = 1,
                width_in_chars = 70,
                height_in_lines = 2,
            },
            f:row {
                -- Two buttons rather than one toggle. The toggle's title was
                -- computed once at render, so after Stop it still read "Stop
                -- Server" and clicking it only logged "Not running" -- there was
                -- no way to start again without closing and reopening the
                -- dialog. A bound title does not work here: Lightroom ignores a
                -- binding on a push_button title.
                f:push_button {
                    title = "Start Server",
                    action = function()
                        if pluginState.running then
                            addLog("Start ignored (already running)")
                            return
                        end
                        startServerFromPanel()
                    end,
                },
                f:push_button {
                    title = "Stop Server",
                    action = function()
                        stopServer()
                    end,
                },
                f:push_button {
                    title = "Show Status",
                    action = function()
                        local lines = {
                            "Running: " .. tostring(pluginState.running),
                            "Request socket connected: " .. tostring(pluginState.receiveConnected),
                            "Response socket connected: " .. tostring(pluginState.sendConnected),
                            "Last event: " .. (pluginState.lastEvent or "Never"),
                            "Requests processed: " .. pluginState.requestsProcessed,
                            "Log file: " .. (Log.filePath() or "(unavailable)"),
                            "",
                            "Recent logs:",
                        }
                        local logStart = math.max(1, #pluginState.log - 30)
                        for i = logStart, #pluginState.log do
                            table.insert(lines, "  " .. pluginState.log[i])
                        end
                        LrDialogs.message("Lightroom MCP Status", table.concat(lines, "\n"), "info")
                    end,
                },
            },
        },
    }
end

return PluginInfoProvider
