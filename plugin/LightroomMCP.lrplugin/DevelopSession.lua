local LrApplicationView = import 'LrApplicationView'
local LrDevelopController = import 'LrDevelopController'
local LrSelection = import 'LrSelection'
local LrTasks = import 'LrTasks'

local Log = require 'Log'
local Revision = require 'DevelopRevision'
local PhotoSources = require 'PhotoSources'
local RuntimeSupport = require 'RuntimeSupport'

local DevelopSession = {}

local SELECT_TIMEOUT_SECONDS = 10
-- A short first try in the active source before switching to the photo's own
-- folder: three selection attempts (RESELECT_SECONDS apart), not the full timeout.
local QUICK_SELECT_SECONDS = 3
local RESELECT_SECONDS = 1
local POLL_SECONDS = 0.1
local PHOTO_SETTLE_SECONDS = 0.5

local MASK_API_MINIMUM_VERSION = "Lightroom Classic 11"

local runningTool = nil
local controllerEdits = {
    create_mask = true, create_mask_batch = true, combine_mask = true, invert_mask = true,
    delete_masks = true, set_mask_adjustments = true, set_mask_curves = true,
    edit_mask_point_colors = true, edit_point_colors = true, set_mask_visibility = true,
    set_lens_blur = true, update_spot = true, delete_spot = true,
    set_upright_guides = true, set_process_version = true, apply_auto_adjustments = true,
    reset_develop_adjustments = true,
}

function DevelopSession.waitFor(predicate, timeoutSeconds)
    local waited = 0
    while waited < timeoutSeconds do
        if predicate() then return true end
        LrTasks.sleep(POLL_SECONDS)
        waited = waited + POLL_SECONDS
    end
    return predicate()
end

function DevelopSession.retryUntil(done, action, timeoutSeconds, intervalSeconds)
    intervalSeconds = intervalSeconds or RESELECT_SECONDS
    local sinceAction = intervalSeconds
    local reached = DevelopSession.waitFor(function()
        if done() then return true end
        if sinceAction >= intervalSeconds then
            action()
            sinceAction = 0
        end
        sinceAction = sinceAction + POLL_SECONDS
        return false
    end, timeoutSeconds or SELECT_TIMEOUT_SECONDS)
    -- the closing poll may fire one last action, so judge its result
    return reached or done()
end

local retryUntil = DevelopSession.retryUntil

local function selectAndWait(catalog, photo, selection, timeoutSeconds)
    return retryUntil(
        function() return catalog:getTargetPhoto() == photo end,
        function() catalog:setSelectedPhotos(photo, selection) end,
        timeoutSeconds)
end

local function selectionMatches(catalog, photo, selection)
    if catalog:getTargetPhoto() ~= photo then return false end
    local expected = {}
    for _, selected in ipairs(selection or { photo }) do expected[selected] = true end
    for _, selected in ipairs(catalog:getTargetPhotos() or {}) do
        if not expected[selected] then return false end
        expected[selected] = nil
    end
    return next(expected) == nil
end

local function restoreSelectionAndWait(catalog, photo, selection)
    return retryUntil(
        function() return selectionMatches(catalog, photo, selection) end,
        function() catalog:setSelectedPhotos(photo, selection) end)
end

local function selectNoneAndWait(catalog)
    local quietChecks = 0
    return retryUntil(function()
        quietChecks = catalog:getTargetPhoto() == nil and quietChecks + 1 or 0
        return quietChecks >= RESELECT_SECONDS / POLL_SECONDS + 1
    end, function() LrSelection.selectNone() end)
end

-- Selects the photo in the active source, then in its own folder, and only then
-- in All Photographs, which takes tens of seconds to load on a large catalog.
-- state.switchedSource tells restoreView to restore the sources. The folder step
-- is taken once per run: a later photo outside that folder goes to All
-- Photographs, so a batch mixing folders loads All Photographs at most once.
-- Once there every photo is reachable, so a later miss is final.
function DevelopSession.activate(catalog, photo, state)
    local inAll = state.allPhotos
    if selectAndWait(catalog, photo, { photo }, inAll and SELECT_TIMEOUT_SECONDS or QUICK_SELECT_SECONDS) then
        return true
    end
    if inAll then return false end
    if not state.switchedSource then
        local found, folders = LrTasks.pcall(PhotoSources.folders, catalog, { photo })
        if not found then Log.warn("Could not resolve the photo's folder: " .. tostring(folders)) end
        if found and folders then
            state.switchedSource = true
            if LrTasks.pcall(function() catalog:setActiveSources(folders) end)
                and selectAndWait(catalog, photo, { photo }) then
                return true
            end
        end
    end
    state.switchedSource = true
    state.allPhotos = true
    local ok = LrTasks.pcall(function() catalog:setActiveSources({ catalog.kAllPhotos }) end)
    if not ok then return false end
    return selectAndWait(catalog, photo, { photo })
end

local function captureView(catalog)
    local active = catalog:getTargetPhoto()
    return {
        module = LrApplicationView.getCurrentModuleName(),
        sources = catalog:getActiveSources(),
        active = active,
        selection = active and catalog:getTargetPhotos() or nil,
    }
end

local function restoreView(catalog, view, state)
    if view.module ~= LrApplicationView.getCurrentModuleName() then
        LrTasks.pcall(function() LrApplicationView.switchToModule(view.module) end)
    end
    if state.switchedSource and view.sources then
        LrTasks.pcall(function() catalog:setActiveSources(view.sources) end)
    end
    if view.active then
        LrTasks.pcall(function() restoreSelectionAndWait(catalog, view.active, view.selection) end)
    else
        LrTasks.pcall(function() selectNoneAndWait(catalog) end)
    end
end

local function developModuleShowing()
    return LrApplicationView.getCurrentModuleName() == "develop"
end

function DevelopSession.openDevelop(isReady)
    if not developModuleShowing() then
        LrApplicationView.switchToModule("develop")
    end
    if not DevelopSession.waitFor(isReady or developModuleShowing, SELECT_TIMEOUT_SECONDS) then
        error("Develop module did not open")
    end
end

local function runBody(toolName, catalog, restore, body)
    local state = {}
    local view
    local ok, result = LrTasks.pcall(function()
        if restore then view = captureView(catalog) end
        return body(state)
    end)
    if view then
        local restored, restoreError = LrTasks.pcall(restoreView, catalog, view, state)
        if not restored then
            Log.warn(string.format("%s could not restore the Develop view: %s", toolName, tostring(restoreError)))
        end
    end
    if not ok then error(result, 0) end
    return result
end

function DevelopSession.run(toolName, catalog, restore, body)
    if runningTool then
        error(runningTool .. " is already running; wait for it to finish, then call again")
    end
    runningTool = toolName
    local ok, result = LrTasks.pcall(runBody, toolName, catalog, restore, body)
    Revision.controller(nil)
    runningTool = nil
    if not ok then error(result, 0) end
    return result
end

function DevelopSession.restoringView(toolName, catalog, body)
    return runBody(toolName, catalog, true, body)
end

function DevelopSession.flushPendingEdits()
    if type(LrDevelopController.stopTracking) == "function" then
        LrTasks.pcall(LrDevelopController.stopTracking, true)
    end
end

function DevelopSession.openPhoto(catalog, photo, state)
    local alreadyShowingPhoto = developModuleShowing() and catalog:getTargetPhoto() == photo
    DevelopSession.openDevelop()
    if not DevelopSession.activate(catalog, photo, state) then
        error("Could not open photo " .. tostring(photo.localIdentifier) .. " in Develop")
    end
    if alreadyShowingPhoto then DevelopSession.flushPendingEdits() end
    LrTasks.sleep(PHOTO_SETTLE_SECONDS)
    if catalog:getTargetPhoto() ~= photo then
        error("Another photo became active in Develop while opening photo "
            .. tostring(photo.localIdentifier))
    end
    if controllerEdits[runningTool] then Revision.controller(photo) end
end

function DevelopSession.withPhoto(toolName, catalog, photo, fn)
    return DevelopSession.run(toolName, catalog, true, function(state)
        DevelopSession.openPhoto(catalog, photo, state)
        return fn()
    end)
end

function DevelopSession.requireMaskApi(toolName)
    if RuntimeSupport.missing(LrDevelopController, RuntimeSupport.masks) then
        error(toolName .. " needs " .. MASK_API_MINIMUM_VERSION .. " or later")
    end
end

return DevelopSession
