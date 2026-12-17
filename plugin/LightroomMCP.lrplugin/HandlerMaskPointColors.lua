local LrApplication = import 'LrApplication'
local LrDevelopController = import 'LrDevelopController'
local LrTasks = import 'LrTasks'

local DevelopSession = require 'DevelopSession'
local RuntimeSupport = require 'RuntimeSupport'
local ProcessVersionLabel = require 'ProcessVersionLabel'
local MaskPointColors = require 'MaskPointColors'
local MaskSelection = require 'MaskSelection'

local MaskPointColorsHandler = {}

local CHANGE_TIMEOUT_SECONDS = 3
local SELECT_TIMEOUT_SECONDS = 4
local RESELECT_SECONDS = 1
local POLL_SECONDS = 0.1
local UPDATE_ATTEMPTS = 2
local PERSIST_SETTLE_SECONDS = 0.5

local ACTIONS = { "add", "update", "delete", "clear" }
local ACTION_LOOKUP = {}
for _, action in ipairs(ACTIONS) do ACTION_LOOKUP[action] = true end

local function requireSupport(toolName, functionNames)
    MaskSelection.requireControllerFunctions(toolName, functionNames, MaskPointColors.MINIMUM_VERSION_LABEL)
    MaskSelection.requireVersionAtLeast(toolName, MaskPointColors.MINIMUM_MAJOR, MaskPointColors.MINIMUM_MINOR,
        MaskPointColors.MINIMUM_VERSION_LABEL)
end

local function requireIndex(value, action)
    if type(value) ~= "number" or value ~= math.floor(value) or value < 1
        or value > MaskPointColors.MAX_SWATCHES then
        error(string.format("index is required for %s: a whole number from 1 to %d", action,
            MaskPointColors.MAX_SWATCHES))
    end
    return value
end

local function requireRequest(args)
    local action = args.action
    if type(action) ~= "string" or not ACTION_LOOKUP[action] then
        error("action is required: one of " .. table.concat(ACTIONS, ", "))
    end
    local request = { action = action }
    if action == "add" then
        MaskPointColors.requireSwatch(args.swatch, "swatch", true)
        request.swatch = args.swatch
        if args.index ~= nil then error("index is not used by add") end
    elseif action == "update" then
        MaskPointColors.requireSwatch(args.swatch, "swatch", false)
        request.swatch = args.swatch
        request.index = requireIndex(args.index, action)
    elseif action == "delete" then
        request.index = requireIndex(args.index, action)
        if args.swatch ~= nil then error("swatch is not used by delete") end
    else
        if args.index ~= nil or args.swatch ~= nil then error("clear takes no index or swatch") end
    end
    return request
end

local function active(target)
    return target.catalog:getTargetPhoto() == target.photo
        and (not target.maskId or MaskSelection.readSelectedMask() == target.maskId)
end

local function requireActive(target)
    if not active(target) then error("Another photo or mask became active during Point Color editing", 0) end
end

local function readSwatches(target)
    requireActive(target)
    local key = target.maskId and "local_PointColors" or "PointColors"
    local ok, raw = LrTasks.pcall(LrDevelopController.getValue, key)
    if not ok or (raw ~= nil and type(raw) ~= "table") then
        error(string.format("Lightroom could not read %s (%s); needs %s or later",
            key, tostring(raw), MaskPointColors.MINIMUM_VERSION_LABEL), 0)
    end
    return MaskPointColors.normalizeList(raw)
end

local function readSelectedIndex(target)
    local ok, index = LrTasks.pcall(LrDevelopController.getSelectedPointColorSwatchIndex, target.maskId ~= nil)
    if ok and type(index) == "number" then return index end
    return nil
end

local function selectSwatchAndWait(target, index)
    local sinceSelect = RESELECT_SECONDS
    return DevelopSession.waitFor(function()
        requireActive(target)
        if readSelectedIndex(target) == index then return true end
        if sinceSelect >= RESELECT_SECONDS then
            LrTasks.pcall(LrDevelopController.selectPointColorSwatch, index, target.maskId ~= nil)
            sinceSelect = 0
        end
        sinceSelect = sinceSelect + POLL_SECONDS
        return false
    end, SELECT_TIMEOUT_SECONDS)
end

local function callController(target, label, name, ...)
    requireActive(target)
    local called, succeeded, message = LrTasks.pcall(LrDevelopController[name], ...)
    if not called then
        error(string.format("Lightroom rejected %s: %s", label, tostring(succeeded)), 0)
    end
    if succeeded ~= true then
        error(string.format("Lightroom refused %s: %s", label, tostring(message or "no reason given")), 0)
    end
end

local function waitForCount(target, expected)
    return DevelopSession.waitFor(function()
        return #readSwatches(target) == expected
    end, CHANGE_TIMEOUT_SECONDS)
end

local function listHolds(actual, expected)
    if #actual ~= #expected then return false end
    for index = 1, #expected do
        if not MaskPointColors.holds(actual[index], expected[index]) then return false end
    end
    return true
end

local function saved(target, expected)
    -- The controller can echo an update that disappears when leaving Develop.
    requireActive(target)
    LrDevelopController.stopTracking(false)
    if target.maskId then return true end
    return DevelopSession.waitFor(function()
        requireActive(target)
        local stored = target.photo:getDevelopSettings().PointColors
        return listHolds(MaskPointColors.normalizeList(stored), expected)
    end, CHANGE_TIMEOUT_SECONDS)
end

local function confirmPersisted(target, expected, what, rollback)
    local committed = saved(target, expected)
    LrTasks.sleep(PERSIST_SETTLE_SECONDS)
    local actual = readSwatches(target)
    if committed and listHolds(actual, expected) then return actual end
    local message = "Lightroom did not keep " .. what
    if rollback then message = message .. "; " .. rollback(actual) end
    error(message, 0)
end

local function rejectDuplicate(target, swatch, skip)
    for index, existing in ipairs(target.before) do
        if index ~= skip and MaskPointColors.sameSource(existing, swatch) then
            error(string.format("%s already has a swatch with that source color at index %d", target.label, index), 0)
        end
    end
end

local function without(list, index)
    local result = {}
    for i, item in ipairs(list) do
        if i ~= index then table.insert(result, item) end
    end
    return result
end

local function addSwatch(target, request)
    local before = target.before
    if #before >= MaskPointColors.MAX_SWATCHES then
        error(string.format("%s already holds %d Point Color swatches, the most Lightroom allows",
            target.label, MaskPointColors.MAX_SWATCHES))
    end
    rejectDuplicate(target, request.swatch)
    callController(target, "the new Point Color swatch", "addPointColorSwatch", request.swatch, target.maskId ~= nil)
    if not waitForCount(target, #before + 1) then
        error("Lightroom did not add the Point Color swatch to " .. target.label, 0)
    end

    local after = readSwatches(target)
    -- Lightroom can change a submitted value. Only undo a unique insertion.
    local index
    for i = 1, #after do
        if listHolds(without(after, i), before) then
            if index then
                error("Ambiguous Point Color insertion; no swatch was removed", 0)
            end
            index = i
        end
    end
    if not index then error("Point Color list changed unexpectedly; no swatch was removed", 0) end

    local function removeAdded(actual)
        if active(target) and actual[index] and MaskPointColors.sameSource(actual[index], after[index])
            and listHolds(without(actual, index), before) then
            local ok, removed = LrTasks.pcall(LrDevelopController.deletePointColorSwatch, false, index, target.maskId ~= nil)
            if ok and removed and saved(target, before) and DevelopSession.waitFor(function()
                return listHolds(readSwatches(target), before)
            end, CHANGE_TIMEOUT_SECONDS) then return "the new swatch was removed" end
        end
        return "the new swatch could not be removed safely"
    end
    if not MaskPointColors.holds(after[index], request.swatch) then
        error("Lightroom did not keep the Point Color swatch values; " .. removeAdded(after), 0)
    end
    local kept = confirmPersisted(target, after, "the new Point Color swatch", removeAdded)
    return { index = index, changed = true, swatches = kept }
end

local function updateSwatch(target, request)
    local before, index = target.before, request.index
    local original = before[index]
    local merged = MaskPointColors.merge(original, request.swatch)
    if request.swatch.SrcHue or request.swatch.SrcSat or request.swatch.SrcLum then
        rejectDuplicate(target, merged, index)
    end
    if MaskPointColors.holds(original, merged) then
        return { index = index, changed = false, swatches = before }
    end
    if not selectSwatchAndWait(target, index) then
        error(string.format("Could not select Point Color swatch %d on %s", index, target.label), 0)
    end

    local expected = without(before, index)
    table.insert(expected, index, merged)
    local function safeToWrite(actual)
        return active(target) and readSelectedIndex(target) == index
            and actual[index] and listHolds(without(actual, index), without(before, index))
            and (MaskPointColors.sameSource(actual[index], original) or MaskPointColors.sameSource(actual[index], merged))
    end
    local function rollback(actual)
        if safeToWrite(actual) then
            local ok, restored = LrTasks.pcall(LrDevelopController.updateSelectedPointColorSwatch,
                MaskPointColors.copySwatch(original), target.maskId ~= nil)
            if ok and restored and saved(target, before) and DevelopSession.waitFor(function()
                return listHolds(readSwatches(target), before)
            end, CHANGE_TIMEOUT_SECONDS) then return "the original values were restored" end
        end
        return "the original values could not be restored"
    end

    local what = string.format("the update of swatch %d", index)
    for attempt = 1, UPDATE_ATTEMPTS do
        local actual = readSwatches(target)
        if not safeToWrite(actual) or (attempt == 1 and not listHolds(actual, before)) then
            error("Point Color selection or swatches changed before " .. what, 0)
        end
        callController(target, "the Point Color swatch update", "updateSelectedPointColorSwatch",
            MaskPointColors.copySwatch(merged), target.maskId ~= nil)
        if DevelopSession.waitFor(function()
            return listHolds(readSwatches(target), expected)
        end, CHANGE_TIMEOUT_SECONDS) then
            return { index = index, changed = true, swatches = confirmPersisted(target, expected, what, rollback) }
        end
    end
    error("Lightroom did not keep " .. what .. "; " .. rollback(readSwatches(target)), 0)
end

local function deleteSwatches(target, request)
    local before, index = target.before, request.index
    if #before == 0 then return { changed = false, swatches = before } end
    local clear = request.action == "clear"
    local expected = clear and {} or without(before, index)
    callController(target, "the Point Color swatch deletion", "deletePointColorSwatch", clear, index or 1,
        target.maskId ~= nil)
    if not waitForCount(target, #expected) then
        local action = clear and "clear the Point Color swatches" or ("delete swatch " .. index)
        error("Lightroom did not " .. action .. " of " .. target.label, 0)
    end
    local kept = confirmPersisted(target, expected, "the Point Color deletion")
    return { index = index, changed = true, swatches = kept }
end

local EDIT = { add = addSwatch, update = updateSwatch, delete = deleteSwatches, clear = deleteSwatches }

local function edit(target, request)
    target.before = readSwatches(target)
    local count = #target.before
    if request.index and request.index > count then
        error(string.format("No swatch at index %d on %s (the %s has %d)", request.index, target.label,
            target.maskId and "mask" or "photo", count))
    end
    local previous = readSelectedIndex(target)
    local ok, result = LrTasks.pcall(EDIT[request.action], target, request)
    if previous and target.before[previous] and active(target) then
        -- Nearby sources can compare equal. Track the slot across known edits.
        LrTasks.pcall(function()
            local current = readSwatches(target)
            local index = previous
            if ok and request.action == "add" and result.index <= previous then
                index = previous + 1
            elseif ok and request.action == "delete" then
                if request.index == previous then return end
                if request.index < previous then index = previous - 1 end
            end
            local expected = ok and result.swatches or target.before
            if #current == #expected and current[index] and MaskPointColors.sameSource(current[index], expected[index]) then
                selectSwatchAndWait(target, index)
            end
        end)
    end
    if not ok then error(result, 0) end
    result.success = true
    result.photo_id = target.photoId
    result.mask_id = target.maskId
    result.action = request.action
    result.swatches = MaskPointColors.indexed(result.swatches)
    return result
end

function MaskPointColorsHandler.editMaskPointColors(args)
    local photoId, maskId = MaskSelection.requireTarget(args)
    local request = requireRequest(args)
    requireSupport("edit_mask_point_colors", RuntimeSupport.pointColor)
    local catalog, photo = MaskSelection.resolvePhotoForWrite(photoId)
    return DevelopSession.withPhoto("edit_mask_point_colors", catalog, photo, function()
        return MaskSelection.withMaskSelected(photoId, maskId, function()
            return edit({ catalog = catalog, photo = photo, photoId = photoId, maskId = maskId,
                label = "mask " .. maskId }, request)
        end)
    end)
end

function MaskPointColorsHandler.readSelected(_, maskId)
    local catalog = LrApplication.activeCatalog()
    local selected = { catalog = catalog, photo = catalog:getTargetPhoto(), maskId = maskId }
    return { swatches = MaskPointColors.indexed(readSwatches(selected)) }
end

local function global(args, request)
    local name = request and "edit_point_colors" or "get_point_colors"
    local photoId = MaskSelection.requirePhotoId(args.photo_id)
    local version = LrApplication.versionTable and LrApplication.versionTable() or {}
    local support = RuntimeSupport.globalPointColor(version, LrDevelopController)
    if not support.available then
        local detail = support.call and (": missing " .. support.call) or ""
        error(name .. " needs " .. MaskPointColors.MINIMUM_VERSION_LABEL .. " or later" .. detail)
    end
    local resolve = request and MaskSelection.resolvePhotoForWrite or MaskSelection.resolvePhoto
    local catalog, photo = resolve(photoId)
    local settings
    catalog:withReadAccessDo(function() settings = photo:getDevelopSettings() end)
    local stored = tonumber(settings and settings.ProcessVersion)
    -- Avoid materializing defaults on legacy photos by opening Develop.
    if stored == 5 or stored == 5.7 then error("Point Color needs Process Version 3 or later") end
    return DevelopSession.withPhoto(name, catalog, photo, function()
        local process = ProcessVersionLabel.canonical(LrDevelopController.getProcessVersion())
        if not process or process == "Version 1" or process == "Version 2" then
            error("Point Color needs Process Version 3 or later")
        end
        local target = { catalog = catalog, photo = photo, photoId = photoId, label = "photo " .. photoId }
        if request then return edit(target, request) end
        return { success = true, photo_id = photoId, swatches = MaskPointColors.indexed(readSwatches(target)) }
    end)
end

function MaskPointColorsHandler.getPointColors(args)
    return global(args)
end

function MaskPointColorsHandler.editPointColors(args)
    return global(args, requireRequest(args))
end

return MaskPointColorsHandler
