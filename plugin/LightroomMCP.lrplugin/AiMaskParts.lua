local AiMaskParts = {}

local ALL_PEOPLE_SUBTYPE = 3
local LANDSCAPE_SUBTYPE = 0
local MASK_VERSION = 1
local CENTRE_REFERENCE_POINT = "0.500000 0.500000"
local NO_ERROR = 0

local PEOPLE_PARTS = {
    { name = "face_skin", category = 2, label = "Facial Skin" },
    { name = "iris_and_pupil", category = 3, label = "Iris and Pupil" },
    { name = "body_skin", category = 4, label = "Body Skin" },
    { name = "hair", category = 5, label = "Hair" },
    { name = "lips", category = 6, label = "Lips" },
    { name = "facial_hair", category = 7, label = "Facial Hair" },
    { name = "eye_sclera", category = 8, label = "Eye Sclera" },
    { name = "eyebrows", category = 9, label = "Eyebrows" },
    { name = "clothes", category = 11, label = "Clothes" },
    { name = "teeth", category = 12, label = "Teeth" },
    { name = "entire_person", category = 13, label = "Person" },
}

local LANDSCAPE_CATEGORIES = {
    { name = "architecture", category = 50001, label = "Architecture" },
    { name = "mountains", category = 50002, label = "Mountains" },
    { name = "artificial_ground", category = 50003, label = "Artificial Ground" },
    { name = "natural_ground", category = 50004, label = "Natural Ground" },
    { name = "vegetation", category = 50005, label = "Vegetation" },
    { name = "sky", category = 50006, label = "Sky" },
    { name = "water", category = 50007, label = "Water" },
    { name = "snow", category = 50008, label = "Snow" },
}

local ZEROED_LOCAL_FIELDS = {
    "LocalExposure", "LocalContrast", "LocalClarity", "LocalBrightness",
    "LocalTemperature", "LocalTint", "LocalExposure2012", "LocalContrast2012", "LocalHighlights2012",
    "LocalShadows2012", "LocalWhites2012", "LocalBlacks2012", "LocalTexture", "LocalClarity2012",
    "LocalDehaze", "LocalHue", "LocalSaturation", "LocalSharpness", "LocalLuminanceNoise",
    "LocalMoire", "LocalDefringe", "LocalToningHue", "LocalToningSaturation", "LocalGrain",
}

local function indexByName(list)
    local byName, names = {}, {}
    for _, spec in ipairs(list) do
        byName[spec.name] = spec
        names[#names + 1] = spec.name
    end
    return byName, names
end

local PEOPLE_BY_NAME, PEOPLE_NAMES = indexByName(PEOPLE_PARTS)
local LANDSCAPE_BY_NAME, LANDSCAPE_NAMES = indexByName(LANDSCAPE_CATEGORIES)

AiMaskParts.PEOPLE_NAMES = PEOPLE_NAMES
AiMaskParts.LANDSCAPE_NAMES = LANDSCAPE_NAMES
AiMaskParts.PEOPLE_SUBTYPE = ALL_PEOPLE_SUBTYPE
AiMaskParts.LANDSCAPE_SUBTYPE = LANDSCAPE_SUBTYPE

local NAME_BY_CATEGORY = {}
for _, list in ipairs({ PEOPLE_PARTS, LANDSCAPE_CATEGORIES }) do
    for _, spec in ipairs(list) do NAME_BY_CATEGORY[spec.category] = spec.name end
end

function AiMaskParts.nameForCategory(category)
    return NAME_BY_CATEGORY[category]
end

local PEOPLE_CATEGORY = {}
for _, spec in ipairs(PEOPLE_PARTS) do PEOPLE_CATEGORY[spec.category] = true end

function AiMaskParts.isPeopleCategory(category)
    return PEOPLE_CATEGORY[category] == true
end

local function requireNames(value, field, byName, names)
    if type(value) ~= "table" or #value == 0 then
        error(field .. " must be a non-empty list of: " .. table.concat(names, ", "))
    end
    local specs, seen = {}, {}
    for _, name in ipairs(value) do
        local spec = type(name) == "string" and byName[name] or nil
        if not spec then
            error("Unknown " .. field .. " " .. tostring(name) .. "; valid values: " .. table.concat(names, ", "))
        end
        if seen[name] then
            error("Duplicate " .. field .. " " .. name)
        end
        seen[name] = true
        specs[#specs + 1] = spec
    end
    return specs
end

local function refuseSinglePerson(value)
    if value ~= nil then
        error("person is not supported: Lightroom ignores the InstanceID of a written mask and always"
            .. " masks the first person, so a single person cannot be chosen")
    end
end

function AiMaskParts.parsePeople(args)
    local specs = requireNames(args.parts, "part", PEOPLE_BY_NAME, PEOPLE_NAMES)
    refuseSinglePerson(args.person)
    if args.combine_parts ~= nil and type(args.combine_parts) ~= "boolean" then
        error("combine_parts must be a boolean")
    end
    return { kind = "people", specs = specs, combine = args.combine_parts == true }
end

function AiMaskParts.parseLandscape(args)
    return { kind = "landscape", specs = requireNames(args.categories, "category", LANDSCAPE_BY_NAME, LANDSCAPE_NAMES) }
end

local function newComponent(spec, request)
    local subType = LANDSCAPE_SUBTYPE
    local name = spec.label
    if request.kind == "people" then
        subType = ALL_PEOPLE_SUBTYPE
        name = "People - " .. spec.label
    end
    local component = {
        What = "Mask/Image",
        MaskActive = true,
        MaskInverted = false,
        MaskBlendMode = 0,
        MaskValue = 1,
        MaskVersion = MASK_VERSION,
        MaskName = name,
        MaskSubType = subType,
        MaskSubCategoryID = spec.category,
        ReferencePoint = CENTRE_REFERENCE_POINT,
        ErrorReason = NO_ERROR,
    }
    return component, name
end

function AiMaskParts.newEntry(spec, request)
    local component, name = newComponent(spec, request)
    local entry = {
        What = "Correction",
        CorrectionName = name,
        CorrectionActive = true,
        CorrectionAmount = 1,
        CorrectionMasks = { component },
        CorrectionReferenceX = 0.5,
        CorrectionReferenceY = 0.5,
        LocalCurveRefineSaturation = 100,
    }
    for _, field in ipairs(ZEROED_LOCAL_FIELDS) do entry[field] = 0 end
    return entry
end

function AiMaskParts.combinedEntry(request)
    local entry = AiMaskParts.newEntry(request.specs[1], request)
    local labels = { request.specs[1].label }
    for index = 2, #request.specs do
        local spec = request.specs[index]
        entry.CorrectionMasks[index] = newComponent(spec, request)
        labels[index] = spec.label
    end
    entry.CorrectionName = "People - " .. table.concat(labels, ", ")
    return entry
end

return AiMaskParts
