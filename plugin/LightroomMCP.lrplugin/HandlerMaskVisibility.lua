local LrApplicationView = import 'LrApplicationView'
local LrDevelopController = import 'LrDevelopController'
local LrTasks = import 'LrTasks'

local DevelopSession = require 'DevelopSession'
local Revision = require 'DevelopRevision'
local MaskSelection = require 'MaskSelection'

local HandlerMaskVisibility = {}
local TOOL = "set_mask_visibility"
local TIMEOUT = 5

local function findById(items, id)
    for _, item in ipairs(items or {}) do
        if item.ID == id then return item end
    end
end

local function readHidden(catalog, photo, maskId, toolId, expected)
    local hidden, lastError
    local ready = DevelopSession.waitFor(function()
        if catalog:getTargetPhoto() ~= photo then error("The active photo changed") end
        local ok, masks = LrTasks.pcall(LrDevelopController.getAllMasks)
        if not ok then
            lastError = tostring(masks)
            return false
        end
        lastError = nil
        local target = findById(masks, maskId)
        if not target then
            lastError = "Mask not found: " .. maskId
            return false
        end
        if toolId then
            target = findById(target.Tools, toolId)
            if not target then error("Tool not found in mask " .. maskId .. ": " .. toolId) end
        end
        hidden = target.Hidden
        if type(hidden) ~= "boolean" then
            error("Lightroom did not report visibility for " .. (toolId or maskId))
        end
        return expected == nil or hidden == expected
    end, TIMEOUT)
    if not ready then
        error(lastError or ("Lightroom did not confirm visibility for " .. (toolId or maskId) .. ". Check list_masks."))
    end
    return hidden
end

local function selectAndWait(get, choose, id)
    if not DevelopSession.retryUntil(function() return get() == id end,
        function() choose(id) end, TIMEOUT) then
        error("Lightroom could not select " .. id)
    end
end

local function selectTarget(maskId, toolId)
    selectAndWait(LrDevelopController.getSelectedMask, LrDevelopController.selectMask, maskId)
    if toolId then
        selectAndWait(LrDevelopController.getSelectedMaskTool, LrDevelopController.selectMaskTool, toolId)
    end
end

local function selectedId(value)
    if type(value) == "string" and value ~= "" then return value end
end

local function captureSelection()
    local selection = { mode = LrDevelopController.getSelectedTool() }
    if not selectedId(selection.mode) then error("Lightroom did not report the active Develop tool") end
    if selection.mode == "masking" then
        selection.mask = selectedId(LrDevelopController.getSelectedMask())
        if selection.mask then selection.tool = selectedId(LrDevelopController.getSelectedMaskTool()) end
    end
    return selection
end

local function restoreSelection(selection)
    selectAndWait(LrDevelopController.getSelectedTool, LrDevelopController.selectTool, selection.mode)
    if selection.mask then
        selectTarget(selection.mask, selection.tool)
        if not selection.tool and not DevelopSession.retryUntil(function()
            return LrDevelopController.getSelectedMask() == selection.mask
                and not selectedId(LrDevelopController.getSelectedMaskTool())
        end, function() LrDevelopController.selectMask(selection.mask) end, TIMEOUT) then
            error("Lightroom did not clear the component selection")
        end
    elseif selection.mode == "masking" and selectedId(LrDevelopController.getSelectedMask()) then
        -- The SDK has no deselect-mask call. Reopen the panel and verify it cleared.
        selectAndWait(LrDevelopController.getSelectedTool, LrDevelopController.selectTool, "loupe")
        selectAndWait(LrDevelopController.getSelectedTool, LrDevelopController.selectTool, "masking")
        if not DevelopSession.waitFor(function()
            return not selectedId(LrDevelopController.getSelectedMask())
        end, TIMEOUT) then error("Lightroom kept a mask selected") end
    end
end

local function preservingSelection(catalog, body)
    local photo = catalog:getTargetPhoto()
    local selection = captureSelection()
    local ok, result = LrTasks.pcall(body)
    local restored, reason = LrTasks.pcall(function()
        if catalog:getTargetPhoto() ~= photo then error("The active photo changed") end
        restoreSelection(selection)
    end)
    if not restored then
        local prefix = ok and "" or tostring(result) .. ". "
        if ok and result then prefix = "Visibility changed. " end
        error(prefix .. "Could not restore the Develop selection: " .. tostring(reason), 0)
    end
    if not ok then error(result, 0) end
    return result
end

local function changeVisibility(catalog, photo, maskId, toolId, hidden, toggle)
    if readHidden(catalog, photo, maskId, toolId) == hidden then return false end
    return preservingSelection(catalog, function()
        selectAndWait(LrDevelopController.getSelectedTool, LrDevelopController.selectTool, "masking")
        selectTarget(maskId, toolId)
        -- Selection yields. Recheck the target and its flag before the single toggle.
        local current = readHidden(catalog, photo, maskId, toolId)
        if catalog:getTargetPhoto() ~= photo or LrDevelopController.getSelectedMask() ~= maskId
            or (toolId and LrDevelopController.getSelectedMaskTool() ~= toolId) then
            error("The selected photo, mask or component changed before setting visibility")
        end
        if current == hidden then return false end
        if toggle(toolId or maskId) == false then error("Lightroom refused to change visibility") end
        Revision.invalidate(photo)
        DevelopSession.flushPendingEdits()
        readHidden(catalog, photo, maskId, toolId, hidden)
        return true
    end)
end

function HandlerMaskVisibility.setMaskVisibility(args)
    local photoId, maskId = MaskSelection.requireTarget(args)
    local toolId, hidden = args.tool_id, args.hidden
    if toolId ~= nil and (type(toolId) ~= "string" or toolId == "") then error("Invalid tool_id") end
    if type(hidden) ~= "boolean" then error("hidden must be a boolean") end
    local toggle = toolId and "toggleHideMaskTool" or "toggleHideMask"
    MaskSelection.requireControllerFunctions(TOOL, {
        toggle, "getSelectedMask", "getSelectedMaskTool", "getSelectedTool", "selectTool",
    }, "Lightroom Classic 11")
    local catalog, photo = MaskSelection.resolvePhotoForWrite(photoId)
    local function edit()
        return DevelopSession.restoringView(TOOL, catalog, function(state)
            DevelopSession.openPhoto(catalog, photo, state)
            return changeVisibility(catalog, photo, maskId, toolId, hidden, LrDevelopController[toggle])
        end)
    end
    local changed = DevelopSession.run(TOOL, catalog, false, function()
        -- Changing photos can clear the original photo's active mask and tool.
        if LrApplicationView.getCurrentModuleName() == "develop" and catalog:getTargetPhoto() ~= photo then
            return preservingSelection(catalog, edit)
        end
        return edit()
    end)
    return { success = true, photo_id = photoId, mask_id = maskId, tool_id = toolId,
        hidden = hidden, changed = changed }
end

return HandlerMaskVisibility
