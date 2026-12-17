local AIMaskData = {}

AIMaskData.KIND = "Mask/Image"
AIMaskData.COMPUTED_KEYS = { "MaskDigest", "InputDigest", "LocalInputDigest" }
AIMaskData.COMPUTATION_MARKER_KEY = "MaskDigest"

local function scanAIComponents(masks, scan, depth)
    for _, mask in ipairs(type(masks) == "table" and masks or {}) do
        if type(mask) == "table" and mask.What == AIMaskData.KIND then
            scan.count = scan.count + 1
            local digest = mask[AIMaskData.COMPUTATION_MARKER_KEY]
            if mask.ErrorReason ~= nil and mask.ErrorReason ~= 0 then
                scan.failed = true
            elseif type(digest) ~= "string" or digest == "" then
                scan.pending = true
            end
        elseif type(mask) == "table" and mask.What == "Mask/Aggregate" and depth < 8 then
            scanAIComponents(mask.Masks, scan, depth + 1)
        end
    end
end

function AIMaskData.scan(settings)
    local scan = { count = 0, pending = false, failed = false }
    local groups = type(settings) == "table" and settings.MaskGroupBasedCorrections
    for _, group in ipairs(type(groups) == "table" and groups or {}) do
        if type(group) == "table" then scanAIComponents(group.CorrectionMasks, scan, 0) end
    end
    return scan
end

function AIMaskData.containsAIMasks(settings)
    return AIMaskData.scan(settings).count > 0
end

local function shallowCopy(source)
    local copy = {}
    for key, value in pairs(source) do
        copy[key] = value
    end
    return copy
end

local function stripComponents(masks, depth)
    local result = {}
    for i, mask in ipairs(masks) do
        local copy = mask
        if type(mask) == "table" and mask.What == AIMaskData.KIND then
            copy = shallowCopy(mask)
            for _, key in ipairs(AIMaskData.COMPUTED_KEYS) do copy[key] = nil end
        elseif type(mask) == "table" and mask.What == "Mask/Aggregate"
            and type(mask.Masks) == "table" and depth < 8 then
            copy = shallowCopy(mask)
            copy.Masks = stripComponents(mask.Masks, depth + 1)
        end
        result[i] = copy
    end
    return result
end

function AIMaskData.withoutComputedData(settings)
    if not AIMaskData.containsAIMasks(settings) then
        return settings
    end
    local stripped = shallowCopy(settings)
    stripped.MaskGroupBasedCorrections = {}
    for groupIndex, correction in ipairs(settings.MaskGroupBasedCorrections) do
        local strippedCorrection = correction
        if type(correction) == "table" then
            strippedCorrection = shallowCopy(correction)
        end
        if type(correction) == "table" and type(correction.CorrectionMasks) == "table" then
            strippedCorrection.CorrectionMasks = stripComponents(correction.CorrectionMasks, 0)
        end
        stripped.MaskGroupBasedCorrections[groupIndex] = strippedCorrection
    end
    return stripped
end

function AIMaskData.correctionIsComputed(correction)
    local components = type(correction) == "table" and correction.CorrectionMasks
    if type(components) ~= "table" then return false end
    local sawAIMask = false
    for _, component in ipairs(components) do
        if type(component) == "table" and component.What == AIMaskData.KIND then
            sawAIMask = true
            if component[AIMaskData.COMPUTATION_MARKER_KEY] == nil then return false end
        end
    end
    return sawAIMask
end

return AIMaskData
