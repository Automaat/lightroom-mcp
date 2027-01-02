local MaskCurves = require 'MaskCurves'
local MaskPointColors = require 'MaskPointColors'

local RuntimeSupport = {}

RuntimeSupport.masks = { "getAllMasks", "selectMask", "selectMaskTool" }
RuntimeSupport.denoise = { "getEnhancePanelState", "setEnhance", "changeDenoiseAmount" }
RuntimeSupport.processVersion = { "getProcessVersion", "setProcessVersion" }
RuntimeSupport.curves = { "getSelectedMask", "setValue", "getValue" }
local swatchCalls = {
    "stopTracking", "getValue", "getSelectedPointColorSwatchIndex", "selectPointColorSwatch",
    "addPointColorSwatch", "updateSelectedPointColorSwatch", "deletePointColorSwatch",
}

RuntimeSupport.pointColor = { "getSelectedMask" }
local globalCalls = { "getProcessVersion" }
for _, name in ipairs(swatchCalls) do
    table.insert(RuntimeSupport.pointColor, name)
    table.insert(globalCalls, name)
end

function RuntimeSupport.missing(api, calls)
    for _, name in ipairs(calls) do
        if type(api[name]) ~= "function" then return name end
    end
end

local function callsAvailable(api, calls)
    local missing = RuntimeSupport.missing(api, calls)
    if missing then return { available = false, reason = "missing_call", call = missing } end
    return { available = true }
end

local function check(version, major, minor, api, calls)
    if type(version.major) ~= "number" or type(version.minor) ~= "number" then
        return { available = false, reason = "unknown_version" }
    end
    if version.major < major or (version.major == major and version.minor < minor) then
        return { available = false, reason = "requires_lightroom", minimum = major .. "." .. minor }
    end
    return callsAvailable(api, calls)
end

function RuntimeSupport.spots(version, controller)
    return check(version, 14, 1, controller, {
        "getAllSpots", "getSelectedTool", "selectTool", "goToRemove",
        "setSelectedSpotIndex", "getSelectedSpotIndex", "getSelectedSpotParams",
        "setSelectedSpotParams", "deleteSelectedSpot",
    })
end

-- Dust has no SDK call: remove_dust writes FilterList, so each build needs a
-- live check before it is listed here.
RuntimeSupport.DUST_TESTED_BUILD = "16.1.0 build 202612111216"

function RuntimeSupport.dust(version)
    local tested = MAC_ENV == true and not WIN_ENV and version.major == 16 and version.minor == 1
        and version.revision == 0 and version.build == 202612111216
    local support = tested and { available = true } or { available = false, reason = "untested_version" }
    support.tested_versions = { RuntimeSupport.DUST_TESTED_BUILD }
    support.photo_requirements = { process_versions = { "15.4" } }
    return support
end

function RuntimeSupport.globalPointColor(version, controller)
    local support = check(version, MaskPointColors.MINIMUM_MAJOR, MaskPointColors.MINIMUM_MINOR, controller, globalCalls)
    support.photo_requirements = { minimum_process_version_label = "Version 3" }
    return support
end

function RuntimeSupport.lensBlur(version, controller)
    return check(version, 13, 3, controller, {
        "getProcessVersion", "getValue", "getRange", "setValue",
        "getSelectedLensBlurBokeh", "setLensBlurBokeh", "stopTracking",
    })
end

function RuntimeSupport.features(version, controller, catalog, selection)
    local masks = check(version, 11, 0, controller, RuntimeSupport.masks)
    local function maskFeature(rules, calls)
        if not masks.available then return masks end
        return check(version, rules.MINIMUM_MAJOR, rules.MINIMUM_MINOR, controller, calls)
    end
    local lensBlur = RuntimeSupport.lensBlur(version, controller)
    lensBlur.photo_requirements = { minimum_process_version_label = "Version 3" }
    local denoise = check(version, 15, 0, controller, RuntimeSupport.denoise)
    denoise.photo_requirements = { denoise_enabled = true }
    return {
        list_masks = masks,
        mask_curves = maskFeature(MaskCurves, RuntimeSupport.curves),
        point_color = RuntimeSupport.globalPointColor(version, controller),
        mask_point_color = maskFeature(MaskPointColors, RuntimeSupport.pointColor),
        delete_empty_masks = check(version, 14, 0, catalog, { "deleteAllEmptyMasks" }),
        remove_photos_from_catalog = check(version, 14, 3, selection, { "removeFromCatalog" }),
        spots = RuntimeSupport.spots(version, controller),
        remove_dust = RuntimeSupport.dust(version),
        lens_blur = lensBlur,
        apply_denoise = denoise,
        set_process_version = callsAvailable(controller, RuntimeSupport.processVersion),
        create_virtual_copies = callsAvailable(catalog, { "createVirtualCopies" }),
    }
end

return RuntimeSupport
