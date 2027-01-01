local LrApplication = import 'LrApplication'
local LrDate = import 'LrDate'
local LrDevelopController = import 'LrDevelopController'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrStringUtils = import 'LrStringUtils'
local LrTasks = import 'LrTasks'

local AIMaskData = require 'AIMaskData'
local CatalogWrite = require 'CatalogWrite'
local BatchReceipt = require 'BatchReceipt'
local PhotoLookup = require 'PhotoLookup'
local DevelopSession = require 'DevelopSession'
local Revision = require 'DevelopRevision'
local RuntimeSupport = require 'RuntimeSupport'
local GuardedMaskWrite = require 'GuardedMaskWrite'
local ImageFrame = require 'ImageFrame'
local Log = require 'Log'
local JSON = require 'JSON'

local DevelopHandler = {}

local MAX_BULK_PHOTO_IDS = 1000
local MAX_SETTINGS_BATCH_ITEMS = 100
local MAX_POINT_CURVE_VALUES = 64

local POINT_CURVE_SETTING_KEYS = {
    "ToneCurvePV2012",
    "ToneCurvePV2012Red",
    "ToneCurvePV2012Green",
    "ToneCurvePV2012Blue",
}

local ALLOWED_DEVELOP_SETTING_KEYS = {
    "WhiteBalance",
    "Temperature",
    "Tint",
    "IncrementalTemperature",
    "IncrementalTint",
    "Exposure2012",
    "Contrast2012",
    "Highlights2012",
    "Shadows2012",
    "Whites2012",
    "Blacks2012",
    "Texture",
    "Clarity2012",
    "Dehaze",
    "Vibrance",
    "Saturation",
    "SaturationAdjustmentRed",
    "SaturationAdjustmentOrange",
    "SaturationAdjustmentYellow",
    "SaturationAdjustmentGreen",
    "SaturationAdjustmentAqua",
    "SaturationAdjustmentBlue",
    "SaturationAdjustmentPurple",
    "SaturationAdjustmentMagenta",
    "HueAdjustmentRed",
    "HueAdjustmentOrange",
    "HueAdjustmentYellow",
    "HueAdjustmentGreen",
    "HueAdjustmentAqua",
    "HueAdjustmentBlue",
    "HueAdjustmentPurple",
    "HueAdjustmentMagenta",
    "LuminanceAdjustmentRed",
    "LuminanceAdjustmentOrange",
    "LuminanceAdjustmentYellow",
    "LuminanceAdjustmentGreen",
    "LuminanceAdjustmentAqua",
    "LuminanceAdjustmentBlue",
    "LuminanceAdjustmentPurple",
    "LuminanceAdjustmentMagenta",
    "ParametricShadows",
    "ParametricDarks",
    "ParametricLights",
    "ParametricHighlights",
    "ParametricShadowSplit",
    "ParametricMidtoneSplit",
    "ParametricHighlightSplit",
    "ToneCurvePV2012",
    "ToneCurvePV2012Red",
    "ToneCurvePV2012Green",
    "ToneCurvePV2012Blue",
    "ToneCurveName2012",
    "ConvertToGrayscale",
    "Sharpness",
    "SharpenRadius",
    "SharpenDetail",
    "SharpenEdgeMasking",
    "LuminanceSmoothing",
    "LuminanceNoiseReductionDetail",
    "LuminanceNoiseReductionContrast",
    "ColorNoiseReduction",
    "ColorNoiseReductionDetail",
    "ColorNoiseReductionSmoothness",
    "LensProfileEnable",
    "LensManualDistortionAmount",
    "PerspectiveVertical",
    "PerspectiveHorizontal",
    "PerspectiveRotate",
    "PerspectiveScale",
    "PerspectiveAspect",
    "PerspectiveUpright",
    "PostCropVignetteAmount",
    "PostCropVignetteMidpoint",
    "PostCropVignetteRoundness",
    "PostCropVignetteFeather",
    "PostCropVignetteStyle",
    "GrainAmount",
    "GrainSize",
    "GrainFrequency",
    "CropTop",
    "CropLeft",
    "CropBottom",
    "CropRight",
    "CropAngle",
    "CameraProfile",
    "LensProfileSetup",
    "AutoLateralCA",
    "PerspectiveX",
    "PerspectiveY",
    "DefringePurpleAmount",
    "DefringePurpleHueLo",
    "DefringePurpleHueHi",
    "DefringeGreenAmount",
    "DefringeGreenHueLo",
    "DefringeGreenHueHi",
    "ColorGradeBlending",
    "ColorGradeGlobalHue",
    "ColorGradeGlobalSat",
    "ColorGradeGlobalLum",
    "ColorGradeShadowLum",
    "ColorGradeMidtoneHue",
    "ColorGradeMidtoneSat",
    "ColorGradeMidtoneLum",
    "ColorGradeHighlightLum",
    "SplitToningShadowHue",
    "SplitToningShadowSaturation",
    "SplitToningHighlightHue",
    "SplitToningHighlightSaturation",
    "SplitToningBalance",
    "CurveRefineSaturation",
    "OverrideLookVignette",
    "AllowFilters",
}

local ALLOWED_DEVELOP_SETTING_LOOKUP = {}
for _, key in ipairs(ALLOWED_DEVELOP_SETTING_KEYS) do
    ALLOWED_DEVELOP_SETTING_LOOKUP[key] = true
end

local POINT_CURVE_SETTING_LOOKUP = {}
for _, key in ipairs(POINT_CURVE_SETTING_KEYS) do
    POINT_CURVE_SETTING_LOOKUP[key] = true
end

local DEVELOP_SETTING_STRINGS = {
    WhiteBalance = {
        ["As Shot"] = true, Auto = true, Daylight = true, Cloudy = true, Shade = true,
        Tungsten = true, Fluorescent = true, Flash = true, Custom = true,
    },
    ToneCurveName2012 = true,
    CameraProfile = true,
    LensProfileSetup = { LensDefaults = true, Auto = true, Custom = true },
}

local DEVELOP_SETTING_BOOLEANS = { ConvertToGrayscale = true, OverrideLookVignette = true }
local DEVELOP_SETTING_FLAGS = { LensProfileEnable = true, AutoLateralCA = true, AllowFilters = true }

local DEVELOP_SETTING_RANGES = {}
local function addRange(low, high, keys)
    for key in keys:gmatch("%S+") do DEVELOP_SETTING_RANGES[key] = { low, high } end
end
addRange(-100, 50000, "Temperature")
addRange(-150, 150, "Tint")
addRange(-100, 100, "IncrementalTemperature IncrementalTint")
addRange(-5, 5, "Exposure2012")
addRange(-100, 100, [[
    Contrast2012 Highlights2012 Shadows2012 Whites2012 Blacks2012 Texture Clarity2012 Dehaze Vibrance Saturation
    SaturationAdjustmentRed SaturationAdjustmentOrange SaturationAdjustmentYellow SaturationAdjustmentGreen
    SaturationAdjustmentAqua SaturationAdjustmentBlue SaturationAdjustmentPurple SaturationAdjustmentMagenta
    HueAdjustmentRed HueAdjustmentOrange HueAdjustmentYellow HueAdjustmentGreen
    HueAdjustmentAqua HueAdjustmentBlue HueAdjustmentPurple HueAdjustmentMagenta
    LuminanceAdjustmentRed LuminanceAdjustmentOrange LuminanceAdjustmentYellow LuminanceAdjustmentGreen
    LuminanceAdjustmentAqua LuminanceAdjustmentBlue LuminanceAdjustmentPurple LuminanceAdjustmentMagenta
    ParametricShadows ParametricDarks ParametricLights ParametricHighlights
    LensManualDistortionAmount PerspectiveVertical PerspectiveHorizontal PerspectiveAspect
    PostCropVignetteAmount PostCropVignetteRoundness
]])
addRange(0, 100, [[
    ParametricShadowSplit ParametricMidtoneSplit ParametricHighlightSplit
    SharpenDetail SharpenEdgeMasking LuminanceSmoothing LuminanceNoiseReductionDetail
    LuminanceNoiseReductionContrast ColorNoiseReduction ColorNoiseReductionDetail ColorNoiseReductionSmoothness
    PostCropVignetteMidpoint PostCropVignetteFeather GrainAmount GrainSize GrainFrequency
]])
addRange(0, 150, "Sharpness")
addRange(0.5, 3, "SharpenRadius")
addRange(-10, 10, "PerspectiveRotate")
addRange(50, 150, "PerspectiveScale")
addRange(0, 5, "PerspectiveUpright")
addRange(1, 3, "PostCropVignetteStyle")
addRange(0, 1, "CropTop CropLeft CropBottom CropRight")
addRange(-45, 45, "CropAngle")
-- Ranges are the Lightroom slider ranges. Lightroom ignores an out-of-range or inverted value without an error.
addRange(-100, 100, "PerspectiveX PerspectiveY ColorGradeGlobalLum ColorGradeShadowLum ColorGradeMidtoneLum ColorGradeHighlightLum SplitToningBalance")
addRange(0, 20, "DefringePurpleAmount DefringeGreenAmount")
addRange(0, 100, [[
    DefringePurpleHueLo DefringePurpleHueHi DefringeGreenHueLo DefringeGreenHueHi ColorGradeBlending
    ColorGradeGlobalSat ColorGradeMidtoneSat CurveRefineSaturation
    SplitToningShadowSaturation SplitToningHighlightSaturation
]])
-- The photo-wide shadow and highlight wheels are SplitToning*; ColorGradeShadow/HighlightHue and Sat
-- exist only as local mask settings.
addRange(0, 360, "ColorGradeGlobalHue ColorGradeMidtoneHue SplitToningShadowHue SplitToningHighlightHue")

local function requireString(value, name)
    if type(value) ~= "string" or value == "" then
        error(name .. " is required")
    end
end

-- Photo ids leave the catalog as numbers (localIdentifier), so a caller feeding
-- search/selection output back in sends numbers. PhotoLookup normalizes with
-- tostring; only these validators used to reject them, which surfaced as a
-- misleading "photo_id is required".
local function requirePhotoId(value, name)
    if type(value) == "number" then
        return tostring(value)
    end
    requireString(value, name)
    return value
end

local function requireStringArray(value, name, maxItems)
    if type(value) ~= "table" then
        error(name .. " is required")
    end

    local count = 0
    for key, item in pairs(value) do
        if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
            error(name .. " must be an array")
        end
        if type(item) ~= "string" or item == "" then
            error(name .. "[" .. tostring(key) .. "] must be a non-empty string")
        end
        count = count + 1
    end

    if count == 0 then
        error(name .. " is required")
    end
    if count ~= #value then
        error(name .. " must be an array")
    end
    if maxItems and count > maxItems then
        error(name .. " must contain at most " .. tostring(maxItems) .. " items")
    end
end

local function requirePhotoIdArray(value, name, maxItems)
    if type(value) ~= "table" then
        error(name .. " is required")
    end

    local normalized = {}
    local count = 0
    local maxIndex = 0
    for key, item in pairs(value) do
        if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
            error(name .. " must be an array")
        end
        if type(item) == "number" then
            normalized[key] = tostring(item)
        elseif type(item) == "string" and item ~= "" then
            normalized[key] = item
        else
            error(name .. "[" .. tostring(key) .. "] must be a photo id or file path")
        end
        count = count + 1
        if key > maxIndex then maxIndex = key end
    end

    if count == 0 then
        error(name .. " is required")
    end
    if count ~= maxIndex then
        error(name .. " must be an array")
    end
    if maxItems and count > maxItems then
        error(name .. " must contain at most " .. tostring(maxItems) .. " items")
    end

    return normalized
end

local function requireAllowedDevelopSettingKey(key)
    if not ALLOWED_DEVELOP_SETTING_LOOKUP[key] then
        error("Unsupported develop setting key: " .. tostring(key))
    end
end

local function requirePointCurve(value, name)
    if type(value) ~= "table" then
        error(name .. " must be an array of input/output number pairs")
    end

    local count = 0
    for index, item in pairs(value) do
        if type(index) ~= "number" or index < 1 or index ~= math.floor(index) then
            error(name .. " must be an array")
        end
        if type(item) ~= "number" or item < 0 or item > 255 or item ~= math.floor(item) then
            error(name .. "[" .. tostring(index) .. "] must be an integer from 0 to 255")
        end
        count = count + 1
    end

    if count ~= #value then
        error(name .. " must be an array")
    end
    if count < 4 or count > MAX_POINT_CURVE_VALUES or count % 2 ~= 0 then
        error(name .. " must contain 2 to 32 input/output pairs")
    end
    if value[1] ~= 0 or value[count - 1] ~= 255 then
        error(name .. " must start at input 0 and end at input 255")
    end

    local previousInput = nil
    for index = 1, count, 2 do
        local input = value[index]
        if previousInput ~= nil and input <= previousInput then
            error(name .. " input values must be strictly increasing")
        end
        previousInput = input
    end
end

local function requireDevelopSettingValue(key, value)
    if POINT_CURVE_SETTING_LOOKUP[key] then
        requirePointCurve(value, key)
        return
    end

    local allowedStrings = DEVELOP_SETTING_STRINGS[key]
    if allowedStrings then
        if type(value) ~= "string" or (allowedStrings ~= true and not allowedStrings[value]) then
            error("Invalid value for develop setting " .. key .. ": " .. tostring(value))
        end
        return
    end
    if DEVELOP_SETTING_BOOLEANS[key] then
        if type(value) ~= "boolean" then
            error("Develop setting " .. key .. " must be true or false")
        end
        return
    end
    if DEVELOP_SETTING_FLAGS[key] then
        if value ~= 0 and value ~= 1 then
            error("Develop setting " .. key .. " must be 0 or 1")
        end
        return
    end
    local range = DEVELOP_SETTING_RANGES[key]
    if type(value) ~= "number" or value ~= value or value < range[1] or value > range[2] then
        error(string.format("Develop setting %s must be a number from %s to %s, got %s",
            key, tostring(range[1]), tostring(range[2]), tostring(value)))
    end
end

local function requireOrdered(settings, lowKey, highKey)
    local low, high = settings[lowKey], settings[highKey]
    if low and high and low >= high then
        error(string.format("%s must be less than %s", lowKey, highKey))
    end
end

local function requireCapturedSettingValue(key, value)
    local valueType = type(value)
    if valueType == "number" or valueType == "string" or valueType == "boolean" then
        return
    end
    if POINT_CURVE_SETTING_LOOKUP[key] and valueType == "table" then
        local count = 0
        for index, item in pairs(value) do
            if type(index) ~= "number" or index < 1 or index ~= math.floor(index) then
                error("Develop setting " .. tostring(key) .. " is not a capturable array")
            end
            if type(item) ~= "number" then
                error("Develop setting " .. tostring(key) .. " must contain only numbers")
            end
            count = count + 1
        end
        if count ~= #value or count % 2 ~= 0 or count < 4 or count > MAX_POINT_CURVE_VALUES then
            error("Develop setting " .. tostring(key) .. " is not a capturable point curve")
        end
        return
    end
    error("Unsupported value for develop setting key: " .. tostring(key))
end

local function requireDevelopSettingsObject(settings, name)
    name = name or "settings"
    if type(settings) ~= "table" then
        error(name .. " is required")
    end

    local count = 0
    for key, value in pairs(settings) do
        if type(key) ~= "string" then
            error(name .. " keys must be strings")
        end
        requireAllowedDevelopSettingKey(key)
        requireDevelopSettingValue(key, value)
        count = count + 1
    end

    if count == 0 then
        error(name .. " is required")
    end
    requireOrdered(settings, "CropLeft", "CropRight")
    requireOrdered(settings, "CropTop", "CropBottom")
    requireOrdered(settings, "DefringePurpleHueLo", "DefringePurpleHueHi")
    requireOrdered(settings, "DefringeGreenHueLo", "DefringeGreenHueHi")
end

-- Lightroom resets the incremental keys to 0 on an "As Shot" non-raw photo
-- unless WhiteBalance changes with them, as moving the slider does.
local function withIncrementalWhiteBalance(settings)
    if settings.WhiteBalance ~= nil then return settings end
    local temperature, tint = settings.IncrementalTemperature, settings.IncrementalTint
    if (temperature == nil or temperature == 0) and (tint == nil or tint == 0) then return settings end
    local result = {}
    for key, value in pairs(settings) do result[key] = value end
    result.WhiteBalance = "Custom"
    return result
end

function DevelopHandler.validatedSettings(settings)
    requireDevelopSettingsObject(settings)
    return withIncrementalWhiteBalance(settings)
end

local function requireDevelopSettingWhitelist(settings)
    if settings == nil then
        return
    end

    requireStringArray(settings, "settings", #ALLOWED_DEVELOP_SETTING_KEYS)
    for _, key in ipairs(settings) do
        requireAllowedDevelopSettingKey(key)
    end
end

local function callPresetMethod(preset, methodName)
    local method = preset and preset[methodName]
    if type(method) ~= "function" then
        return nil
    end
    local ok, value = pcall(method, preset)
    if not ok then
        return nil
    end
    return value
end

local function presetEntry(preset, folder, scope)
    return {
        preset = preset,
        name = callPresetMethod(preset, "getName"),
        folder = folder,
        scope = scope,
        uuid = callPresetMethod(preset, "getUuid"),
        file = callPresetMethod(preset, "getFile"),
    }
end

local function allDevelopPresetEntries()
    local entries = {}
    for _, folder in ipairs(LrApplication.developPresetFolders()) do
        for _, preset in ipairs(folder:getDevelopPresets()) do
            table.insert(entries, presetEntry(preset, folder:getName(), "lightroom"))
        end
    end

    if _PLUGIN and type(LrApplication.getDevelopPresetsForPlugin) == "function" then
        local pluginPresets = LrApplication.getDevelopPresetsForPlugin(_PLUGIN) or {}
        for _, preset in ipairs(pluginPresets) do
            table.insert(entries, presetEntry(preset, "Plugin Develop Presets", "plugin"))
        end
    end

    return entries
end

local function presetSummary(entry)
    return {
        name = entry.name,
        folder = entry.folder,
        scope = entry.scope,
        uuid = entry.uuid,
        file = entry.file,
    }
end

local function requirePresetSelector(args)
    if type(args) ~= "table" then
        error("preset selector is required")
    end
    local hasName = type(args.preset_name) == "string" and args.preset_name ~= ""
    local hasUuid = type(args.preset_uuid) == "string" and args.preset_uuid ~= ""
    if not hasName and not hasUuid then
        error("preset_name or preset_uuid is required")
    end
    if args.preset_folder ~= nil then requireString(args.preset_folder, "preset_folder") end
    if args.preset_scope ~= nil and args.preset_scope ~= "lightroom" and args.preset_scope ~= "plugin" then
        error("preset_scope must be lightroom or plugin")
    end
end

local function sharesOneUuid(matches)
    local uuid = matches[1].uuid
    if uuid == nil then
        return false
    end
    for index = 2, #matches do
        if matches[index].uuid ~= uuid then
            return false
        end
    end
    return true
end

local function findPreset(args)
    requirePresetSelector(args)
    local matches = {}
    for _, entry in ipairs(allDevelopPresetEntries()) do
        local uuidMatches = args.preset_uuid == nil or entry.uuid == args.preset_uuid
        local nameMatches = args.preset_name == nil or entry.name == args.preset_name
        local folderMatches = args.preset_folder == nil or entry.folder == args.preset_folder
        local scopeMatches = args.preset_scope == nil or entry.scope == args.preset_scope
        if uuidMatches and nameMatches and folderMatches and scopeMatches then
            table.insert(matches, entry)
        end
    end
    if #matches == 0 then
        error("Preset not found")
    end
    -- Lightroom can expose the same preset more than once (for example, as a
    -- favourite and in its original group). Those aliases share one UUID, so
    -- a UUID selector is still exact even when the flattened folder list has
    -- multiple entries for it.
    if #matches > 1 and args.preset_uuid == nil and not sharesOneUuid(matches) then
        error("Preset selector is ambiguous; provide preset_uuid or preset_folder")
    end
    return matches[1]
end

local function cloneSerializable(value, depth, seen)
    local valueType = type(value)
    if valueType == "number" or valueType == "string" or valueType == "boolean" then
        return value, true
    end
    if valueType ~= "table" or depth >= 6 or seen[value] then
        return nil, false
    end

    seen[value] = true
    local out = {}
    local count = 0
    for key, item in pairs(value) do
        if type(key) ~= "string" and type(key) ~= "number" then
            seen[value] = nil
            return nil, false
        end
        count = count + 1
        if count > 2000 then
            seen[value] = nil
            return nil, false
        end
        local cloned, supported = cloneSerializable(item, depth + 1, seen)
        if not supported then
            seen[value] = nil
            return nil, false
        end
        out[key] = cloned
    end
    seen[value] = nil
    return out, true
end

local function normalizedPresetSettings(preset)
    local settings = callPresetMethod(preset, "getSetting")
    if type(settings) ~= "table" then
        error("Preset settings are unavailable")
    end
    local normalized, supported = cloneSerializable(settings, 0, {})
    if not supported then
        error("Preset settings contain unsupported nested values")
    end
    return normalized
end

-- Lightroom mints a fresh CorrectionID/MaskID on every getSetting() call, so
-- they identify a read rather than the preset. Comparing them made every
-- masked preset (all the Adaptive/AI ones) differ from itself.
local VOLATILE_SETTING_KEYS = {
    CorrectionID = true,
    MaskID = true,
}

local function withoutVolatileIds(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do
        if not VOLATILE_SETTING_KEYS[key] then
            out[key] = withoutVolatileIds(item)
        end
    end
    return out
end

local function deepEqual(left, right)
    if type(left) ~= type(right) then return false end
    if type(left) ~= "table" then return left == right end
    for key, value in pairs(left) do
        if not deepEqual(value, right[key]) then return false end
    end
    for key, _ in pairs(right) do
        if left[key] == nil then return false end
    end
    return true
end

local function sortedSettingKeys(settings)
    local keys = {}
    for key, _ in pairs(settings) do table.insert(keys, key) end
    table.sort(keys)
    return keys
end

function DevelopHandler.listDevelopPresets(args)
    local limit = math.max(0, math.floor(tonumber(args.limit) or 100))
    local offset = math.max(0, math.floor(tonumber(args.offset) or 0))
    if args.query ~= nil then requireString(args.query, "query") end
    if args.folder ~= nil then requireString(args.folder, "folder") end
    local query = args.query and LrStringUtils.lower(args.query)
    local out = {}
    local count = 0
    for _, entry in ipairs(allDevelopPresetEntries()) do
        if (not args.folder or entry.folder == args.folder)
            and (not query or LrStringUtils.lower(entry.name or ""):find(query, 1, true)) then
            count = count + 1
            if count > offset and #out < limit then
                table.insert(out, {
                    name = entry.name,
                    folder = entry.folder,
                    scope = entry.scope,
                    uuid = entry.uuid,
                })
            end
        end
    end

    Log.info(string.format("Listed %d develop presets", #out))

    return {
        success = true,
        presets = out,
        count = count,
        has_more = offset + #out < count,
    }
end

function DevelopHandler.getDevelopPreset(args)
    local entry = findPreset(args)
    local settings = normalizedPresetSettings(entry.preset)
    local result = presetSummary(entry)
    result.success = true
    result.settings = settings
    result.setting_count = #sortedSettingKeys(settings)
    return result
end

function DevelopHandler.compareDevelopPresets(args)
    if type(args.base) ~= "table" or type(args.candidate) ~= "table" then
        error("base and candidate preset selectors are required")
    end
    local base = findPreset(args.base)
    local candidate = findPreset(args.candidate)
    local baseSettings = normalizedPresetSettings(base.preset)
    local candidateSettings = normalizedPresetSettings(candidate.preset)
    local keys = {}
    for key, _ in pairs(baseSettings) do keys[key] = true end
    for key, _ in pairs(candidateSettings) do keys[key] = true end

    local keyList = {}
    for key, _ in pairs(keys) do table.insert(keyList, key) end
    table.sort(keyList)

    local changes = {}
    for _, key in ipairs(keyList) do
        local before = withoutVolatileIds(baseSettings[key])
        local after = withoutVolatileIds(candidateSettings[key])
        if not deepEqual(before, after) then
            local change = {
                key = key,
                before_present = baseSettings[key] ~= nil,
                after_present = candidateSettings[key] ~= nil,
            }
            if before ~= nil then change.before = before end
            if after ~= nil then change.after = after end
            table.insert(changes, change)
        end
    end

    return {
        success = true,
        base = presetSummary(base),
        candidate = presetSummary(candidate),
        changes = changes,
        changed_count = #changes,
    }
end

local function capturedSettings(args)
    local catalog = LrApplication.activeCatalog()
    local sourceSettings
    -- Resolved OUTSIDE the read gate: the lookup runs catalog queries.
    local photo = PhotoLookup.resolveOneForWrite(catalog, args.photo_id)
    if not photo then
        error("Photo not found: " .. args.photo_id)
    end
    catalog:withReadAccessDo(function()
        sourceSettings = photo:getDevelopSettings()
    end)

    local presetSettings = {}
    for _, key in ipairs(args.settings) do
        local value = sourceSettings[key]
        if value == nil then
            error("Source photo has no develop setting: " .. key)
        end
        requireCapturedSettingValue(key, value)
        presetSettings[key] = value
    end
    return presetSettings
end

function DevelopHandler.createDevelopPreset(args)
    local fromValues = args.values ~= nil
    if fromValues then
        if args.photo_id ~= nil or args.settings ~= nil then
            error("Provide photo_id and settings, or values, not both")
        end
        requireDevelopSettingsObject(args.values, "values")
    else
        args.photo_id = requirePhotoId(args.photo_id, "photo_id")
        requireStringArray(args.settings, "settings", #ALLOWED_DEVELOP_SETTING_KEYS)
        requireDevelopSettingWhitelist(args.settings)
    end
    requireString(args.preset_name, "preset_name")

    if not _PLUGIN or type(LrApplication.addDevelopPresetForPlugin) ~= "function" then
        error("Plugin preset creation is unavailable")
    end
    for _, entry in ipairs(allDevelopPresetEntries()) do
        if entry.scope == "plugin" and entry.name == args.preset_name then
            error("Plugin preset already exists; use a versioned preset_name")
        end
    end

    local presetSettings = withIncrementalWhiteBalance(fromValues and args.values or capturedSettings(args))

    local preset = LrApplication.addDevelopPresetForPlugin(_PLUGIN, args.preset_name, presetSettings)
    if not preset then error("Lightroom did not create the plugin preset") end
    local entry = presetEntry(preset, "Plugin Develop Presets", "plugin")
    local result = presetSummary(entry)
    result.success = true
    result.visible_in_develop = false
    result.message = "Created plugin-managed Develop preset checkpoint"
    Log.info(string.format("Created plugin preset %s from %s", args.preset_name,
        fromValues and "values" or ("photo " .. args.photo_id)))
    return result
end

local function requireLeafFilename(filename)
    requireString(filename, "filename")
    if filename == "." or filename == ".." or LrPathUtils.leafName(filename) ~= filename then
        error("filename must be a leaf filename without path separators")
    end
end

function DevelopHandler.exportDevelopPreset(args)
    requireString(args.destination_dir, "destination_dir")
    local entry = findPreset(args)
    local source = entry.file
    if type(source) ~= "string" or source == "" or LrFileUtils.exists(source) ~= "file" then
        error("Preset has no exportable backing file")
    end

    local sourceExtension = LrPathUtils.extension(source)
    if type(sourceExtension) ~= "string" or sourceExtension == "" then
        error("Preset backing file has no extension")
    end
    local filename = args.filename or LrPathUtils.leafName(source)
    requireLeafFilename(filename)
    local requestedExtension = LrPathUtils.extension(filename)
    if requestedExtension == "" then
        filename = filename .. "." .. sourceExtension
    elseif requestedExtension:lower() ~= sourceExtension:lower() then
        error("filename extension must match preset backing file: ." .. sourceExtension)
    end

    if LrFileUtils.exists(args.destination_dir) == false then
        LrFileUtils.createAllDirectories(args.destination_dir)
    end
    if LrFileUtils.exists(args.destination_dir) ~= "directory" then
        error("destination_dir is not a directory")
    end

    local destination = LrPathUtils.child(args.destination_dir, filename)
    if LrFileUtils.exists(destination) then
        error("destination preset already exists; choose a new filename")
    end
    local copied, copyError = LrFileUtils.copy(source, destination)
    if not copied then
        error("Preset export failed: " .. tostring(copyError))
    end

    local result = presetSummary(entry)
    result.success = true
    result.destination = destination
    result.message = "Exported Develop preset without overwriting existing files"
    Log.info(string.format("Exported preset %s to %s", tostring(entry.name), destination))
    return result
end

local AI_UPDATE_UNSUPPORTED_NOTE = "AI mask update needs Lightroom Classic 13.3 or later"

-- Photos per write transaction in a preset or copy batch. Lightroom takes
-- 15-20 s per photo to compute AI masks from scratch, so a chunk is the unit
-- of progress and of cancel.
local DEVELOP_BATCH_CHUNK_SIZE = 10

-- Paths can alias an ID or be shared by distinct virtual copies.
local function resolveDevelopTargets(catalog, ids, dryRun)
    local lookup = dryRun and PhotoLookup.resolveMany or PhotoLookup.resolveManyForWrite
    local targets, seen = {}, {}
    for index, entry in ipairs(lookup(catalog, ids)) do
        if not entry.photo then
            entry.inputIndex = index
            targets[#targets + 1] = entry
        else
            local key = tostring(entry.photo.localIdentifier)
            if not seen[key] then
                seen[key] = true
                targets[#targets + 1] = entry
            end
        end
    end
    return targets
end

local AI_UPDATE_WAIT_SECONDS = 15

local function readAIComponents(catalog, photo)
    local settings
    catalog:withReadAccessDo(function() settings = photo:getDevelopSettings() end)
    if type(settings) ~= "table" then error("Develop settings unavailable") end
    return AIMaskData.scan(settings)
end

local function updateAI(photo)
    Revision.invalidate(photo)
    if photo:updateAISettings() == false then
        error("AI update did not complete. Inspect the photo before retrying.")
    end
end

local function verifiedAI(catalog, photo, expected)
    local after = readAIComponents(catalog, photo)
    if after.count ~= expected then
        error("AI mask count changed. Inspect the photo before exporting.")
    end
    if after.failed then
        error("AI mask incomplete after update. Check AI Edit Status before exporting or retrying.")
    end
    return not after.pending
end

-- All committed photos share one wait budget. Never repeat an SDK write while
-- waiting for Lightroom to save a digest, even if cancellation has arrived.
local function verifyAIUpdates(catalog, checking)
    local deadline = LrDate.currentTime() + AI_UPDATE_WAIT_SECONDS
    -- One poll per second at most, even if the system clock moves backwards.
    for pass = 1, AI_UPDATE_WAIT_SECONDS do
        local waiting = {}
        for _, entry in ipairs(checking) do
            if LrDate.currentTime() >= deadline then
                entry.aiStatus = "failed"
            else
                local ok, verified = LrTasks.pcall(verifiedAI, catalog, entry.photo, entry.aiCount)
                if ok and not verified then
                    waiting[#waiting + 1] = entry
                else
                    entry.aiStatus = ok and "verified" or "failed"
                end
            end
        end
        checking = waiting
        if #checking == 0 then return end
        if pass == AI_UPDATE_WAIT_SECONDS or deadline - LrDate.currentTime() < 1 then break end
        LrTasks.sleep(1)
    end
    for _, entry in ipairs(checking) do entry.aiStatus = "failed" end
end

-- applyDevelopSettings has no AI flag and the applyDevelopPreset one reportedly
-- reopens the modal-dialog lockup, so recompute in a second write transaction
-- (same-transaction calls do not see the new settings).
local function recomputeAISettings(catalog, applied, expected, context)
    local checking = {}
    local cancelled, unsupported = false, false
    for start = 1, #applied, DEVELOP_BATCH_CHUNK_SIZE do
        if context and LrTasks.yield then LrTasks.yield() end
        if context and context:isCanceled() then cancelled = true; break end
        local stop = math.min(start + DEVELOP_BATCH_CHUNK_SIZE - 1, #applied)
        local ready = {}
        for i = start, stop do
            local entry = applied[i]
            if type(entry.photo.updateAISettings) ~= "function" then
                unsupported = true
            else
                local ok, before = LrTasks.pcall(readAIComponents, catalog, entry.photo)
                if ok and before.count >= expected then
                    entry.aiCount = before.count
                    ready[#ready + 1] = entry
                else
                    entry.aiStatus = "failed"
                end
            end
        end
        if #ready > 0 then
            local committed = LrTasks.pcall(CatalogWrite.write, catalog, "Update AI Settings", function()
                if context and context:isCanceled() then
                    cancelled = true
                    return
                end
                for _, entry in ipairs(ready) do
                    entry.aiStatus = LrTasks.pcall(updateAI, entry.photo) and "checking" or "failed"
                end
            end)
            if cancelled then break end
            for _, entry in ipairs(ready) do
                if not committed then
                    entry.aiStatus = "failed"
                elseif entry.aiStatus == "checking" then
                    checking[#checking + 1] = entry
                end
            end
        end
        if context then
            context:report(#applied + stop, 2 * #applied,
                string.format("Update AI Settings: %d of %d", stop, #applied))
            if context:isCanceled() then cancelled = true; break end
        end
    end
    verifyAIUpdates(catalog, checking)
    return cancelled or (context ~= nil and context:isCanceled()), unsupported
end

-- Runs apply(photo) on every found photo, DEVELOP_BATCH_CHUNK_SIZE photos per
-- write transaction, then recomputes AI masks the same way. Progress goes out
-- between transactions, never inside one: a progress frame waits on the
-- response socket, which would hold the catalog write lock.
local function applyDevelopBatch(catalog, actionName, resolved, expectedAI, context, apply)
    local hasAIMasks = expectedAI > 0
    local found, missing = {}, {}
    for _, entry in ipairs(resolved) do
        if entry.photo then
            found[#found + 1] = entry
        else
            missing[#missing + 1] = tostring(entry.id)
        end
    end
    local total = hasAIMasks and #found * 2 or #found
    local written = 0
    local chunkContext = {
        isCanceled = function() return context ~= nil and context:isCanceled() end,
        report = function(_, done)
            written = done
            if context then
                context:report(done, total, string.format("%s: %d of %d", actionName, done, #found))
            end
        end,
    }
    local ok, outcome = LrTasks.pcall(function()
        return CatalogWrite.chunked(catalog, actionName, found, function(entry)
            apply(entry.photo)
        end, chunkContext, DEVELOP_BATCH_CHUNK_SIZE)
    end)
    if not ok then
        if hasAIMasks and written > 0 then
            error(tostring(outcome) .. ". AI masks were not recomputed on the photos already written.", 0)
        end
        error(outcome, 0)
    end
    local applied, remaining = {}, {}
    for i, entry in ipairs(found) do
        if i <= written then
            applied[#applied + 1] = entry
        else
            remaining[#remaining + 1] = tostring(entry.id)
        end
    end
    local cancelled = outcome.cancelled or chunkContext.isCanceled()
    local unsupported = false
    local verified, failed, failedIds, pending = {}, {}, {}, {}
    if hasAIMasks then
        if not cancelled then
            cancelled, unsupported = recomputeAISettings(catalog, applied, expectedAI, context)
        end
        for _, entry in ipairs(applied) do
            local id = tonumber(entry.photo.localIdentifier)
            if entry.aiStatus == "verified" then
                verified[#verified + 1] = id
            elseif entry.aiStatus == "failed" then
                failed[#failed + 1] = tostring(entry.id)
                failedIds[#failedIds + 1] = id
            else
                pending[#pending + 1] = id
            end
        end
    end
    local messages = {}
    if cancelled then
        messages[#messages + 1] = string.format("Cancelled after %d of %d photos were changed. Retry only remaining_ids.",
            #applied, #found)
    end
    if unsupported then messages[#messages + 1] = AI_UPDATE_UNSUPPORTED_NOTE .. "." end
    if #pending > 0 then
        messages[#messages + 1] = "AI masks were not recomputed for pending_ai_ids."
            .. " Pass up to 100 pending IDs as photo_ids to update_ai_settings (LrC 13.3+)."
    end
    if #failed > 0 then
        messages[#messages + 1] = string.format("AI mask update failed for %d photos. Check AI Edit Status before retrying.",
            #failed)
    end
    return {
        applied = applied,
        missing = missing,
        remaining = remaining,
        complete = not cancelled,
        aiUpdated = #verified,
        verifiedIds = verified,
        aiFailed = failed,
        failedIds = failedIds,
        pendingAI = pending,
        message = #messages > 0 and table.concat(messages, " ") or nil,
    }
end

local DRY_RUN_DETAIL_LIMIT = 5
local DRY_RUN_DETAIL_BUDGET = 12000
local DRY_RUN_MISSING_BUDGET = 4000

local function requireDryRun(args)
    if args.dry_run ~= nil and type(args.dry_run) ~= "boolean" then
        error("dry_run must be a boolean")
    end
end

local function requireLocalId(id)
    if type(id) ~= "number" or id < 1 or id > 2147483647 or id ~= math.floor(id) then
        error("photo_id must be a positive 32-bit local ID")
    end
end

local function confirmAI(catalog, photo, count)
    if not DevelopSession.waitFor(function()
        return verifiedAI(catalog, photo, count)
    end, AI_UPDATE_WAIT_SECONDS) then
        error("AI mask incomplete after update. Check AI Edit Status before exporting or retrying.")
    end
end

-- A nil count means we stopped before calling the SDK. Once attempted, even
-- a late cancellation must wait for verification and never offer a blind retry.
local function updateOneAI(catalog, photo, dryRun, stopped)
    if stopped() then return nil end
    local count = readAIComponents(catalog, photo).count
    if dryRun then return count end
    local attempted = false
    local ok, err = LrTasks.pcall(CatalogWrite.write, catalog, "Update AI Settings", function()
        if stopped() then return end
        attempted = true
        updateAI(photo)
    end)
    if not ok then
        if not attempted and err == CatalogWrite.BUSY_MESSAGE then return nil, err end
        error(err, 0)
    end
    if not attempted then return nil end
    confirmAI(catalog, photo, count)
    return count
end

local function updateAIBatch(catalog, ids, dryRun, context)
    if type(ids) ~= "table" or #ids < 1 or #ids > 100 then
        error("photo_ids must contain 1 to 100 local IDs")
    end
    local unique, seen = {}, {}
    for i = 1, #ids do
        local id = ids[i]
        requireLocalId(id)
        if not seen[id] then
            seen[id] = true
            unique[#unique + 1] = id
        end
    end
    local deadline = LrDate.currentTime() + 240
    local function stopped()
        return (context and context:isCanceled()) or LrDate.currentTime() >= deadline
    end
    local result = {
        dry_run = dryRun, results = {}, ai_updated_ids = {}, ai_failed_ids = {},
        missing_ids = {}, unsupported_ids = {}, pending_ai_ids = {},
    }
    -- catalog:updateAISettings has a selection fallback and no per-photo
    -- acknowledgement. Keep each write and its read-back individually attributable.
    for i, entry in ipairs(PhotoLookup.resolveManyForWrite(catalog, unique)) do
        if LrTasks.yield then LrTasks.yield() end
        if stopped() then break end
        local id, photo = entry.id, entry.photo
        local item = { photo_id = id }
        if not photo or tonumber(photo.localIdentifier) ~= id then
            item.status = "missing"
            table.insert(result.missing_ids, id)
        elseif type(photo.updateAISettings) ~= "function" then
            item.status, item.error = "unsupported", AI_UPDATE_UNSUPPORTED_NOTE
            table.insert(result.unsupported_ids, id)
        else
            local ok, count, reason = LrTasks.pcall(updateOneAI, catalog, photo, dryRun, stopped)
            if not ok then
                item.status, item.error = "failed", tostring(count)
                table.insert(result.ai_failed_ids, id)
            elseif count == nil then
                result.message = reason
                break
            else
                item.status, item.ai_components = dryRun and "ready" or "verified", count
                if not dryRun then table.insert(result.ai_updated_ids, id) end
            end
        end
        result.results[i] = item
        if context then
            context:report(i, #unique, string.format("Update AI Settings: %d of %d", i, #unique))
        end
    end
    for i = #result.results + 1, #unique do table.insert(result.pending_ai_ids, unique[i]) end
    result.ai_updated = #result.ai_updated_ids
    result.complete = #result.pending_ai_ids == 0
    result.success = result.complete and #result.ai_failed_ids + #result.missing_ids + #result.unsupported_ids == 0
    return result
end

-- Paths cannot distinguish a virtual copy from its master. Never fall back to selection.
function DevelopHandler.updateAISettings(args, context)
    if (args.photo_id == nil) == (args.photo_ids == nil) then error("Pass exactly one of photo_id or photo_ids") end
    requireDryRun(args)
    local catalog = LrApplication.activeCatalog()
    local dryRun = args.dry_run == true
    return DevelopSession.run("update_ai_settings", catalog, false, function()
        if args.photo_ids ~= nil then return updateAIBatch(catalog, args.photo_ids, dryRun, context) end
        local id = args.photo_id
        requireLocalId(id)
        local photo = PhotoLookup.resolveOneForWrite(catalog, id)
        if not photo or tonumber(photo.localIdentifier) ~= id then error("Photo not found: " .. tostring(id)) end
        if type(photo.updateAISettings) ~= "function" then error("Lightroom does not support updateAISettings") end
        local count, reason = updateOneAI(catalog, photo, dryRun, function() return context and context:isCanceled() end)
        if count == nil then error(reason or "Cancelled. Check AI Edit Status before retrying.") end
        return { success = true, photo_id = tostring(id), dry_run = dryRun, ai_components = count }
    end)
end

local function previewValue(value)
    if type(value) == "table" then
        local count = 0
        for _ in pairs(value) do count = count + 1 end
        return { type = "table", entries = count }
    end
    if type(value) == "string" and #value > 128 then
        return { type = "string", length = #value, prefix = value:sub(1, 128) }
    end
    return value
end

local function previewDevelopSettings(catalog, resolved, settings, declaredPresetOnly)
    local result = {
        success = true,
        dry_run = true,
        targets = 0,
        changed_targets = 0,
        missing = {},
        missing_count = 0,
        missing_indices = {},
        missing_truncated = false,
        details = {},
        detail_limit = DRY_RUN_DETAIL_LIMIT,
        detail_truncated = false,
        setting_totals = {},
        masks_would_be_copied = settings.MaskGroupBasedCorrections ~= nil,
        ai_recomputed = false,
    }
    if declaredPresetOnly then
        result.preview_scope = "readable_declared_preset_settings"
        result.unknown_current_totals = {}
        result.unknown_effects = { "SDK-generated values, including GrainSeed", "Preset bookkeeping" }
    end
    local keys = sortedSettingKeys(settings)
    local normalized = withoutVolatileIds(AIMaskData.withoutComputedData(settings))
    local detailBytes, missingBytes = 0, 0
    for _, entry in ipairs(resolved) do
        if not entry.photo then
            result.missing_count = result.missing_count + 1
            result.missing_indices[#result.missing_indices + 1] = entry.inputIndex
            local id = tostring(entry.id)
            local bytes = #JSON:encode(id)
            if not result.missing_truncated and missingBytes + bytes <= DRY_RUN_MISSING_BUDGET then
                result.missing[#result.missing + 1] = id
                missingBytes = missingBytes + bytes
            else
                result.missing_truncated = true
            end
        else
            result.targets = result.targets + 1
            local current
            catalog:withReadAccessDo(function() current = entry.photo:getDevelopSettings() end)
            current = withoutVolatileIds(AIMaskData.withoutComputedData(current))
            local detail = { id = tostring(entry.id), changes = {} }
            local changed = false
            for _, key in ipairs(keys) do
                if declaredPresetOnly and current[key] == nil then
                    result.unknown_current_totals[key] = (result.unknown_current_totals[key] or 0) + 1
                elseif not deepEqual(current[key], normalized[key]) then
                    changed = true
                    result.setting_totals[key] = (result.setting_totals[key] or 0) + 1
                    detail.changes[#detail.changes + 1] = {
                        key = key,
                        before_present = current[key] ~= nil,
                        after_present = normalized[key] ~= nil,
                        before = previewValue(current[key]),
                        after = previewValue(normalized[key]),
                    }
                end
            end
            if changed then result.changed_targets = result.changed_targets + 1 end
            if #result.details < DRY_RUN_DETAIL_LIMIT then
                local bytes = #JSON:encode(detail)
                if detailBytes + bytes <= DRY_RUN_DETAIL_BUDGET then
                    result.details[#result.details + 1] = detail
                    detailBytes = detailBytes + bytes
                else
                    result.detail_truncated = true
                end
            else
                result.detail_truncated = true
            end
        end
    end
    while #result.details > 0 and #JSON:encode(result) > 20000 do
        table.remove(result.details)
        result.detail_truncated = true
    end
    while #result.missing > 0 and #JSON:encode(result) > 20000 do
        table.remove(result.missing)
        result.missing_truncated = true
    end
    return result
end

local function presetPlan(args)
    local selected = findPreset(args)
    local function settings()
        return withoutVolatileIds(normalizedPresetSettings(selected.preset))
    end
    return {
        selector = { preset_uuid = selected.uuid, preset_scope = selected.scope },
        settings = settings,
        apply = function(photo, expected)
            local applied
            if selected.scope == "plugin" then
                applied = photo:applyDevelopPreset(selected.preset, _PLUGIN)
            else
                applied = photo:applyDevelopPreset(selected.preset)
            end
            if applied ~= false then Revision.wrote(photo, expected, ALLOWED_DEVELOP_SETTING_LOOKUP) end
            return applied
        end,
        preset = selected,
    }
end

function DevelopHandler.applyDevelopPreset(args, context)
    if args.idempotency_key then
        args.batch_action = "apply_develop_preset"
        return DevelopHandler.resumeOperation(args, context)
    end
    args.photo_ids = requirePhotoIdArray(args.photo_ids, "photo_ids", MAX_BULK_PHOTO_IDS)
    local plan = presetPlan(args)
    local selectedPreset = plan.preset
    requireDryRun(args)

    local catalog = LrApplication.activeCatalog()

    -- Resolve outside the write gate: the lookup scans the catalog and does
    -- not write, so holding the exclusive gate across it only serializes
    -- every other handler behind it.
    local resolved = resolveDevelopTargets(catalog, args.photo_ids, args.dry_run)
    if args.dry_run then
        return previewDevelopSettings(catalog, resolved, normalizedPresetSettings(selectedPreset.preset), true)
    end

    local values = callPresetMethod(selectedPreset.preset, "getSetting")
    local expectedAI = AIMaskData.scan(values).count
    local batch = applyDevelopBatch(catalog, "Apply Develop Preset", resolved, expectedAI, context,
        function(photo) return plan.apply(photo, values) end)
    local message = batch.message
    if expectedAI > 0 and #batch.applied > 0 and message then
        message = message .. " Reapplying the preset to changed photos stacks their masks."
    end

    Log.info(string.format("Applied preset %s to %d photos (AI masks recomputed: %d, failed: %d)%s",
        selectedPreset.name, #batch.applied, batch.aiUpdated, #batch.aiFailed,
        batch.complete and "" or ", cancelled"))

    return {
        success = batch.complete,
        complete = batch.complete,
        applied = #batch.applied,
        preset = selectedPreset.name,
        folder = selectedPreset.folder,
        scope = selectedPreset.scope,
        uuid = selectedPreset.uuid,
        missing = batch.missing,
        remaining_ids = not batch.complete and batch.remaining or nil,
        ai_updated = batch.aiUpdated,
        ai_updated_ids = batch.verifiedIds,
        ai_failed_ids = batch.failedIds,
        ai_update_failed = batch.aiFailed,
        pending_ai_ids = batch.pendingAI,
        message = message,
    }
end

local function copyValues(sourceSettings, keys)
    local toApply = {}
    if keys then
        for _, key in ipairs(keys) do toApply[key] = sourceSettings[key] end
        toApply = withIncrementalWhiteBalance(toApply)
    else
        for key, value in pairs(sourceSettings) do
            if key ~= "orientation" then toApply[key] = value end
        end
    end
    return AIMaskData.withoutComputedData(toApply)
end

local function copyPlan(catalog, args)
    args.source_id = requirePhotoId(args.source_id, "source_id")
    requireDevelopSettingWhitelist(args.settings)
    requireDryRun(args)
    local sourceSettings

    -- Resolved OUTSIDE the read gate: the lookup runs catalog queries.
    local lookup = args.dry_run and PhotoLookup.resolveOne or PhotoLookup.resolveOneForWrite
    local source = lookup(catalog, args.source_id)
    if not source then
        error("Source photo not found: " .. args.source_id)
    end
    catalog:withReadAccessDo(function()
        sourceSettings = source:getDevelopSettings()
    end)

    local toApply = copyValues(sourceSettings, args.settings)
    if type(toApply.MaskGroupBasedCorrections) == "table" and #toApply.MaskGroupBasedCorrections > 0 then
        local safe, reason = LrTasks.pcall(GuardedMaskWrite.preflight, catalog, source)
        if not safe then
            error("The source masks cannot be copied safely: " .. tostring(reason)
                .. " Name the settings to copy with settings to leave masks out.", 0)
        end
    end
    return {
        source = source,
        selector = { source_id = tostring(source.localIdentifier), settings = args.settings },
        settings = function() return copyValues(source:getDevelopSettings(), args.settings) end,
        values = toApply,
        apply = function(photo)
            local applied = photo:applyDevelopSettings(toApply, "Copy Develop Settings")
            if applied ~= false then Revision.wrote(photo, toApply, ALLOWED_DEVELOP_SETTING_LOOKUP) end
            return applied
        end,
    }
end

function DevelopHandler.resumeOperation(args, context)
    local catalog = LrApplication.activeCatalog()
    return BatchReceipt.run(catalog, args, context, {
        plan = function(action, selector)
            if action == "apply_develop_preset" then return presetPlan(selector) end
            if action == "copy_develop_settings" then return copyPlan(catalog, selector) end
            error("Unknown batch action", 0)
        end,
        resolve = function(ids)
            return resolveDevelopTargets(catalog, requirePhotoIdArray(ids, "targets", MAX_BULK_PHOTO_IDS), false)
        end,
        updateAI = updateAI,
        verifyAI = verifyAIUpdates,
        withoutVolatileIds = withoutVolatileIds,
    })
end

function DevelopHandler.copyDevelopSettings(args, context)
    if args.idempotency_key then
        args.batch_action = "copy_develop_settings"
        return DevelopHandler.resumeOperation(args, context)
    end
    args.target_ids = requirePhotoIdArray(args.target_ids, "target_ids", MAX_BULK_PHOTO_IDS)
    local catalog = LrApplication.activeCatalog()
    local plan = copyPlan(catalog, args)
    local toApply = plan.values

    local resolved = resolveDevelopTargets(catalog, args.target_ids, args.dry_run)
    if args.dry_run then
        return previewDevelopSettings(catalog, resolved, toApply)
    end

    local batch = applyDevelopBatch(catalog, "Copy Develop Settings", resolved, AIMaskData.scan(toApply).count,
        context, plan.apply)

    Log.info(string.format("Copied develop settings from %s to %d photos (AI masks recomputed: %d, failed: %d)%s",
        args.source_id, #batch.applied, batch.aiUpdated, #batch.aiFailed, batch.complete and "" or ", cancelled"))

    return {
        success = batch.complete,
        complete = batch.complete,
        copied = #batch.applied,
        missing = batch.missing,
        remaining_ids = not batch.complete and batch.remaining or nil,
        ai_updated = batch.aiUpdated,
        ai_updated_ids = batch.verifiedIds,
        ai_failed_ids = batch.failedIds,
        ai_update_failed = batch.aiFailed,
        pending_ai_ids = batch.pendingAI,
        message = batch.message,
    }
end

local styleMatchSerial = 0

local function isStyleSetting(key)
    return ALLOWED_DEVELOP_SETTING_LOOKUP[key]
        and not key:match('^Crop') and not key:match('^Perspective')
        and not key:match('^Lens') and not key:match('^Defringe')
        and key ~= 'AutoLateralCA' and key ~= 'CameraProfile'
        and key ~= 'WhiteBalance' and key ~= 'Temperature' and key ~= 'Tint'
        and key ~= 'IncrementalTemperature' and key ~= 'IncrementalTint'
end

local function sameSetting(left, right)
    if type(left) ~= type(right) then return false end
    if type(left) ~= 'table' then return left == right end
    for key, value in pairs(left) do
        if not sameSetting(value, right[key]) then return false end
    end
    for key in pairs(right) do
        if left[key] == nil then return false end
    end
    return true
end

function DevelopHandler.matchPhotoStyle(args)
    local sourceId = requirePhotoId(args.reference_id, 'reference_id')
    local targetIds = requirePhotoIdArray(args.target_ids, 'target_ids', MAX_BULK_PHOTO_IDS)
    local catalog = LrApplication.activeCatalog()
    local source = PhotoLookup.resolveOneForWrite(catalog, sourceId)
    if not source then error('Reference photo not found: ' .. sourceId) end
    local resolved = PhotoLookup.resolveManyForWrite(catalog, targetIds)
    for _, entry in ipairs(resolved) do
        if entry.photo and entry.photo.localIdentifier == source.localIdentifier then
            error('Reference photo must not appear in target_ids')
        end
    end

    local settings = {}
    catalog:withReadAccessDo(function()
        for key, value in pairs(source:getDevelopSettings()) do
            if isStyleSetting(key) then settings[key] = value end
        end
    end)
    local results, failures, missing = {}, {}, {}
    local snapshots = require 'HandlerSnapshots'
    for _, entry in ipairs(resolved) do
        if not entry.photo then
            missing[#missing + 1] = tostring(entry.id)
        else
            styleMatchSerial = styleMatchSerial + 1
            local name = string.format('Style match from %s at %.3f #%d',
                tostring(source.localIdentifier), LrDate.currentTime(), styleMatchSerial)
            local snapshot
            local ok, reason = LrTasks.pcall(function()
                snapshot = snapshots.create({ photo_id = tostring(entry.photo.localIdentifier), name = name }).snapshot
                local changed = 0
                catalog:withReadAccessDo(function()
                    local before = entry.photo:getDevelopSettings()
                    for key, value in pairs(settings) do
                        if not sameSetting(value, before[key]) then changed = changed + 1 end
                    end
                end)
                catalog:withWriteAccessDo('Match Photo Style', function()
                    entry.photo:applyDevelopSettings(settings)
                    Revision.wrote(entry.photo, settings)
                end)
                results[#results + 1] = {
                    photo_id = tostring(entry.id), snapshot = snapshot, settings_changed = changed,
                }
            end)
            if not ok then
                failures[#failures + 1] = { photo_id = tostring(entry.id), reason = tostring(reason), snapshot = snapshot }
            end
        end
    end
    return { success = #failures == 0, reference_id = sourceId, matched = #results,
        results = results, failures = failures, missing = missing }
end

-- 0-based, as the server's schema errors name items (items.1).
local function itemName(i)
    return "items." .. (i - 1)
end

-- Per-photo settings for many photos: every item is checked before the one
-- write gate opens, so a bad item writes nothing.
local function resolveSettingsBatch(args)
    if args.photo_id ~= nil or args.settings ~= nil then
        error("Provide photo_id and settings, or items, not both")
    end
    local items = args.items
    if type(items) ~= "table" or #items == 0 or #items > MAX_SETTINGS_BATCH_ITEMS then
        error("items must contain 1 to " .. MAX_SETTINGS_BATCH_ITEMS .. " entries")
    end
    local count = 0
    for _ in pairs(items) do count = count + 1 end
    if count ~= #items then error("items must be an array") end

    local checked = require 'CheckedDevelop'
    local inspect = checked.validate(args, items)
    local ids, seen = {}, {}
    for i, item in ipairs(items) do
        if type(item) ~= "table" then error(itemName(i) .. " must be an object") end
        ids[i] = requirePhotoId(item.photo_id, itemName(i) .. ".photo_id")
        if seen[ids[i]] then error(itemName(i) .. ".photo_id repeats an earlier item") end
        seen[ids[i]] = true
        local valid, problem = pcall(requireDevelopSettingsObject, item.settings)
        if not valid then
            error(itemName(i) .. ": " .. (tostring(problem):gsub('^[^\r\n]-%.lua"?%]?:%d+: ', "")), 0)
        end
    end

    local catalog = LrApplication.activeCatalog()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, ids)
    local photos, missing, byPhoto = {}, {}, {}
    for i, entry in ipairs(resolved) do
        if entry.photo then
            -- A path and an id can name the same photo.
            local key = tostring(entry.photo.localIdentifier)
            if byPhoto[key] then error(itemName(i) .. " names the same photo as " .. itemName(byPhoto[key])) end
            byPhoto[key] = i
            photos[#photos + 1] = {
                photo = entry.photo, settings = withIncrementalWhiteBalance(items[i].settings),
                expected = items[i].expected_revision,
            }
        else
            missing[#missing + 1] = tostring(entry.id)
        end
    end

    return catalog, photos, missing, inspect
end

local function resolveReview(request)
    if request.items then
        if request.ai_photo_ids then error("Choose settings or AI updates") end
        for _, item in ipairs(request.items) do requireLocalId(item.photo_id) end
        return resolveSettingsBatch({ items = request.items, dry_run = true })
    end
    local ids = request.ai_photo_ids
    if type(ids) ~= "table" or #ids < 1 or #ids > 100 then error("Provide 1 to 100 IDs") end
    local seen = {}
    for _, id in ipairs(ids) do
        requireLocalId(id)
        if seen[id] then error("Duplicate AI target") end
        seen[id] = true
    end
    local catalog = LrApplication.activeCatalog()
    local targets, missing = {}, {}
    for _, entry in ipairs(PhotoLookup.resolveManyForWrite(catalog, ids)) do
        if entry.photo then
            targets[#targets + 1] = { photo = entry.photo, ai = { update = updateAI, verify = confirmAI } }
        else
            missing[#missing + 1] = tostring(entry.id)
        end
    end
    return catalog, targets, missing
end

function DevelopHandler.previewBatch(args, context)
    return require('BatchReview').preview(args, context, resolveReview)
end

function DevelopHandler.approveBatch(args, context)
    if args.decision ~= "approve" then error("Explicit approval required") end
    local function apply()
        return require('BatchReview').apply(args.proposal, context, resolveReview)
    end
    if args.proposal.request.ai_photo_ids then
        return DevelopSession.run("approve_batch", LrApplication.activeCatalog(), false, apply)
    end
    return apply()
end

local function setDevelopSettingsBatch(args, context)
    local catalog, photos, missing, inspect = resolveSettingsBatch(args)
    if inspect then return require('CheckedDevelop').run(catalog, photos, missing, args, context) end
    if #photos > 0 then
        catalog:withWriteAccessDo("Set Develop Settings", function()
            for _, target in ipairs(photos) do
                target.photo:applyDevelopSettings(target.settings, "Set Develop Settings")
                Revision.wrote(target.photo, target.settings)
            end
        end)
    end

    Log.info(string.format("Set develop settings on %d photos (%d missing)", #photos, #missing))

    return { success = true, applied = #photos, missing = missing }
end

function DevelopHandler.setDevelopSettings(args, context)
    if args.checked ~= nil then args = args.checked end
    if args.items ~= nil then return setDevelopSettingsBatch(args, context) end
    args.photo_id = requirePhotoId(args.photo_id, "photo_id")
    requireDevelopSettingsObject(args.settings)
    local checked = require 'CheckedDevelop'
    local inspect = checked.validate(args, { args })

    local catalog = LrApplication.activeCatalog()
    local applied = false

    local photo = PhotoLookup.resolveOneForWrite(catalog, args.photo_id)
    if not photo then
        error("Photo not found: " .. args.photo_id)
    end

    if inspect then
        local target = { photo = photo, settings = withIncrementalWhiteBalance(args.settings),
            expected = args.expected_revision }
        local result = checked.run(catalog, { target }, {}, args, context)
        result.photo_id = args.photo_id
        return result
    end

    catalog:withWriteAccessDo("Set Develop Settings", function()
        local values = withIncrementalWhiteBalance(args.settings)
        photo:applyDevelopSettings(values, "Set Develop Settings")
        Revision.wrote(photo, values)
        applied = true
    end)

    Log.info(string.format("Set develop settings on photo %s", args.photo_id))

    return {
        success = applied,
        photo_id = args.photo_id,
    }
end

-- Crop edges are stored in the unrotated frame of the photo (CropLeft/Right
-- run along the stored width), as fractions of the frame after Transform and
-- Upright; set_crop takes them as displayed and converts through ImageFrame
-- (live check on LrC 16.0.1, a Guided Upright portrait reporting orientation DA).
local CROP_READ_BACK_SECONDS = 2
local CROP_TOLERANCE = 1e-6
local MIN_CROP_SIZE = 0.01
local SIZE_SLACK = 1e-9 -- 0.11 - 0.1 is a hair under 0.01 in binary
local CROP_KEYS = { "CropLeft", "CropTop", "CropRight", "CropBottom", "CropAngle" }
local cropsInFlight = {}

local function requireUnitInterval(value, name)
    if type(value) ~= "number" or value ~= value or value < 0 or value > 1 then
        error(name .. " must be a number from 0 to 1", 0)
    end
    return value
end

local function tooSmall(left, top, right, bottom)
    return right - left < MIN_CROP_SIZE - SIZE_SLACK or bottom - top < MIN_CROP_SIZE - SIZE_SLACK
end

local function cropOf(settings)
    settings = settings or {}
    return {
        CropLeft = settings.CropLeft or 0,
        CropTop = settings.CropTop or 0,
        CropRight = settings.CropRight or 1,
        CropBottom = settings.CropBottom or 1,
        CropAngle = settings.CropAngle or 0,
    }
end

local function readCrop(catalog, photo)
    local settings
    catalog:withReadAccessDo(function() settings = photo:getDevelopSettings() end)
    return cropOf(settings)
end

local function cropMatches(expected, actual)
    for _, key in ipairs(CROP_KEYS) do
        -- written as "not <=" so a NaN read-back never counts as a match
        if not (math.abs(actual[key] - expected[key]) <= CROP_TOLERANCE) then return false end
    end
    return true
end

local function pixelsOf(dimensions, width, height)
    if type(dimensions) ~= "table" then return nil end
    local w, h = tonumber(dimensions.width), tonumber(dimensions.height)
    if w == nil or h == nil or w ~= w or h ~= h or w <= 0 or h <= 0 then return nil end
    return { width = math.floor(width * w + 0.5), height = math.floor(height * h + 0.5) }
end

-- Writes a snapshot back and polls until it reads back, never throwing.
local function restoreCrop(catalog, photo, before)
    local wrote = LrTasks.pcall(function()
        catalog:withWriteAccessDo("Set Crop (restore)", function()
            photo:applyDevelopSettings(before, "Set Crop (restore)")
            Revision.wrote(photo, before)
        end)
    end)
    return wrote and DevelopSession.waitFor(function()
        local ok, crop = LrTasks.pcall(readCrop, catalog, photo)
        return ok and cropMatches(before, crop)
    end, CROP_READ_BACK_SECONDS)
end

local function setCropOn(catalog, photo, photoId, left, top, right, bottom, relativeTo)
    local orientation, settings, dimensions
    catalog:withReadAccessDo(function()
        orientation = photo:getRawMetadata("orientation")
        settings = photo:getDevelopSettings()
        dimensions = photo:getRawMetadata("dimensions")
    end)
    local frame = ImageFrame.fromOrientation(orientation)
    local before = cropOf(settings)

    if relativeTo == "current" then
        if not (math.abs(before.CropAngle) <= CROP_TOLERANCE) then
            error(string.format("relative_to current needs a straight crop, but this crop is turned %s degrees;"
                .. " give full-frame edges instead", tostring(before.CropAngle)), 0)
        end
        local cl, ct, cr, cb = frame.rectToDisplayed(before.CropLeft, before.CropTop, before.CropRight, before.CropBottom)
        left, right = cl + left * (cr - cl), cl + right * (cr - cl)
        top, bottom = ct + top * (cb - ct), ct + bottom * (cb - ct)
        if tooSmall(left, top, right, bottom) then
            error(string.format("Inside the current crop these edges make a crop smaller than %.2f of the full frame",
                MIN_CROP_SIZE), 0)
        end
    end

    local storedLeft, storedTop, storedRight, storedBottom = frame.rectToStored(left, top, right, bottom)
    local crop = {
        CropLeft = storedLeft, CropTop = storedTop, CropRight = storedRight, CropBottom = storedBottom, CropAngle = 0,
    }
    catalog:withWriteAccessDo("Set Crop", function()
        frame.requireCurrent(photo)
        photo:applyDevelopSettings(crop, "Set Crop")
        Revision.wrote(photo, crop)
    end)

    local after, kept
    local readOk, readError = LrTasks.pcall(function()
        kept = DevelopSession.waitFor(function()
            after = readCrop(catalog, photo)
            return cropMatches(crop, after)
        end, CROP_READ_BACK_SECONDS)
    end)
    if not (readOk and kept) then
        local detail
        if not readOk then
            detail = "reading the crop back failed: " .. tostring(readError)
        else
            local l, t, r, b = frame.rectToDisplayed(after.CropLeft, after.CropTop, after.CropRight, after.CropBottom)
            detail = string.format("read back as displayed left %.5f, top %.5f, right %.5f, bottom %.5f, angle %s",
                l, t, r, b, tostring(after.CropAngle))
        end
        local restored = restoreCrop(catalog, photo, before)
        Log.warn(string.format("set_crop on photo %s: %s; restore %s", photoId, detail,
            restored and "succeeded" or "failed"))
        error(string.format("Lightroom did not keep the crop (%s); %s", detail,
            restored and "the previous crop was restored" or "restoring the previous crop failed"), 0)
    end

    Log.info(string.format("Set crop on photo %s (stored %.5f %.5f %.5f %.5f)", photoId,
        storedLeft, storedTop, storedRight, storedBottom))
    return {
        success = true,
        photo_id = photoId,
        pixels = pixelsOf(dimensions, right - left, bottom - top),
    }
end

-- Set a straight crop from edges given as the photo is displayed, as fractions
-- of the full frame or, with relative_to "current", of the current crop. One
-- set_crop per photo at a time: an overlapping call would read the other's
-- crop back as a mismatch and restore over it.
function DevelopHandler.setCrop(args)
    args = args or {}
    local photoId = requirePhotoId(args.photo_id, "photo_id")
    local left = requireUnitInterval(args.left, "left")
    local top = requireUnitInterval(args.top, "top")
    local right = requireUnitInterval(args.right, "right")
    local bottom = requireUnitInterval(args.bottom, "bottom")
    if tooSmall(left, top, right, bottom) then
        error(string.format("left must be at least %.2f below right, and top at least %.2f below bottom",
            MIN_CROP_SIZE, MIN_CROP_SIZE), 0)
    end
    local relativeTo = args.relative_to or "full"
    if relativeTo ~= "full" and relativeTo ~= "current" then
        error("relative_to must be full or current", 0)
    end

    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.resolveOneForWrite(catalog, photoId)
    if not photo then error("Photo not found: " .. photoId, 0) end

    local key = tostring(photo.localIdentifier)
    if cropsInFlight[key] then
        error("Another set_crop is still changing this photo; call again when it finishes", 0)
    end
    cropsInFlight[key] = true
    local ok, result = LrTasks.pcall(setCropOn, catalog, photo, photoId, left, top, right, bottom, relativeTo)
    cropsInFlight[key] = nil
    if not ok then error(result, 0) end
    return result
end

-- AI Denoise is not a plain develop key: Lightroom stores it as an "Enhance"
-- filter carrying data computed for that one image, so applyDevelopSettings
-- cannot create it and copying it between photos breaks it. LrC 15 exposes
-- the Develop panel's own path instead (LrDevelopController.setEnhance /
-- changeDenoiseAmount), which only acts on the photo active in Develop.
-- So the handler drives Develop: select one photo, let the panel catch up,
-- apply, move on. Lightroom computes the denoise itself in the background.
local MAX_DENOISE_PHOTO_IDS = 100
-- The Enhance panel updates asynchronously after the active photo changes:
-- right after a switch it can still describe the previous photo, or report
-- Denoise unavailable until the new image has loaded.
local DENOISE_PANEL_SETTLE_SECONDS = 0.5
local DENOISE_PANEL_TIMEOUT_SECONDS = 8
local DENOISE_CONFIRM_TIMEOUT_SECONDS = 1.5
local DENOISE_SAVE_TIMEOUT_SECONDS = 5
local SERVER_LONG_RUNNING_TIMEOUT_SECONDS = 300
local DENOISE_LAST_PHOTO_AND_RESTORE_SECONDS = 60
local DENOISE_TIME_BUDGET_SECONDS = SERVER_LONG_RUNNING_TIMEOUT_SECONDS - DENOISE_LAST_PHOTO_AND_RESTORE_SECONDS

local function requireDenoiseAmount(value)
    if type(value) ~= "number" or value ~= math.floor(value) or value < 1 or value > 100 then
        error("amount must be an integer from 1 to 100")
    end
    return value
end

local function requireDenoiseSupport()
    if RuntimeSupport.missing(LrDevelopController, RuntimeSupport.denoise) then
        error("apply_denoise needs Lightroom Classic 15 or later")
    end
end

local waitFor = DevelopSession.waitFor

-- Ground truth for "already has Denoise", independent of the panel, which may
-- still describe the previously active photo. Any Enhance filter counts.
local function enhanceDigest(catalog, photo)
    local digest
    catalog:withReadAccessDo(function()
        local settings = photo:getDevelopSettings()
        local filterList = settings and settings.FilterList
        local filters = type(filterList) == "table" and filterList.Filters
        if type(filters) == "table" then
            for _, filter in ipairs(filters) do
                if type(filter) == "table" and filter.Name == "Enhance" then
                    digest = tostring(filter.CompressedSettings or "")
                end
            end
        end
    end)
    return digest
end

local function waitForSavedChange(catalog, photo, before)
    return waitFor(function()
        local now = enhanceDigest(catalog, photo)
        return now ~= nil and now ~= before
    end, DENOISE_SAVE_TIMEOUT_SECONDS)
end

local function denoisePhoto(catalog, photo, amount)
    LrTasks.sleep(DENOISE_PANEL_SETTLE_SECONDS)
    local panel
    waitFor(function()
        panel = LrDevelopController.getEnhancePanelState()
        return panel ~= nil and panel.denoiseEnabled
    end, DENOISE_PANEL_TIMEOUT_SECONDS)
    local digestBefore = enhanceDigest(catalog, photo)
    local hasDenoise = digestBefore ~= nil
    if not panel then
        return { status = "failed", reason = "Develop panel state unavailable" }
    elseif not panel.denoiseEnabled then
        return { status = "skipped", reason = "Denoise is not available for this photo" }
    elseif hasDenoise and panel.denoiseState and panel.denoiseAmount == amount then
        return { status = "unchanged" }
    elseif catalog:getTargetPhoto() ~= photo then
        return { status = "failed", reason = "another photo became active before Denoise was applied" }
    end

    local change = hasDenoise and panel.denoiseState and true or false
    Revision.controller(photo)
    local ok, err = LrTasks.pcall(function()
        if change then
            LrDevelopController.changeDenoiseAmount(amount)
        else
            LrDevelopController.setEnhance("denoise", true, amount)
        end
    end)
    if not ok then
        return { status = "failed", reason = tostring(err) }
    end
    local confirmed = waitFor(function()
        local now = LrDevelopController.getEnhancePanelState()
        return catalog:getTargetPhoto() == photo
            and now ~= nil and now.denoiseState and now.denoiseAmount == amount
    end, DENOISE_CONFIRM_TIMEOUT_SECONDS)
    if not confirmed then
        return { status = "failed", reason = "the Develop panel did not show the new amount; check this photo" }
    end
    if not waitForSavedChange(catalog, photo, digestBefore) then
        if change then
            LrTasks.pcall(function() LrDevelopController.changeDenoiseAmount(panel.denoiseAmount) end)
        end
        return {
            status = "failed",
            reason = "Lightroom did not save the change; it can drop a change made while it is still computing"
                .. " Denoise for this photo. Call again once the Activity Center is idle.",
        }
    end
    return {
        status = change and "amount_changed" or "applied",
        previous_amount = change and panel.denoiseAmount or nil,
    }
end

-- Raw Details shares the Enhance filter with Denoise, which already includes it.
-- The saved filter is the ground truth: the panel's Raw Details field names are
-- undocumented, so they are never relied on.
local RAW_DETAILS_SAVE_TIMEOUT_SECONDS = 10
local RAW_DETAILS_ATTEMPTS = 2
-- Some MCP clients end a call well before the server's own 300 s timeout, which
-- loses remaining_ids. A photo takes about 4-5 s, so this covers about 20.
local RAW_DETAILS_TIME_BUDGET_SECONDS = 90

local function rawDetailsPhoto(catalog, photo)
    local before = enhanceDigest(catalog, photo)
    if before then return { status = "unchanged", reason = "Raw Details or Denoise is already on" } end
    LrTasks.sleep(DENOISE_PANEL_SETTLE_SECONDS)
    local panel
    waitFor(function()
        panel = LrDevelopController.getEnhancePanelState()
        return panel ~= nil and panel.denoiseEnabled
    end, DENOISE_PANEL_TIMEOUT_SECONDS)
    if not panel then
        return { status = "failed", reason = "Develop panel state unavailable" }
    elseif not panel.denoiseEnabled then
        return { status = "skipped", reason = "Enhance is not available: not a supported raw photo, or the original cannot be read" }
    end
    for _ = 1, RAW_DETAILS_ATTEMPTS do
        if catalog:getTargetPhoto() ~= photo then
            return { status = "failed", reason = "another photo became active before Raw Details was applied" }
        end
        Revision.controller(photo)
        local ok, err = LrTasks.pcall(LrDevelopController.setEnhance, "rawDetails", true)
        if not ok then return { status = "failed", reason = tostring(err) } end
        if waitFor(function() return enhanceDigest(catalog, photo) ~= nil end, RAW_DETAILS_SAVE_TIMEOUT_SECONDS) then
            local now = LrDevelopController.getEnhancePanelState()
            if catalog:getTargetPhoto() == photo and now and now.denoiseState then
                return { status = "failed", reason = "Lightroom turned on Denoise instead; check this photo" }
            end
            return { status = "applied" }
        end
    end
    return { status = "failed", reason = "Lightroom did not save Raw Details for this photo" }
end

local function enhanceAll(catalog, resolved, enhancePhoto, state, deadline, context)
    DevelopSession.openDevelop(function() return LrDevelopController.getEnhancePanelState() ~= nil end)

    local results, remaining = {}, {}
    local counts = { applied = 0, amount_changed = 0, unchanged = 0, skipped = 0, failed = 0 }
    local seen = {}

    for _, entry in ipairs(resolved) do
        local result
        if #remaining > 0 or (context and context:isCanceled())
            or LrDate.currentTime() >= deadline then
            remaining[#remaining + 1] = tostring(entry.id)
        elseif not entry.photo then
            result = { status = "skipped", reason = "photo not found" }
        elseif seen[entry.photo] then
            result = { status = "skipped", reason = "duplicate" }
        else
            if context then context:report(#results, #resolved, entry.photo:getFormattedMetadata("fileName") or tostring(entry.id)) end
            seen[entry.photo] = true
            if DevelopSession.activate(catalog, entry.photo, state) then
                result = enhancePhoto(entry.photo)
                result.id = tostring(entry.photo.localIdentifier)
            else
                result = { status = "skipped", reason = "could not select the photo in Develop" }
            end
        end
        if result then
            result.id = result.id or tostring(entry.id)
            counts[result.status] = counts[result.status] + 1
            results[#results + 1] = result
        end
    end
    if context and #results > 0 then context:report(#results, #resolved, results[#results].id) end
    return results, counts, remaining
end

function DevelopHandler.applyRawDetails(args, context)
    args.photo_ids = requirePhotoIdArray(args.photo_ids, "photo_ids", MAX_DENOISE_PHOTO_IDS)
    if RuntimeSupport.missing(LrDevelopController, RuntimeSupport.rawDetails) then
        error("apply_raw_details needs Lightroom Classic 15.3 or later")
    end
    local catalog = LrApplication.activeCatalog()
    local startedAt = LrDate.currentTime()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)
    local results, counts, remaining
    DevelopSession.run("apply_raw_details", catalog, true, function(state)
        results, counts, remaining = enhanceAll(catalog, resolved, function(photo)
            return rawDetailsPhoto(catalog, photo)
        end, state, startedAt + RAW_DETAILS_TIME_BUDGET_SECONDS, context)
    end)
    local complete = #remaining == 0
    return {
        success = counts.failed == 0 and complete,
        complete = complete,
        applied = counts.applied, unchanged = counts.unchanged,
        skipped = counts.skipped, failed = counts.failed,
        results = results,
        remaining_ids = not complete and remaining or nil,
    }
end

function DevelopHandler.applyDenoise(args, context)
    args.photo_ids = requirePhotoIdArray(args.photo_ids, "photo_ids", MAX_DENOISE_PHOTO_IDS)
    local amount = requireDenoiseAmount(args.amount)
    if args.restore_selection ~= nil and type(args.restore_selection) ~= "boolean" then
        error("restore_selection must be a boolean")
    end
    requireDenoiseSupport()

    local catalog = LrApplication.activeCatalog()
    local startedAt = LrDate.currentTime()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)
    local outcome = DevelopSession.run("apply_denoise", catalog, args.restore_selection ~= false, function(state)
        local results, counts, remaining = enhanceAll(catalog, resolved, function(photo)
            return denoisePhoto(catalog, photo, amount)
        end, state, startedAt + DENOISE_TIME_BUDGET_SECONDS, context)
        return { results = results, counts = counts, remaining = remaining }
    end)
    local results, counts, remaining = outcome.results, outcome.counts, outcome.remaining

    Log.info(string.format(
        "applyDenoise %d%%: %d applied, %d changed, %d unchanged, %d skipped, %d failed, %d not reached",
        amount, counts.applied, counts.amount_changed, counts.unchanged, counts.skipped, counts.failed,
        #remaining))

    local complete = #remaining == 0
    return {
        success = counts.failed == 0 and complete,
        complete = complete,
        applied = counts.applied,
        amount_changed = counts.amount_changed,
        unchanged = counts.unchanged,
        skipped = counts.skipped,
        failed = counts.failed,
        results = results,
        remaining_ids = not complete and remaining or nil,
        seconds = math.floor((LrDate.currentTime() - startedAt) * 10 + 0.5) / 10,
        message = complete
            and "Denoise runs in Lightroom's background; the Activity Center shows progress."
            or string.format(
                "Stopped after %d s to stay within the request timeout; call again with remaining_ids.",
                DENOISE_TIME_BUDGET_SECONDS),
    }
end

local PROCESS_VERSIONS = {
    ["Version 1"] = 1, ["Version 2"] = 2, ["Version 3"] = 3,
    ["Version 4"] = 4, ["Version 5"] = 5, ["Version 6"] = 6,
}

local ProcessVersionLabel = require 'ProcessVersionLabel'

local function currentProcessVersion()
    return ProcessVersionLabel.canonical(LrDevelopController.getProcessVersion())
end

local function storedProcessVersion(catalog, photo)
    local settings
    catalog:withReadAccessDo(function() settings = photo:getDevelopSettings() end)
    return type(settings) == "table" and settings.ProcessVersion or nil
end

local function changeProcessVersion(catalog, photo, version, state)
    DevelopSession.openPhoto(catalog, photo, state)
    local previous = currentProcessVersion()
    local result = { previous_version = previous, new_version = previous }
    result.previous_process_version = storedProcessVersion(catalog, photo)
    if not PROCESS_VERSIONS[previous] then
        result.status, result.reason = "failed", "Lightroom returned an unknown process version"
        return result
    end
    if previous == version then
        result.status = "unchanged"
        return result
    end
    if PROCESS_VERSIONS[version] < PROCESS_VERSIONS[previous] then
        local settings
        catalog:withReadAccessDo(function() settings = photo:getDevelopSettings() end)
        if type(settings) ~= "table" then
            result.status, result.reason = "failed", "Could not check the photo's masks before downgrading"
            return result
        end
        local masks = settings.MaskGroupBasedCorrections
        if masks ~= nil and type(masks) ~= "table" then
            result.status, result.reason = "failed", "Could not read the photo's masks before downgrading"
            return result
        end
        if masks and next(masks) ~= nil then
            result.status = "skipped"
            result.reason = "Process-version downgrades are refused on photos with masks; keep the current version to preserve mask editing"
            return result
        end
    end
    if catalog:getTargetPhoto() ~= photo then
        result.status, result.reason = "failed", "another photo became active before the version change"
        return result
    end
    -- The getter is localized, but the setter requires the English SDK enum.
    local ok, err = LrTasks.pcall(function() LrDevelopController.setProcessVersion(version) end)
    local confirmed = ok and DevelopSession.waitFor(function()
        return catalog:getTargetPhoto() == photo and currentProcessVersion() == version
    end, 5)
    -- On Windows LrC 16.0 the controller can accept the English enum without
    -- changing the photo. Use the photo-scoped SDK only for the two verified
    -- current process versions, from either of them (an older version needs Lightroom's own
    -- settings conversion), and only after proving the first call was a no-op.
    if WIN_ENV and ok and not confirmed and catalog:getTargetPhoto() == photo then
        local runtime = LrApplication.versionTable()
        local rawVersions = { ["Version 5"] = "11.0", ["Version 6"] = "15.4" }
        local currentRaw = storedProcessVersion(catalog, photo)
        if runtime.major == 16 and runtime.minor == 0 and rawVersions[version] and rawVersions[previous]
            and tonumber(result.previous_process_version) == tonumber(rawVersions[previous])
            and tostring(currentRaw) == tostring(result.previous_process_version) then
            ok, err = LrTasks.pcall(function()
                catalog:withWriteAccessDo("Change Process Version", function()
                    photo:applyDevelopSettings({ ProcessVersion = rawVersions[version] })
                    Revision.invalidate(photo)
                end)
            end)
            confirmed = ok and DevelopSession.waitFor(function()
                local raw = storedProcessVersion(catalog, photo)
                return catalog:getTargetPhoto() == photo and tostring(raw) == rawVersions[version]
                    and currentProcessVersion() == version
            end, 5)
            result.method = "photo_settings_fallback"
        end
    end
    if catalog:getTargetPhoto() == photo then result.new_version = currentProcessVersion() end
    result.new_process_version = storedProcessVersion(catalog, photo)
    result.status = confirmed and "changed" or "failed"
    if not confirmed then result.reason = ok and "Lightroom did not confirm the requested version" or tostring(err) end
    return result
end

function DevelopHandler.setProcessVersion(args, context)
    args.photo_ids = requirePhotoIdArray(args.photo_ids, "photo_ids", 100)
    if not PROCESS_VERSIONS[args.version] then error("version must be Version 1 through Version 6") end
    if args.confirm ~= true then error("confirm must be true; changing process versions can change a photo's look") end
    if args.restore_selection ~= nil and type(args.restore_selection) ~= "boolean" then
        error("restore_selection must be a boolean")
    end
    if RuntimeSupport.missing(LrDevelopController, RuntimeSupport.processVersion) then
        error("set_process_version is unavailable in this Lightroom version")
    end
    local catalog = LrApplication.activeCatalog()
    local started = LrDate.currentTime()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)
    return DevelopSession.run("set_process_version", catalog, args.restore_selection ~= false, function(state)
        local results, remaining, seen = {}, {}, {}
        local counts = { changed = 0, unchanged = 0, skipped = 0, failed = 0 }
        for _, entry in ipairs(resolved) do
            local result
            if #remaining > 0 or (context and context:isCanceled()) or LrDate.currentTime() - started >= 240 then
                remaining[#remaining + 1] = tostring(entry.id)
            elseif not entry.photo then
                result = { status = "skipped", reason = "photo not found" }
            elseif seen[entry.photo] then
                result = { status = "skipped", reason = "duplicate" }
            else
                seen[entry.photo] = true
                if context then context:report(#results, #resolved, tostring(entry.id)) end
                local ok, value = LrTasks.pcall(changeProcessVersion, catalog, entry.photo, args.version, state)
                result = ok and value or { status = "failed", reason = tostring(value) }
            end
            if result then
                result.id = tostring(entry.id)
                results[#results + 1] = result
                counts[result.status] = counts[result.status] + 1
            end
        end
        if context and #results > 0 then context:report(#results, #resolved, results[#results].id) end
        local complete = #remaining == 0
        return {
            success = complete and counts.failed == 0, complete = complete,
            changed = counts.changed, unchanged = counts.unchanged, skipped = counts.skipped, failed = counts.failed,
            results = results, remaining_ids = not complete and remaining or nil,
            seconds = math.floor((LrDate.currentTime() - started) * 10 + 0.5) / 10,
        }
    end)
end

local AUTO_TONE_KEYS = {
    "Exposure2012", "Contrast2012", "Highlights2012", "Shadows2012", "Whites2012", "Blacks2012",
    "Vibrance", "Saturation",
}
local AUTO_WHITE_BALANCE_KEYS = { "WhiteBalance", "Temperature", "Tint" }
local AUTO_TIME_BUDGET_SECONDS = 240
local AUTO_SETTLE_TIMEOUT_SECONDS = 8

local function autoValues(catalog, photo, keys)
    local values = {}
    catalog:withReadAccessDo(function()
        local settings = photo:getDevelopSettings()
        for _, key in ipairs(keys) do values[key] = settings[key] end
    end)
    return values
end

local function sameAutoValues(first, second, keys)
    for _, key in ipairs(keys) do
        if first[key] ~= second[key] then return false end
    end
    return true
end

local function autoOperation(catalog, photo, keys, apply)
    local before = autoValues(catalog, photo, keys)
    apply()
    DevelopSession.flushPendingEdits()
    local previous, stable, elapsed = before, 0, 0
    local settled = waitFor(function()
        if catalog:getTargetPhoto() ~= photo then
            error("another photo became active while applying Auto")
        end
        local current = autoValues(catalog, photo, keys)
        stable = sameAutoValues(previous, current, keys) and stable + 0.1 or 0
        previous = current
        elapsed = elapsed + 0.1
        return elapsed >= 2 and stable >= 1 and not sameAutoValues(before, current, keys)
    end, AUTO_SETTLE_TIMEOUT_SECONDS)
    if not settled and stable < 1 then
        return { status = "failed", reason = "Auto settings did not settle; check this photo before retrying" }
    end
    if sameAutoValues(before, previous, keys) then
        return { status = "unchanged", reason = "Auto returned the current settings" }
    end
    return { status = "applied" }
end

local function autoPhoto(catalog, photo, args)
    local changed = false
    if args.tone then
        local result = autoOperation(catalog, photo, AUTO_TONE_KEYS, LrDevelopController.setAutoTone)
        if result.status == "failed" then return result end
        changed = result.status == "applied"
    end
    if args.white_balance then
        local result = autoOperation(catalog, photo, AUTO_WHITE_BALANCE_KEYS, LrDevelopController.setAutoWhiteBalance)
        if result.status == "failed" then return result end
        changed = changed or result.status == "applied"
    end
    return changed and { status = "applied" }
        or { status = "unchanged", reason = "Auto returned the current settings" }
end

function DevelopHandler.applyAutoAdjustments(args)
    args.photo_ids = requirePhotoIdArray(args.photo_ids, "photo_ids", 100)
    for _, name in ipairs({ "tone", "white_balance" }) do
        if args[name] ~= nil and type(args[name]) ~= "boolean" then error(name .. " must be a boolean") end
    end
    if args.tone ~= true and args.white_balance ~= true then
        error("tone or white_balance must be true")
    end
    if args.tone and type(LrDevelopController.setAutoTone) ~= "function"
            or args.white_balance and type(LrDevelopController.setAutoWhiteBalance) ~= "function" then
        error("apply_auto_adjustments needs Lightroom Classic 7.4 or later")
    end
    local catalog = LrApplication.activeCatalog()
    local startedAt = LrDate.currentTime()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)
    return DevelopSession.run("apply_auto_adjustments", catalog, true, function(state)
        local results, remaining, seen = {}, {}, {}
        local counts = { applied = 0, unchanged = 0, skipped = 0, failed = 0 }
        for _, entry in ipairs(resolved) do
            local result
            if #remaining > 0 or LrDate.currentTime() - startedAt >= AUTO_TIME_BUDGET_SECONDS then
                remaining[#remaining + 1] = tostring(entry.id)
            elseif not entry.photo then
                result = { status = "skipped", reason = "photo not found" }
            elseif seen[entry.photo] then
                result = { status = "skipped", reason = "duplicate" }
            else
                seen[entry.photo] = true
                local ok, outcome = LrTasks.pcall(function()
                    DevelopSession.openPhoto(catalog, entry.photo, state)
                    return autoPhoto(catalog, entry.photo, args)
                end)
                result = ok and outcome or { status = "failed", reason = tostring(outcome) }
            end
            if result then
                result.id = tostring(entry.id)
                counts[result.status] = counts[result.status] + 1
                results[#results + 1] = result
            end
        end
        return {
            success = counts.failed == 0 and #remaining == 0,
            complete = #remaining == 0,
            applied = counts.applied,
            unchanged = counts.unchanged,
            skipped = counts.skipped,
            failed = counts.failed,
            results = results,
            remaining_ids = #remaining > 0 and remaining or nil,
        }
    end)
end

local RESET_VERIFY_SECONDS = 3
local RESET_CROP_DEFAULTS = { 0, 0, 1, 1, 0 } -- in CROP_KEYS order
-- Settings a reset returns to the same value on every photo. Lens profile,
-- Detail, white balance and camera profile depend on the camera or Raw
-- Defaults, so they are not checked.
local RESET_CHECKED_DEFAULTS = {
    { "PerspectiveUpright", 0 }, { "PerspectiveVertical", 0 }, { "PerspectiveHorizontal", 0 },
    { "PerspectiveRotate", 0 }, { "PerspectiveScale", 100 }, { "PerspectiveAspect", 0 },
    { "PerspectiveX", 0 }, { "PerspectiveY", 0 },
    { "Exposure2012", 0 }, { "Contrast2012", 0 }, { "Highlights2012", 0 }, { "Shadows2012", 0 },
    { "Whites2012", 0 }, { "Blacks2012", 0 }, { "Texture", 0 }, { "Clarity2012", 0 }, { "Dehaze", 0 },
    { "Vibrance", 0 }, { "Saturation", 0 }, { "ConvertToGrayscale", false },
}
local RESET_REPORT_ORDER = { "Crop" }
for _, checked in ipairs(RESET_CHECKED_DEFAULTS) do RESET_REPORT_ORDER[#RESET_REPORT_ORDER + 1] = checked[1] end
RESET_REPORT_ORDER[#RESET_REPORT_ORDER + 1] = "Masks"

-- Name -> value of each checked setting that is not at its reset default.
local function resetLeftovers(catalog, photo)
    local leftovers = {}
    catalog:withReadAccessDo(function()
        local settings = photo:getDevelopSettings()
        if type(settings) ~= "table" then return end
        local cropped = settings.HasCrop == true
        local crop = { tostring(settings.HasCrop) }
        for i, key in ipairs(CROP_KEYS) do
            local value = settings[key]
            crop[#crop + 1] = tostring(value)
            if value ~= nil and value ~= RESET_CROP_DEFAULTS[i] then cropped = true end
        end
        if cropped then leftovers.Crop = table.concat(crop, ",") end
        for _, checked in ipairs(RESET_CHECKED_DEFAULTS) do
            local value = settings[checked[1]]
            if value ~= nil and value ~= checked[2] then leftovers[checked[1]] = value end
        end
        local masks = settings.MaskGroupBasedCorrections
        if type(masks) == "table" and next(masks) ~= nil then leftovers.Masks = true end
    end)
    return leftovers
end

-- A setting the reset left at its previous value. One that moved to another
-- non-default value took the user's Raw Defaults and counts as reset.
local function keptSettings(before, after)
    local kept = {}
    for _, name in ipairs(RESET_REPORT_ORDER) do
        if before[name] ~= nil and before[name] == after[name] then kept[#kept + 1] = name end
    end
    return kept
end

local function resetAndWait(catalog, photo, before)
    LrDevelopController.resetAllDevelopAdjustments()
    DevelopSession.flushPendingEdits()
    local kept = {}
    if next(before) == nil then return kept end
    waitFor(function()
        kept = keptSettings(before, resetLeftovers(catalog, photo))
        return #kept == 0
    end, RESET_VERIFY_SECONDS)
    return kept
end

local function resetPhoto(catalog, photo, state)
    local before = resetLeftovers(catalog, photo)
    local kept = resetAndWait(catalog, photo, before)
    if #kept > 0 then
        -- a stale Develop target takes the call and changes nothing
        DevelopSession.openPhoto(catalog, photo, state)
        kept = resetAndWait(catalog, photo, before)
    end
    if #kept == 0 then return { status = "reset" } end
    return { status = "unchanged", reason = "Lightroom kept " .. table.concat(kept, ", ") }
end

function DevelopHandler.resetDevelopAdjustments(args, context)
    args.photo_ids = requirePhotoIdArray(args.photo_ids, "photo_ids", 100)
    if args.confirm ~= true then error("confirm must be true to reset all develop adjustments") end
    if type(LrDevelopController.resetAllDevelopAdjustments) ~= "function" then
        error("Lightroom does not support resetAllDevelopAdjustments")
    end
    local catalog = LrApplication.activeCatalog()
    local startedAt = LrDate.currentTime()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)
    return DevelopSession.run("reset_develop_adjustments", catalog, true, function(state)
        local results, remaining, seen = {}, {}, {}
        local counts = { reset = 0, unchanged = 0, skipped = 0, failed = 0 }
        for _, entry in ipairs(resolved) do
            local result
            if #remaining > 0 or (context and context:isCanceled())
                or LrDate.currentTime() - startedAt >= 240 then
                remaining[#remaining + 1] = tostring(entry.id)
            elseif not entry.photo then
                result = { status = "skipped", reason = "photo not found" }
            elseif seen[entry.photo] then
                result = { status = "skipped", reason = "duplicate" }
            else
                seen[entry.photo] = true
                if context then context:report(#results, #resolved, tostring(entry.id)) end
                local ok, outcome = LrTasks.pcall(function()
                    DevelopSession.openPhoto(catalog, entry.photo, state)
                    if LrDate.currentTime() - startedAt >= 240 or (context and context:isCanceled()) then
                        return false
                    end
                    return resetPhoto(catalog, entry.photo, state)
                end)
                if ok and outcome == false then
                    remaining[#remaining + 1] = tostring(entry.id)
                else
                    result = ok and outcome or { status = "failed", reason = tostring(outcome) }
                    result.id = tostring(entry.photo.localIdentifier)
                end
            end
            if result then
                result.id = result.id or tostring(entry.id)
                counts[result.status] = counts[result.status] + 1
                results[#results + 1] = result
            end
        end
        if context and #results > 0 then context:report(#results, #resolved, results[#results].id) end
        local complete = #remaining == 0
        return {
            success = counts.failed == 0 and counts.unchanged == 0 and complete,
            complete = complete,
            reset = counts.reset,
            unchanged = counts.unchanged,
            skipped = counts.skipped,
            failed = counts.failed,
            results = results,
            remaining_ids = not complete and remaining or nil,
            seconds = math.floor((LrDate.currentTime() - startedAt) * 10 + 0.5) / 10,
        }
    end)
end

return DevelopHandler
