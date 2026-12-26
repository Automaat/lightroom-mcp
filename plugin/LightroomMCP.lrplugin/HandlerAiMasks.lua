local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local AiMaskParts = require 'AiMaskParts'
local DevelopSession = require 'DevelopSession'
local GuardedMaskWrite = require 'GuardedMaskWrite'
local Log = require 'Log'
local PhotoLookup = require 'PhotoLookup'

local AiMaskHandler = {}

local COMPUTE_TIMEOUT_SECONDS = 120
local COMPUTE_POLL_SECONDS = 0.5
local UPDATE_AI_MINIMUM_VERSION = "Lightroom Classic 13.3"

local function requirePhotoId(value)
    if type(value) == "number" then return tostring(value) end
    if type(value) ~= "string" or value == "" then
        error("photo_id is required")
    end
    return value
end

local function requireUpdateAiApi(toolName, photo)
    if type(photo.updateAISettings) ~= "function" then
        error(toolName .. " needs " .. UPDATE_AI_MINIMUM_VERSION .. " or later")
    end
end

local function newestEntries(entries, keepCount)
    local fresh = {}
    for index = keepCount + 1, #entries do fresh[#fresh + 1] = entries[index] end
    return fresh
end

local function stateOf(component)
    if type(component) ~= "table" then return "pending" end
    if type(component.ErrorReason) == "number" and component.ErrorReason ~= 0 then return "failed" end
    if type(component.MaskDigest) == "string" and component.MaskDigest ~= "" then return "computed" end
    return "pending"
end

-- Lightroom may reorder components. Match every part before accepting or removing the mask.
local function combinedParts(entry, request, parentId)
    if not parentId or not entry or entry.CorrectionID ~= parentId then return nil end
    local masks = entry.CorrectionMasks
    if type(masks) ~= "table" or #masks ~= #request.specs then return nil end
    local byCategory, ordered = {}, {}
    for _, mask in ipairs(masks) do
        if type(mask) ~= "table" or mask.What ~= "Mask/Image" or mask.MaskSubType ~= AiMaskParts.PEOPLE_SUBTYPE
            or not mask.MaskSubCategoryID or mask.MaskBlendMode ~= 0 or mask.MaskInverted
            or mask.MaskActive == false then return nil end
        byCategory[mask.MaskSubCategoryID] = mask
    end
    for index, spec in ipairs(request.specs) do
        local mask = byCategory[spec.category]
        if not mask then return nil end
        ordered[index] = mask
    end
    return ordered
end

-- Return nil until all parts settle, then a comma-separated list of failed parts.
local function settledFailures(fresh, request, parentId)
    local parts
    if request.combine then
        if #fresh ~= 1 then return nil end
        parts = combinedParts(fresh[1], request, parentId)
        if not parts then return nil end
    elseif #fresh ~= #request.specs then
        return nil
    end
    local failed = {}
    for index, spec in ipairs(request.specs) do
        local masks = parts or fresh[index].CorrectionMasks
        if type(masks) ~= "table" then return nil end
        local state = stateOf(masks[parts and index or 1])
        if state == "pending" then return nil end
        if state == "failed" then failed[#failed + 1] = spec.name end
    end
    return table.concat(failed, ", ")
end

-- Lightroom assigns the CorrectionID of a written AI correction only while computing it.
local function waitForCompute(catalog, photo, keepCount, request, parentId)
    local waited = 0
    while true do
        local fresh = newestEntries(GuardedMaskWrite.readEntries(catalog, photo), keepCount)
        if request.combine and parentId == nil and #fresh == 1 then parentId = fresh[1].CorrectionID end
        local failed = settledFailures(fresh, request, parentId)
        if failed or waited >= COMPUTE_TIMEOUT_SECONDS then return fresh, failed, parentId end
        LrTasks.sleep(COMPUTE_POLL_SECONDS)
        waited = waited + COMPUTE_POLL_SECONDS
    end
end

local function removeNewEntries(catalog, photo, keepCount, request, parentId)
    return GuardedMaskWrite.apply(catalog, photo, {
        operation = request.operation,
        description = "Remove AI masks",
        build = function(entries)
            if request and request.combine then
                local failed = settledFailures(newestEntries(entries, keepCount), request, parentId)
                if not failed or failed == "" then error("The mask changed before cleanup") end
            end
            for index = #entries, keepCount + 1, -1 do entries[index] = nil end
            return entries
        end,
    })
end

local function failAndRemove(catalog, photo, keepCount, reason, request, parentId)
    local removed, removeError = LrTasks.pcall(removeNewEntries, catalog, photo, keepCount, request, parentId)
    if not removed then
        reason = reason .. "; the new masks could not be removed, check the photo's masks in Develop: "
            .. tostring(removeError)
    end
    error(reason, 0)
end

local function missingMessage(request, photoId, missing)
    if request.kind == "people" then
        return string.format("Lightroom found no %s on any person in photo %s; no mask was left on the photo",
            missing, photoId)
    end
    return string.format("Lightroom found no %s in photo %s; no mask was left on the photo", missing, photoId)
end

local function appendEntries(entries, request)
    if request.combine then
        entries[#entries + 1] = AiMaskParts.combinedEntry(request)
        return entries
    end
    for _, spec in ipairs(request.specs) do
        entries[#entries + 1] = AiMaskParts.newEntry(spec, request)
    end
    return entries
end

local function resultFor(photoId, request, fresh)
    local masks = {}
    for index, entry in ipairs(fresh) do
        local mask = { mask_id = entry.CorrectionID ~= nil and tostring(entry.CorrectionID) or nil }
        if request.combine then
            mask.parts = {}
            for i, spec in ipairs(request.specs) do mask.parts[i] = spec.name end
        else
            mask[request.kind == "people" and "part" or "category"] = request.specs[index].name
        end
        masks[index] = mask
    end
    local result = {
        success = true,
        photo_id = photoId,
        type = request.kind,
        mask_id = masks[1].mask_id,
        masks = masks,
    }
    return result
end

local function createAiMasks(toolName, args, request)
    local photoId = requirePhotoId(args.photo_id)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.resolveOneForWrite(catalog, photoId)
    if not photo then
        error("Photo not found: " .. photoId)
    end
    requireUpdateAiApi(toolName, photo)

    local fresh = DevelopSession.run(toolName, catalog, false, function()
        local written = GuardedMaskWrite.apply(catalog, photo, {
            operation = request.operation,
            description = "Create AI masks",
            build = function(entries) return appendEntries(entries, request) end,
        })

        local keepCount = #written.previous
        local expectedCount = request.combine and 1 or #request.specs
        local parentId = request.combine and written.entries[keepCount + 1].CorrectionID or nil
        local updated, updateError = LrTasks.pcall(function()
            catalog:withWriteAccessDo("Compute AI masks", function() photo:updateAISettings() end)
        end)
        if not updated then
            if request.combine then
                error("AI update failed. Check the combined mask in Develop before retrying: " .. tostring(updateError), 0)
            end
            failAndRemove(catalog, photo, keepCount,
                "Lightroom could not compute the masks: " .. tostring(updateError), request)
        end

        local computed, failed
        computed, failed, parentId = waitForCompute(catalog, photo, keepCount, request, parentId)
        if not failed and request.combine then
            error("Could not verify every combined People part. The mask may still be computing. "
                .. "Check the photo in Develop before retrying.", 0)
        end
        if not failed and #computed == expectedCount then
            error(string.format("Lightroom has not finished computing the %s mask after %d seconds, so it"
                .. " was left on photo %s untouched; writing to a photo while Lightroom still computes can"
                .. " freeze Lightroom. Check the photo's masks in Develop before retrying.",
                request.kind, COMPUTE_TIMEOUT_SECONDS, photoId), 0)
        end
        if #computed ~= expectedCount then
            failAndRemove(catalog, photo, keepCount, string.format(
                "Lightroom kept %d of the %d requested masks on photo %s", #computed, expectedCount, photoId), request)
        end
        if failed ~= "" then
            failAndRemove(catalog, photo, keepCount, missingMessage(request, photoId, failed), request, parentId)
        end
        return computed
    end)

    local result = resultFor(photoId, request, fresh)
    Log.info(string.format("Created %d %s mask(s) on photo %s", #fresh, request.kind, photoId))
    return result
end

function AiMaskHandler.createMask(args)
    local request
    if args.type == "people" then
        request = AiMaskParts.parsePeople(args)
        request.operation = "people"
    elseif args.type == "landscape" then
        request = AiMaskParts.parseLandscape(args)
        if #request.specs == 1 and request.specs[1].name == "sky" then request.operation = "landscape_sky" end
    else
        error("type must be people or landscape")
    end
    return createAiMasks("create_mask", args, request)
end

return AiMaskHandler
