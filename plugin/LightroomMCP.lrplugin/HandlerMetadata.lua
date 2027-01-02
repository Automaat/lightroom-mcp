local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local CatalogWrite = require 'CatalogWrite'
local KeywordTree = require 'KeywordTree'
local MaskState = require 'MaskState'
local PhotoSummary = require 'PhotoSummary'
local PhotoLookup = require 'PhotoLookup'
local SmartPreviews = require 'HandlerSmartPreviews'
local Log = require 'Log'

local MetadataHandler = {}

-- Fields read for every photo in two batched calls instead of one SDK getter
-- each (about 46 per photo). Virtual copy and stack details stay per photo:
-- they are read only for the photos that have them.
local RAW_KEYS = {
    'keywords', 'gps', 'gpsAltitude', 'isVirtualCopy', 'isInStackInFolder',
    'path', 'rating', 'colorNameForLabel', 'pickStatus', 'fileFormat',
}
local REVISION_KEYS = PhotoSummary.revisionKeys(RAW_KEYS)
local FORMATTED_KEYS = {
    'fileName', 'title', 'caption', 'headline',
    'dateTimeOriginal', 'dateTimeDigitized', 'cameraMake', 'cameraModel', 'cameraSerialNumber',
    'lens', 'isoSpeedRating', 'focalLength', 'focalLength35mm', 'aperture', 'shutterSpeed',
    'exposureBias', 'exposureProgram', 'meteringMode', 'flash', 'dimensions', 'fileSize',
    'artist', 'software',
    'location', 'city', 'stateProvince', 'country', 'isoCountryCode',
    'creator', 'copyright', 'copyrightState', 'rightsUsageTerms', 'copyrightInfoUrl', 'creatorUrl',
}
-- Lightroom before 13.2 throws on these keys, so they get their own guarded
-- batch. When it fails, readPhotoMetadata reads each photo and key under its
-- own guard instead, so one failing read loses only its own field.
local ACCESSIBILITY_KEYS = { 'altTextAccessibility', 'extDescrAccessibility' }

local function accessibilityTexts(catalog, photos)
    local ok, values = LrTasks.pcall(function()
        return catalog:batchGetRawMetadata(photos, ACCESSIBILITY_KEYS)
    end)
    if ok and values then return values end
    return nil
end

local function guardedAccessibility(photo)
    local values = {}
    for _, key in ipairs(ACCESSIBILITY_KEYS) do
        local ok, value = LrTasks.pcall(function() return photo:getRawMetadata(key) end)
        if ok then values[key] = value end
    end
    return values
end

local function nonEmptyText(value)
    if value ~= "" then return value end
    return nil
end

-- Return the group only when it carries at least one value, so empty IPTC
-- sections are omitted from the response (consistent with the gps group)
-- instead of surfacing a table full of empty strings.
local function nonEmptyGroup(fields)
    for _, v in pairs(fields) do
        if v ~= nil and v ~= "" then return fields end
    end
    return nil
end

local function hslDevelopSettings(developSettings)
    return nonEmptyGroup({
        SaturationAdjustmentRed = developSettings.SaturationAdjustmentRed,
        SaturationAdjustmentOrange = developSettings.SaturationAdjustmentOrange,
        SaturationAdjustmentYellow = developSettings.SaturationAdjustmentYellow,
        SaturationAdjustmentGreen = developSettings.SaturationAdjustmentGreen,
        SaturationAdjustmentAqua = developSettings.SaturationAdjustmentAqua,
        SaturationAdjustmentBlue = developSettings.SaturationAdjustmentBlue,
        SaturationAdjustmentPurple = developSettings.SaturationAdjustmentPurple,
        SaturationAdjustmentMagenta = developSettings.SaturationAdjustmentMagenta,
        HueAdjustmentRed = developSettings.HueAdjustmentRed,
        HueAdjustmentOrange = developSettings.HueAdjustmentOrange,
        HueAdjustmentYellow = developSettings.HueAdjustmentYellow,
        HueAdjustmentGreen = developSettings.HueAdjustmentGreen,
        HueAdjustmentAqua = developSettings.HueAdjustmentAqua,
        HueAdjustmentBlue = developSettings.HueAdjustmentBlue,
        HueAdjustmentPurple = developSettings.HueAdjustmentPurple,
        HueAdjustmentMagenta = developSettings.HueAdjustmentMagenta,
        LuminanceAdjustmentRed = developSettings.LuminanceAdjustmentRed,
        LuminanceAdjustmentOrange = developSettings.LuminanceAdjustmentOrange,
        LuminanceAdjustmentYellow = developSettings.LuminanceAdjustmentYellow,
        LuminanceAdjustmentGreen = developSettings.LuminanceAdjustmentGreen,
        LuminanceAdjustmentAqua = developSettings.LuminanceAdjustmentAqua,
        LuminanceAdjustmentBlue = developSettings.LuminanceAdjustmentBlue,
        LuminanceAdjustmentPurple = developSettings.LuminanceAdjustmentPurple,
        LuminanceAdjustmentMagenta = developSettings.LuminanceAdjustmentMagenta,
    })
end

local SDK_DEVELOP_GROUPS = {
    { field = "lens", keys = { "LensProfileEnable", "LensManualDistortionAmount" } },
    {
        field = "transform",
        keys = {
            "PerspectiveUpright",
            "PerspectiveVertical",
            "PerspectiveHorizontal",
            "PerspectiveRotate",
            "PerspectiveScale",
            "PerspectiveAspect",
        },
    },
    { field = "crop", keys = { "CropTop", "CropLeft", "CropBottom", "CropRight", "CropAngle" } },
    {
        field = "detail",
        keys = {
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
        },
    },
    {
        field = "effects",
        keys = {
            "PostCropVignetteAmount",
            "PostCropVignetteMidpoint",
            "PostCropVignetteRoundness",
            "PostCropVignetteFeather",
            "PostCropVignetteStyle",
            "GrainAmount",
            "GrainSize",
            "GrainFrequency",
        },
    },
    {
        field = "parametricSplits",
        keys = { "ParametricShadowSplit", "ParametricMidtoneSplit", "ParametricHighlightSplit" },
    },
    {
        field = "extended", -- LensProfileSetup and AutoLateralCA are read in lensProfile
        keys = {
            "CameraProfile",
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
        },
    },
}

-- Lens Corrections values Lightroom saves: the profile in use, its scales and
-- automatic chromatic aberration. set_develop_settings writes only
-- LensProfileSetup and AutoLateralCA of these.
local READ_ONLY_DEVELOP_GROUPS = {
    {
        field = "lensProfile",
        keys = {
            "LensProfileSetup", "LensProfileName", "LensProfileFilename", "LensProfileDigest",
            "LensProfileIsEmbedded", "LensProfileDistortionScale", "LensProfileVignettingScale", "AutoLateralCA",
        },
    },
}

-- Saved Guided Upright guides, read only: how many are in use, each as
-- "x1,y1,x2,y2" in the unrotated stored frame (not as displayed), and whether
-- Lightroom saved the Guided correction for them. Omitted without guides.
-- Bracket access keeps these out of the settable-key list a Jest test scans.
local function uprightGroup(developSettings)
    local count = developSettings["UprightFourSegmentsCount"]
    if type(count) ~= "number" or count < 1 then return nil end
    local guides = {}
    for i = 0, math.min(count, 4) - 1 do
        local segment = developSettings["UprightFourSegments_" .. i]
        if type(segment) == "string" then guides[#guides + 1] = segment end
    end
    return {
        guideCount = count,
        guides = guides,
        guidedCorrection = type(developSettings["UprightTransform_5"]) == "string",
    }
end

local function addSdkDevelopGroups(target, developSettings)
    for _, groups in ipairs({ SDK_DEVELOP_GROUPS, READ_ONLY_DEVELOP_GROUPS }) do
        for _, group in ipairs(groups) do
            local values = {}
            for _, key in ipairs(group.keys) do
                values[key] = developSettings[key]
            end
            target[group.field] = nonEmptyGroup(values)
        end
    end
    target.upright = uprightGroup(developSettings)
    return target
end

local function photoIds(photos)
    if not photos or #photos == 0 then return nil end
    local ids = {}
    for i, photo in ipairs(photos) do
        ids[i] = photo.localIdentifier
    end
    return ids
end

local function virtualCopyMetadata(photo, isVirtualCopy)
    if isVirtualCopy then
        local master = photo:getRawMetadata('masterPhoto')
        return nonEmptyGroup({ masterPhotoId = master and master.localIdentifier })
    end
    return nonEmptyGroup({ copyIds = photoIds(photo:getRawMetadata('virtualCopies')) })
end

local function stackMetadata(photo, isInStack)
    if not isInStack then return nil end
    local top = photo:getRawMetadata('topOfStackInFolderContainingPhoto')
    return nonEmptyGroup({
        position = photo:getRawMetadata('stackPositionInFolder'),
        isCollapsed = photo:getRawMetadata('stackInFolderIsCollapsed'),
        topPhotoId = top and top.localIdentifier,
        memberIds = photoIds(photo:getRawMetadata('stackInFolderMembers')),
    })
end

-- develop_groups names the SDK groups by field, plus basic (white balance and
-- Basic sliders) and toneCurve (point and parametric curves).
local TOP_LEVEL_GROUP = {
    whiteBalance = "basic", temperature = "basic", tint = "basic", exposure = "basic", contrast = "basic",
    highlights = "basic", shadows = "basic", whites = "basic", blacks = "basic", texture = "basic",
    clarity = "basic", dehaze = "basic", vibrance = "basic", saturation = "basic", convertToGrayscale = "basic",
    toneCurveName = "toneCurve", toneCurve = "toneCurve", toneCurveRed = "toneCurve",
    toneCurveGreen = "toneCurve", toneCurveBlue = "toneCurve", parametricShadows = "toneCurve",
    parametricDarks = "toneCurve", parametricLights = "toneCurve", parametricHighlights = "toneCurve",
    parametricSplits = "toneCurve",
}
local DEVELOP_GROUP_NAMES = {
    basic = true, toneCurve = true, hsl = true, lens = true, lensProfile = true, transform = true,
    crop = true, upright = true, detail = true, effects = true,
}

local function keepDevelopGroups(developSettings, groups)
    if not groups then return developSettings end
    local kept = {}
    for key, value in pairs(developSettings) do
        if groups[TOP_LEVEL_GROUP[key] or key] then kept[key] = value end
    end
    return kept
end

local function readPhotoMetadata(photo, sections, r, f, a, pathOfKeyword)
    -- `keywords` stays leaf names; `keywordPaths` is the same list as
    -- full parent-first paths, which is what tells two keywords of the
    -- same name apart ("Orientation|portrait" vs "Type|portrait").
    -- A keyword's path is built once per call, however many photos share it.
    local keywords = {}
    local keywordPaths = {}
    for _, kw in ipairs(r.keywords or {}) do
        local path = pathOfKeyword[kw]
        if not path then
            path = KeywordTree.pathOf(kw)
            pathOfKeyword[kw] = path
        end
        table.insert(keywords, kw:getName())
        table.insert(keywordPaths, path)
    end

    -- Get develop settings once, for whichever sections need them.
    local settings = (sections.developSettings or sections.masks) and photo:getDevelopSettings() or nil
    local developSettings = sections.developSettings and settings or nil

    -- GPS is a raw {latitude, longitude} table; omit the group when absent
    -- or when present but carrying no coordinates.
    local gps = r.gps
    local gpsData = nil
    if gps then
        gpsData = nonEmptyGroup({
            latitude = gps.latitude,
            longitude = gps.longitude,
            altitude = r.gpsAltitude,
        })
    end

    local isVirtualCopy = r.isVirtualCopy == true
    return {
        id = photo.localIdentifier,
        isVirtualCopy = isVirtualCopy,
        virtualCopy = virtualCopyMetadata(photo, isVirtualCopy),
        stack = stackMetadata(photo, r.isInStackInFolder),
        path = sections.includePath and r.path or nil,
        filename = f.fileName,
        rating = r.rating,
        colorLabel = r.colorNameForLabel,
        pickStatus = r.pickStatus,
        keywords = keywords,
        keywordPaths = keywordPaths,
        -- Title / caption / headline (IPTC content description).
        title = f.title,
        caption = f.caption,
        headline = f.headline,
        accessibility = nonEmptyGroup({
            alt_text = nonEmptyText(a.altTextAccessibility),
            extended_description = nonEmptyText(a.extDescrAccessibility),
        }),
        -- EXIF capture data.
        dateTimeOriginal = f.dateTimeOriginal,
        dateTimeDigitized = f.dateTimeDigitized,
        cameraMake = f.cameraMake,
        cameraModel = f.cameraModel,
        cameraSerialNumber = f.cameraSerialNumber,
        lens = f.lens,
        isoSpeedRating = f.isoSpeedRating,
        focalLength = f.focalLength,
        focalLength35mm = f.focalLength35mm,
        aperture = f.aperture,
        shutterSpeed = f.shutterSpeed,
        exposureBias = f.exposureBias,
        exposureProgram = f.exposureProgram,
        meteringMode = f.meteringMode,
        flash = f.flash,
        dimensions = f.dimensions,
        fileSize = f.fileSize,
        fileFormat = r.fileFormat,
        artist = f.artist,
        software = f.software,
        gps = gpsData,
        -- IPTC location ("Sublocation" is the SDK `location` field).
        location = nonEmptyGroup({
            sublocation = f.location,
            city = f.city,
            stateProvince = f.stateProvince,
            country = f.country,
            isoCountryCode = f.isoCountryCode,
        }),
        copyright = nonEmptyGroup({
            creator = f.creator,
            notice = f.copyright,
            status = f.copyrightState,
            rightsUsageTerms = f.rightsUsageTerms,
            infoUrl = f.copyrightInfoUrl,
            creatorUrl = f.creatorUrl,
        }),
        developSettings = developSettings and keepDevelopGroups(addSdkDevelopGroups({
            whiteBalance = developSettings.WhiteBalance,
            temperature = developSettings.Temperature,
            tint = developSettings.Tint,
            incrementalTemperature = developSettings.IncrementalTemperature,
            incrementalTint = developSettings.IncrementalTint,
            exposure = developSettings.Exposure2012,
            contrast = developSettings.Contrast2012,
            highlights = developSettings.Highlights2012,
            shadows = developSettings.Shadows2012,
            whites = developSettings.Whites2012,
            blacks = developSettings.Blacks2012,
            texture = developSettings.Texture,
            clarity = developSettings.Clarity2012,
            dehaze = developSettings.Dehaze,
            vibrance = developSettings.Vibrance,
            saturation = developSettings.Saturation,
            hsl = hslDevelopSettings(developSettings),
            convertToGrayscale = developSettings.ConvertToGrayscale,
            toneCurveName = developSettings.ToneCurveName2012,
            toneCurve = developSettings.ToneCurvePV2012,
            toneCurveRed = developSettings.ToneCurvePV2012Red,
            toneCurveGreen = developSettings.ToneCurvePV2012Green,
            toneCurveBlue = developSettings.ToneCurvePV2012Blue,
            parametricShadows = developSettings.ParametricShadows,
            parametricDarks = developSettings.ParametricDarks,
            parametricLights = developSettings.ParametricLights,
            parametricHighlights = developSettings.ParametricHighlights,
        }, developSettings), sections.developGroups),
        masks = sections.masks and MaskState.summarize(settings) or nil,
    }
end

local MAX_METADATA_PHOTO_IDS = 100
local READ_CHUNK_SIZE = 20

function MetadataHandler.getPhotoMetadata(args)
    if (args.photo_id ~= nil) == (args.photo_ids ~= nil) then
        error("Give exactly one of photo_id or photo_ids")
    end
    if args.photo_ids ~= nil and (type(args.photo_ids) ~= "table"
        or #args.photo_ids == 0 or #args.photo_ids > MAX_METADATA_PHOTO_IDS) then
        error("photo_ids must contain 1 to 100 photo IDs or file paths")
    end

    local revision = args.include_revision == true
    -- Legacy metadata reads include paths. Saved identities omit them by default.
    local sections = { includePath = args.include_path == true or (args.include_path == nil and not revision) }
    for _, section in ipairs(args.sections or {}) do
        if section ~= "developSettings" and section ~= "masks" and section ~= "availability" then
            error("Unknown sections entry: " .. tostring(section))
        end
        sections[section] = true
    end
    if args.develop_groups ~= nil then
        if type(args.develop_groups) ~= "table" or #args.develop_groups == 0 then
            error("develop_groups must name at least one group")
        end
        sections.developGroups = {}
        for _, group in ipairs(args.develop_groups) do
            if not DEVELOP_GROUP_NAMES[group] then error("Unknown develop_groups entry: " .. tostring(group)) end
            sections.developGroups[group] = true
        end
        sections.developSettings = true
    end

    local catalog = LrApplication.activeCatalog()
    local catalogId = revision and PhotoSummary.catalogId(catalog) or nil
    -- Path resolution runs yielding catalog queries, outside the read gate.
    local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids or { args.photo_id })
    if args.photo_id ~= nil and not resolved[1].photo then
        error("Photo not found: " .. tostring(args.photo_id))
    end

    -- Batched reads run outside the read gate, as in PhotoSummary.
    local found = {}
    for _, entry in ipairs(resolved) do
        if entry.photo then found[#found + 1] = entry.photo end
    end
    local raw, formatted, accessibility = {}, {}, nil
    if #found > 0 then
        raw = catalog:batchGetRawMetadata(found, revision and REVISION_KEYS or RAW_KEYS) or {}
        formatted = catalog:batchGetFormattedMetadata(found, FORMATTED_KEYS) or {}
        accessibility = accessibilityTexts(catalog, found)
    end

    -- Read in short gates with a yield between them: one gate over 100 raw
    -- photos can outlast the server timeout while Lightroom is busy writing
    -- XMP, and nothing else in the plug-in (pings included) runs meanwhile.
    local photos, missing = {}, {}
    local availability = {}
    if sections.availability then
        for _, photo in ipairs(found) do
            availability[photo] = availability[photo] or SmartPreviews.availability(photo, raw[photo] or {})
            if not sections.includePath then availability[photo].smartPreviewInfo = nil end
        end
    end
    local pathOfKeyword = {}
    for start = 1, #resolved, READ_CHUNK_SIZE do
        if start > 1 and LrTasks.yield then LrTasks.yield() end
        catalog:withReadAccessDo(function()
            for i = start, math.min(start + READ_CHUNK_SIZE - 1, #resolved) do
                local entry = resolved[i]
                local photo = entry.photo
                if photo then
                    photos[#photos + 1] = readPhotoMetadata(photo, sections, raw[photo] or {},
                        formatted[photo] or {},
                        accessibility and (accessibility[photo] or {}) or guardedAccessibility(photo), pathOfKeyword)
                    photos[#photos].availability = availability[photo]
                    if revision then PhotoSummary.addRevision(photos[#photos], raw[photo] or {}) end
                else
                    missing[#missing + 1] = tostring(entry.id)
                end
            end
        end)
    end

    if args.photo_id ~= nil then
        Log.info("Retrieved metadata for photo: " .. tostring(args.photo_id))
        photos[1].catalog_id = catalogId
        return photos[1]
    end
    Log.info(string.format("Retrieved metadata for %d photos (%d ids not found)", #photos, #missing))
    return { photos = photos, missing = missing, catalog_id = catalogId }
end

local function requireCoordinate(value, name, limit)
    -- Comparing a string to a number raises a raw Lua type error that leaks
    -- the handler's file and line to the client, so check the type first.
    if type(value) ~= "number" or value ~= value or value < -limit or value > limit then
        error(string.format("%s must be a number between -%d and %d", name, limit, limit))
    end
end

-- Bounds the schema enforces too; also rule out Infinity, which JSON carries
-- to the plugin as null and would otherwise drop silently.
local MIN_ALTITUDE = -20000
local MAX_ALTITUDE = 100000

-- Writes a GPS position (decimal degrees) to photos, replacing any position
-- they already have. Altitude is only touched when given or cleared.
function MetadataHandler.setGps(args, context)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end
    requireCoordinate(args.latitude, "latitude", 90)
    requireCoordinate(args.longitude, "longitude", 180)
    if args.altitude ~= nil and (type(args.altitude) ~= "number" or args.altitude ~= args.altitude
        or args.altitude < MIN_ALTITUDE or args.altitude > MAX_ALTITUDE) then
        error(string.format("altitude must be a number between %d and %d (metres)",
            MIN_ALTITUDE, MAX_ALTITUDE))
    end
    if args.clear_altitude ~= nil and type(args.clear_altitude) ~= "boolean" then
        error("clear_altitude must be a boolean")
    end
    local clearAltitude = args.clear_altitude == true
    if clearAltitude and args.altitude ~= nil then
        error("altitude and clear_altitude cannot be used together")
    end

    local catalog = LrApplication.activeCatalog()
    local updatedCount = 0
    local missingIds = {}
    local missingCount = 0

    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)

    local progress = CatalogWrite.chunked(catalog, "Set GPS", resolved, function(entry)
        if entry.photo then
            entry.photo:setRawMetadata('gps', {
                latitude = args.latitude,
                longitude = args.longitude,
            })
            if args.altitude ~= nil then
                entry.photo:setRawMetadata('gpsAltitude', args.altitude)
            elseif clearAltitude then
                entry.photo:setRawMetadata('gpsAltitude', nil)
            end
            updatedCount = updatedCount + 1
        else
            missingCount = missingCount + 1
            missingIds[missingCount] = tostring(entry.id)
        end
    end, context)

    Log.info(string.format("Set GPS to %s, %s for %d photos",
        tostring(args.latitude), tostring(args.longitude), updatedCount))

    return {
        success = true,
        updated = updatedCount,
        missing = missingIds,
        cancelled = progress.cancelled or nil,
    }
end

-- Tool argument -> SDK field, in the order get_photo_metadata reports them.
-- "Sublocation" is the SDK `location` field.
local LOCATION_FIELDS = {
    { arg = "sublocation", key = "location" },
    { arg = "city", key = "city" },
    { arg = "state_province", key = "stateProvince" },
    { arg = "country", key = "country" },
    { arg = "iso_country_code", key = "isoCountryCode" },
}

-- Writes the IPTC location fields of photos. Fields left out are unchanged;
-- an empty string clears a field. GPS is set_gps's job and is not touched.
function MetadataHandler.setLocation(args, context)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local changes = {}
    for _, field in ipairs(LOCATION_FIELDS) do
        local value = args[field.arg]
        if value ~= nil then
            if type(value) ~= "string" then
                error(field.arg .. " must be a string")
            end
            -- An empty string is passed through: it is what clears the
            -- field. Lightroom stores nil on these fields as the text "nil".
            changes[#changes + 1] = { arg = field.arg, key = field.key, value = value }
        end
    end
    if #changes == 0 then
        error("give at least one of sublocation, city, state_province, country, iso_country_code")
    end

    local catalog = LrApplication.activeCatalog()
    local updatedCount = 0
    local missingIds = {}
    local missingCount = 0

    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)

    local progress = CatalogWrite.chunked(catalog, "Set Location", resolved, function(entry)
        if entry.photo then
            for _, change in ipairs(changes) do
                entry.photo:setRawMetadata(change.key, change.value)
            end
            updatedCount = updatedCount + 1
        else
            missingCount = missingCount + 1
            missingIds[missingCount] = tostring(entry.id)
        end
    end, context)

    local fields = {}
    for i, change in ipairs(changes) do fields[i] = change.arg end

    Log.info(string.format("Set location (%s) for %d photos", table.concat(fields, ", "), updatedCount))

    return {
        success = true,
        updated = updatedCount,
        fields = fields,
        missing = missingIds,
        cancelled = progress.cancelled or nil,
    }
end

-- Tool argument -> SDK field, in the order get_photo_metadata reports them.
local TEXT_FIELDS = {
    { arg = "title", key = "title" },
    { arg = "caption", key = "caption" },
    { arg = "headline", key = "headline" },
    { arg = "creator", key = "creator" },
    { arg = "copyright", key = "copyright" },
    { arg = "rights_usage_terms", key = "rightsUsageTerms" },
    { arg = "copyright_info_url", key = "copyrightInfoUrl" },
    { arg = "creator_url", key = "creatorUrl" },
    { arg = "alt_text", key = "altTextAccessibility", accessibility = true },
    { arg = "extended_description", key = "extDescrAccessibility", accessibility = true },
}

-- Writes IPTC description and rights fields of photos. Fields left out are
-- unchanged; an empty string clears a field. Copyright status is left out on
-- purpose: Lightroom accepted "copyrighted" for copyrightState but rolled the
-- whole write back for "unknown" and "public domain", after reporting success.
function MetadataHandler.setMetadata(args, context)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local changes = {}
    local fields = {}
    for _, field in ipairs(TEXT_FIELDS) do
        local value = args[field.arg]
        if value ~= nil then
            if type(value) ~= "string" then
                error(field.arg .. " must be a string")
            end
            -- An empty string is passed through: it is what clears the
            -- field. Lightroom stores nil on these fields as the text "nil".
            changes[#changes + 1] = { key = field.key, value = value, accessibility = field.accessibility }
            fields[#fields + 1] = field.arg
        end
    end

    if #changes == 0 then
        error("give at least one of title, caption, headline, creator, copyright, rights_usage_terms, "
            .. "copyright_info_url, creator_url, alt_text, extended_description")
    end

    local catalog = LrApplication.activeCatalog()
    local updatedCount = 0
    local missingIds = {}
    local missingCount = 0

    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)

    for _, entry in ipairs(resolved) do
        if entry.photo then
            for _, change in ipairs(changes) do
                if change.accessibility then
                    local ok, err = LrTasks.pcall(function() return entry.photo:getRawMetadata(change.key) end)
                    if not ok then
                        Log.warn("Accessibility metadata preflight failed: " .. tostring(err))
                        error("Accessibility text requires Lightroom Classic 13.2 or later")
                    end
                end
            end
        end
    end

    local progress = CatalogWrite.chunked(catalog, "Set Metadata", resolved, function(entry)
        if entry.photo then
            for _, change in ipairs(changes) do
                if change.accessibility then
                    local ok, err = LrTasks.pcall(function()
                        entry.photo:setRawMetadata(change.key, change.value)
                    end)
                    if not ok then
                        error("Accessibility text requires Lightroom Classic 13.2 or later: " .. tostring(err))
                    end
                else
                    entry.photo:setRawMetadata(change.key, change.value)
                end
            end
            updatedCount = updatedCount + 1
        else
            missingCount = missingCount + 1
            missingIds[missingCount] = tostring(entry.id)
        end
    end, context)

    Log.info(string.format("Set metadata (%s) for %d photos", table.concat(fields, ", "), updatedCount))

    return {
        success = true,
        updated = updatedCount,
        fields = fields,
        missing = missingIds,
        cancelled = progress.cancelled or nil,
    }
end


-- These undocumented Lightroom calls can return before the file or catalog
-- changes. Neither call belongs inside a catalog access gate.
local function xmpState(photo)
    local ok, status = LrTasks.pcall(photo.getRawMetadata, photo, "metadataStatus")
    local labels = { uptodate = "up_to_date", hasbeenchanged = "catalog_changed",
        changedondisk = "disk_changed", conflict = "conflict" }
    return ok and type(status) == "string" and labels[status:lower()] or "unknown"
end

function MetadataHandler.syncXmpMetadata(args, context)
    local id, mode = args.photo_id, args.mode
    if type(id) ~= "number" or not (id >= 1 and id <= 9007199254740991 and id == math.floor(id)) then
        error("photo_id must be a positive integer", 0)
    end
    if mode ~= "save" and mode ~= "read" then error("mode must be save or read", 0) end
    if mode == "read" and args.confirm ~= true then error("confirm:true is required to read XMP", 0) end
    local files = import 'LrFileUtils'
    local paths = import 'LrPathUtils'
    local view = import 'LrApplicationView'
    local catalog = LrApplication.activeCatalog()
    local catalogPath = catalog:getPath()
    local photo = PhotoLookup.resolveOneForWrite(catalog, id)
    if not photo then error("Photo not found", 0) end
    if photo:getRawMetadata("isVirtualCopy") ~= false then error("XMP sync requires an original", 0) end
    local source = photo:getRawMetadata("path")
    local ext = type(source) == "string" and paths.extension(source)
    if photo:getRawMetadata("fileFormat") ~= "RAW" or not ext
        or not require('PhotoExtensions').sidecarRaw[ext:lower()] then
        error("XMP sync requires a proprietary raw original", 0)
    end
    if files.exists(source) ~= "file" then error("Raw original is missing", 0) end
    local sidecar = paths.replaceExtension(source, "xmp")
    local method = mode == "save" and photo.saveMetadata or photo.readMetadata
    if type(method) ~= "function" then error("XMP sync is unavailable on this Lightroom build", 0) end
    local session = require 'DevelopSession'
    return session.run("sync_xmp_metadata", catalog, true, function(state)
        view.switchToModule("library")
        view.gridView()
        if not session.activate(catalog, photo, state) then error("Could not select XMP target", 0) end
        local function sameTarget()
            local selected = catalog:getTargetPhotos() or {}
            return LrApplication.activeCatalog():getPath() == catalogPath
                and view.getCurrentModuleName() == "library"
                and #selected == 1 and selected[1] == photo and catalog:getTargetPhoto() == photo
                and photo:getRawMetadata("path") == source
        end
        -- activate can succeed without collapsing an existing multi-selection.
        catalog:setSelectedPhotos(photo, { photo })
        if not session.waitFor(sameTarget, 3) then error("XMP target selection changed", 0) end
        local stateBefore = xmpState(photo)
        local existing = files.exists(sidecar)
        if existing and existing ~= "file" then error("XMP path is not a file", 0) end
        if mode == "read" and not existing then error("XMP sidecar is missing", 0) end
        if mode == "save" then
            if stateBefore == "disk_changed" or stateBefore == "conflict" then
                error("Resolve Lightroom's metadata conflict before saving", 0)
            end
            if existing and stateBefore == "unknown" and args.confirm ~= true then
                error("Metadata status unavailable. Inspect XMP before confirming overwrite", 0)
            end
        end
        local old = existing and files.fileAttributes(sidecar)
        if existing and not old then error("XMP sidecar is unreadable", 0) end
        local editCount, lastEditTime, rating, caption, title
        if mode == "read" then
            editCount = photo:getRawMetadata("editCount")
            lastEditTime = photo:getRawMetadata("lastEditTime")
            rating = photo:getRawMetadata("rating")
            caption = photo:getFormattedMetadata("caption")
            title = photo:getFormattedMetadata("title")
        end
        if context and context:isCanceled() then error("XMP sync cancelled before submission", 0) end
        if not sameTarget() then error("XMP target selection changed", 0) end
        local ok, result = LrTasks.pcall(method, photo)
        if not ok or result == false then error("XMP request failed. Check Lightroom before retrying: " .. tostring(result), 0) end

        local after, evidence
        session.waitFor(function()
            if not sameTarget() or (context and context:isCanceled()) then return true end
            after = xmpState(photo)
            if mode == "save" then
                local current = files.exists(sidecar) == "file" and files.fileAttributes(sidecar)
                if current and current.fileSize and current.fileSize > 0 and
                    (not old or old.fileModificationDate ~= current.fileModificationDate or old.fileSize ~= current.fileSize) then
                    evidence = "sidecar_changed"
                end
            elseif after == "up_to_date" and (stateBefore == "disk_changed" or stateBefore == "conflict") then
                evidence = "metadata_status_changed"
            elseif photo:getRawMetadata("editCount") ~= editCount
                or photo:getRawMetadata("lastEditTime") ~= lastEditTime
                or photo:getRawMetadata("rating") ~= rating
                or photo:getFormattedMetadata("caption") ~= caption
                or photo:getFormattedMetadata("title") ~= title then
                evidence = "catalog_changed"
            end
            return evidence ~= nil
        end, 12)
        return { photo_id = id, mode = mode, sidecar = sidecar, metadata_status_before = stateBefore,
            metadata_status_after = after or "unknown", evidence = evidence, state = evidence and "verified" or "unverified" }
    end)
end

return MetadataHandler
