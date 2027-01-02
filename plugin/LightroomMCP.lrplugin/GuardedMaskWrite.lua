local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local AIMaskData = require 'AIMaskData'
local AiMaskParts = require 'AiMaskParts'
local Log = require 'Log'
local Revision = require 'DevelopRevision'

local GuardedMaskWrite = {}

local TESTED_LIGHTROOM_VERSIONS = { ["15.6"] = true, ["16.0"] = true }
local MAC_16_1_OPERATIONS = {
    gradient = true, brush = true, luminance = true, color = true,
    landscape_sky = true, batch_sky = true, people = true,
}
local TESTED_PROCESS_VERSIONS = { ["15.4"] = true }
-- A missing LuminanceDepthSampleInfo marks a photo without device depth only here:
-- LrC 16.0 fills it on photos with no depth map too.
local DEPTH_RANGE_LIGHTROOM_VERSIONS = { ["15.6"] = true }

local READ_BACK_TIMEOUT_SECONDS = 3
local READ_BACK_POLL_SECONDS = 0.1
local TOLERANCE = 1e-5
local MAX_CLONE_DEPTH = 40
local MAX_REPORTED_PROBLEMS = 6

local OPAQUE_WHAT = "Mask/Image"
local PAINT_WHAT = "Mask/Paint"
local LOCAL_ADJUSTMENT_PREFIX = "Local"

local DERIVED_FIELDS = {
    MaskID = true,
    MaskSyncID = true,
    MaskValue = true,
    CorrectionID = true,
    CorrectionSyncID = true,
    CorrectionReferenceX = true,
    CorrectionReferenceY = true,
    LocalCurveRefineSaturation = true,
    LuminanceDepthSampleInfo = true,
    Flipped = true,
}

local ENTRY_REQUIRED_FIELDS = { What = "string", CorrectionMasks = "table" }
local ENTRY_OPTIONAL_FIELDS = {
    CorrectionName = "string",
    CorrectionActive = "boolean",
    CorrectionAmount = "number",
    MainCurve = "table",
    RedCurve = "table",
    GreenCurve = "table",
    BlueCurve = "table",
}

local COMPONENT_OPTIONAL_FIELDS = {
    MaskActive = "boolean",
    MaskInverted = "boolean",
    MaskBlendMode = "number",
    MaskName = "string",
}

local COMPONENT_SCHEMAS = {
    ["Mask/Gradient"] = {
        required = { What = "string", ZeroX = "number", ZeroY = "number", FullX = "number", FullY = "number" },
        optional = {},
    },
    ["Mask/CircularGradient"] = {
        required = {
            What = "string", Top = "number", Left = "number", Bottom = "number", Right = "number",
            Angle = "number", Feather = "number", Midpoint = "number", Roundness = "number", Version = "number",
        },
        optional = {},
    },
    ["Mask/Aggregate"] = {
        required = { What = "string", Masks = "table" },
        optional = {},
    },
    ["Mask/Paint"] = {
        required = {
            What = "string", Dabs = "table", Radius = "number", Flow = "number", CenterWeight = "number",
        },
        optional = {},
    },
    ["Mask/RangeMask"] = {
        required = { What = "string", CorrectionRangeMask = "table" },
        optional = {},
    },
}

local RANGE_OPTIONAL_FIELDS = { Version = "number", SampleType = "number", Invert = "boolean" }
local RANGE_TYPE_FIELDS = {
    [1] = { ColorAmount = "number", PointModels = "table" },
    [2] = { LumRange = "string" },
    [-1] = { DepthRange = "string" },
}
local RANGE_TYPE_COLOR = 1

local function sortedKeys(set)
    local keys = {}
    for key in pairs(set) do keys[#keys + 1] = key end
    table.sort(keys)
    return keys
end

local function deepClone(value, depth)
    if type(value) ~= "table" then
        if type(value) == "function" or type(value) == "userdata" then return tostring(value) end
        return value
    end
    if depth > MAX_CLONE_DEPTH then error("mask data is nested too deeply to copy", 0) end
    local copy = {}
    for key, item in pairs(value) do
        copy[key] = deepClone(item, depth + 1)
    end
    return copy
end

function GuardedMaskWrite.deepClone(value)
    return deepClone(value, 0)
end

local function hasType(value, expected)
    if expected == "number" then
        return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
    end
    return type(value) == expected
end

local function addProblem(problems, text)
    problems[#problems + 1] = text
end

local function checkFields(item, required, optional, isAllowedExtra, where, problems)
    for name, expected in pairs(required) do
        local value = item[name]
        if value == nil then
            addProblem(problems, where .. ": missing " .. name)
        elseif not hasType(value, expected) then
            addProblem(problems, where .. ": " .. name .. " must be a " .. expected)
        end
    end
    for name, value in pairs(item) do
        if required[name] == nil then
            local expected = optional[name]
            if expected ~= nil then
                if not hasType(value, expected) then
                    addProblem(problems, where .. ": " .. name .. " must be a " .. expected)
                end
            elseif not DERIVED_FIELDS[name] and not isAllowedExtra(name) then
                addProblem(problems, where .. ": unexpected field " .. tostring(name))
            end
        end
    end
end

local function never() return false end

local function isLocalAdjustment(name)
    return type(name) == "string" and name:sub(1, #LOCAL_ADJUSTMENT_PREFIX) == LOCAL_ADJUSTMENT_PREFIX
end

local function validateRange(range, where, problems)
    if type(range) ~= "table" then
        addProblem(problems, where .. ": CorrectionRangeMask must be a table")
        return
    end
    local typeFields = RANGE_TYPE_FIELDS[range.Type]
    if typeFields == nil then
        addProblem(problems, where .. ": unsupported range Type " .. tostring(range.Type)
            .. " (only luminance 2, color 1 and depth -1 are supported)")
        return
    end
    local required = { Type = "number" }
    for name, expected in pairs(typeFields) do required[name] = expected end
    checkFields(range, required, RANGE_OPTIONAL_FIELDS, never, where, problems)
    if range.Type == RANGE_TYPE_COLOR and type(range.PointModels) == "table" then
        if #range.PointModels ~= 1 then
            addProblem(problems, where .. ": a color range needs exactly one PointModels entry")
        elseif type(range.PointModels[1]) ~= "string" then
            addProblem(problems, where .. ": PointModels entry must be a string")
        end
    end
end

local function testedMacBuild(version)
    return MAC_ENV == true and not WIN_ENV and version.major == 16 and version.minor == 1
        and version.revision == 0 and version.build == 202612111216
end

local SUBJECT_SUBTYPE = 1
local SDK_SKY_SUBTYPE = 2
local BACKGROUND_CATEGORY = 22
local LANDSCAPE_SKY_CATEGORY = 50006

-- A write replaces the whole array. These stored AI forms were read and
-- rewritten on this build with their digests kept: SDK Subject (1), SDK Sky
-- (2), Background (0 with 22), Landscape Sky (0 with 50006) and People parts,
-- stored as subtype 3 or, when Lightroom names them "Person N - part", as 0.
-- All were added, not subtracted or inverted, and the only correction seen
-- with several AI components held People parts alone. They are verified only
-- in a correction that holds AI alone, never inside an aggregate or mixed with
-- a geometry component. Keep the AI payload opaque.
local function isSky(component)
    local subtype, category = component.MaskSubType, component.MaskSubCategoryID
    return (subtype == SDK_SKY_SUBTYPE and category == nil)
        or (subtype == AiMaskParts.LANDSCAPE_SUBTYPE and category == LANDSCAPE_SKY_CATEGORY)
end

local function isPeoplePart(component)
    local subtype = component.MaskSubType
    return (subtype == AiMaskParts.PEOPLE_SUBTYPE or subtype == AiMaskParts.LANDSCAPE_SUBTYPE)
        and AiMaskParts.isPeopleCategory(component.MaskSubCategoryID)
end

local function isVerifiedKind(component)
    local subtype, category = component.MaskSubType, component.MaskSubCategoryID
    if subtype == SUBJECT_SUBTYPE then return category == nil end
    if subtype == AiMaskParts.LANDSCAPE_SUBTYPE and category == BACKGROUND_CATEGORY then return true end
    return isSky(component) or isPeoplePart(component)
end

-- group describes the correction: nil when it holds anything but AI, else
-- { count = AI components, skyOnly = Landscape Sky and Sky batches, which
-- still admit only a standalone Sky because they were not checked beside other
-- AI masks }.
local function verifiedAi(component, group)
    if group == nil then return false end
    if (component.MaskBlendMode or 0) ~= 0 or component.MaskInverted == true then return false end
    if group.skyOnly then return group.count == 1 and isSky(component) end
    if group.count > 1 then return isPeoplePart(component) end
    return isVerifiedKind(component)
end

local function validateComponent(component, where, problems, restricted, group)
    if type(component) ~= "table" then
        addProblem(problems, where .. ": not a table")
        return
    end
    if component.What == OPAQUE_WHAT then
        if restricted and not verifiedAi(component, group) then
            addProblem(problems, where .. ": AI component not verified on 16.1")
        end
        return
    end
    local schema = COMPONENT_SCHEMAS[component.What]
    if schema == nil then
        addProblem(problems, where .. ": unknown mask type " .. tostring(component.What))
        return
    end
    local optional = {}
    for name, expected in pairs(COMPONENT_OPTIONAL_FIELDS) do optional[name] = expected end
    for name, expected in pairs(schema.optional) do optional[name] = expected end
    checkFields(component, schema.required, optional, never, where, problems)
    if component.What == "Mask/Aggregate" and type(component.Masks) == "table" then
        for index, child in ipairs(component.Masks) do
            validateComponent(child, where .. ".Masks[" .. index .. "]", problems, restricted, nil)
        end
    elseif component.What == "Mask/RangeMask" then
        validateRange(component.CorrectionRangeMask, where, problems)
        if restricted and type(component.CorrectionRangeMask) == "table" and component.CorrectionRangeMask.Type == -1 then
            addProblem(problems, where .. ": depth range not verified on 16.1")
        end
    end
end

local function validateEntry(entry, where, problems, restricted, skyOnly)
    if type(entry) ~= "table" or entry.What ~= "Correction" then
        addProblem(problems, where .. ": not a Correction")
        return
    end
    checkFields(entry, ENTRY_REQUIRED_FIELDS, ENTRY_OPTIONAL_FIELDS, isLocalAdjustment, where, problems)
    if type(entry.CorrectionMasks) ~= "table" then return end
    if #entry.CorrectionMasks == 0 then
        addProblem(problems, where .. ": no mask components")
        return
    end
    local group = { count = #entry.CorrectionMasks, skyOnly = skyOnly }
    for _, component in ipairs(entry.CorrectionMasks) do
        if type(component) ~= "table" or component.What ~= OPAQUE_WHAT then group = nil end
    end
    for index, component in ipairs(entry.CorrectionMasks) do
        validateComponent(component, where .. ".CorrectionMasks[" .. index .. "]", problems, restricted, group)
    end
end

-- operation is the guarded operation when one is known: on the 16.1 build
-- Landscape Sky and Sky batches admit only a standalone Sky.
local SKY_ONLY_OPERATIONS = { landscape_sky = true, batch_sky = true }
function GuardedMaskWrite.validateEntries(entries, label, operation)
    local problems = {}
    local restricted = testedMacBuild(LrApplication.versionTable())
    local skyOnly = restricted and SKY_ONLY_OPERATIONS[operation] == true
    for index, entry in ipairs(entries) do
        validateEntry(entry, label .. " " .. index, problems, restricted, skyOnly)
    end
    table.sort(problems)
    return problems
end

local function describeProblems(problems)
    local shown = {}
    for index = 1, math.min(#problems, MAX_REPORTED_PROBLEMS) do
        shown[index] = problems[index]
    end
    local text = table.concat(shown, "; ")
    if #problems > MAX_REPORTED_PROBLEMS then
        text = text .. string.format("; and %d more", #problems - MAX_REPORTED_PROBLEMS)
    end
    return text
end

local function closeEnough(left, right)
    return math.abs(left - right) <= TOLERANCE * math.max(1, math.abs(left))
end

local function numbersIn(text)
    local numbers = {}
    for token in text:gmatch("%S+") do numbers[#numbers + 1] = tonumber(token) end
    return numbers
end

local function isNumberList(text)
    return text:match("^[%d%.%-%s]+$") ~= nil
end

local function sameNumberList(expected, actual)
    if not (isNumberList(expected) and isNumberList(actual)) then return false end
    local left, right = numbersIn(expected), numbersIn(actual)
    if #left == 0 or #left ~= #right then return false end
    for index = 1, #left do
        if left[index] == nil or right[index] == nil or not closeEnough(left[index], right[index]) then
            return false
        end
    end
    return true
end

local STATE_TOKENS = { f = true, h = true }
local POSITION_TOKEN = "d"

local function dabParts(dab)
    local tag, rest = tostring(dab):match("^(%a+)%s*(.*)$")
    return tag, numbersIn(rest or "")
end

local function splitStateTokens(dabs)
    local positions, tokens = {}, { f = {}, h = {} }
    for _, dab in ipairs(dabs) do
        local tag, numbers = dabParts(dab)
        if STATE_TOKENS[tag] then
            tokens[tag][#tokens[tag] + 1] = numbers[1]
        else
            positions[#positions + 1] = dab
        end
    end
    return positions, tokens
end

local function sameStateTokens(expected, actual)
    if #expected == 0 or #actual == 0 then return true end
    if #expected ~= #actual then return false end
    for index, value in ipairs(expected) do
        if value == nil or actual[index] == nil or not closeEnough(value, actual[index]) then return false end
    end
    return true
end

local function compareDabs(expected, actual, where, problems)
    local expectedPositions, expectedTokens = splitStateTokens(expected)
    local actualPositions, actualTokens = splitStateTokens(actual)
    if #expectedPositions ~= #actualPositions then
        addProblem(problems, where .. ": dab count changed from " .. #expectedPositions .. " to " .. #actualPositions)
        return
    end
    for tag in pairs(STATE_TOKENS) do
        if not sameStateTokens(expectedTokens[tag], actualTokens[tag]) then
            addProblem(problems, where .. ": " .. tag .. " token changed")
        end
    end
    for index, dab in ipairs(expectedPositions) do
        local expectedTag, expectedNumbers = dabParts(dab)
        local actualTag, actualNumbers = dabParts(actualPositions[index])
        local compared = expectedTag == POSITION_TOKEN and 2 or 1
        local same = expectedTag == actualTag and #actualNumbers >= compared
        for position = 1, compared do
            same = same and expectedNumbers[position] ~= nil and actualNumbers[position] ~= nil
                and closeEnough(expectedNumbers[position], actualNumbers[position])
        end
        if not same then addProblem(problems, where .. ": dab " .. index .. " changed") end
    end
end

local function pathOf(parent, name)
    if type(name) == "number" then return parent .. "[" .. name .. "]" end
    return parent .. "." .. tostring(name)
end

local function isLocalAdjustmentOmittedAtDefault(name, expected, actual)
    return actual == nil and isLocalAdjustment(name) and type(expected) == "number" and closeEnough(expected, 0)
end

-- Every AI component must come back with the kind it was written with and with
-- any computed digests it carried: a lost or changed digest means Lightroom
-- dropped or recomputed the mask. A new component without digests is checked
-- only for its kind.
local AI_KIND_FIELDS = { "MaskSubType", "MaskSubCategoryID" }

local function compareKeptAi(expected, actual, where, problems)
    for _, key in ipairs(AI_KIND_FIELDS) do
        if actual[key] ~= expected[key] then
            addProblem(problems, where .. "." .. key .. ": changed after the write")
        end
    end
    for _, key in ipairs(AIMaskData.COMPUTED_KEYS) do
        if expected[key] ~= nil and actual[key] ~= expected[key] then
            addProblem(problems, where .. "." .. key .. ": changed after the write")
        end
    end
end

local function eachTopLevelAi(entries, visit)
    for index, entry in ipairs(entries) do
        local components = type(entry) == "table" and entry.CorrectionMasks
        for position, component in ipairs(type(components) == "table" and components or {}) do
            if type(component) == "table" and component.What == OPAQUE_WHAT then
                visit(component, "mask " .. index .. ".CorrectionMasks[" .. position .. "]")
            end
        end
    end
end

local function isPending(component)
    local failed = component.ErrorReason ~= nil and component.ErrorReason ~= 0
    local digest = component[AIMaskData.COMPUTATION_MARKER_KEY]
    return not failed and (type(digest) ~= "string" or digest == "")
end

-- A carried AI component without a digest is still being computed, or never
-- was. Rewriting the photo during a compute can freeze Lightroom, and the
-- digest check would have nothing to compare. A component the change drops,
-- such as a cleanup removing a mask that found nothing, may be pending.
-- Components are matched by table (build edits the working copy in place)
-- or by MaskID (build may return a fresh clone).
local function pendingIn(entries)
    local pending = { ids = {}, tables = {} }
    eachTopLevelAi(entries, function(component)
        if isPending(component) then
            pending.tables[component] = true
            if component.MaskID ~= nil then pending.ids[tostring(component.MaskID)] = true end
        end
    end)
    return pending
end

local function pendingCarriedAi(pending, proposed)
    local problems = {}
    eachTopLevelAi(proposed, function(component, where)
        if pending.tables[component] or (component.MaskID ~= nil and pending.ids[tostring(component.MaskID)]) then
            addProblem(problems, where .. ": AI mask not computed")
        end
    end)
    return problems
end

local function compareValue(name, expected, actual, parent, problems, inPaint, keepAi)
    if DERIVED_FIELDS[name] and not (inPaint and name == "MaskValue") then return end
    local where = pathOf(parent, name)
    if type(expected) == "table" then
        if type(actual) ~= "table" then
            addProblem(problems, where .. ": lost after the write")
            return
        end
        if expected.What == OPAQUE_WHAT then
            if actual.What ~= OPAQUE_WHAT then
                addProblem(problems, where .. ": mask type changed")
            elseif keepAi then
                compareKeptAi(expected, actual, where, problems)
            end
            return
        end
        if name == "Dabs" then
            compareDabs(expected, actual, where, problems)
            return
        end
        if #expected ~= #actual then
            addProblem(problems, where .. ": count changed from " .. #expected .. " to " .. #actual)
            return
        end
        for key, value in pairs(expected) do
            compareValue(key, value, actual[key], where, problems, expected.What == PAINT_WHAT, keepAi)
        end
        return
    end
    local same
    if type(expected) == "number" then
        same = (type(actual) == "number" and closeEnough(expected, actual))
            or isLocalAdjustmentOmittedAtDefault(name, expected, actual)
    elseif type(expected) == "string" then
        same = actual == expected or (type(actual) == "string" and sameNumberList(expected, actual))
    elseif expected == false then
        same = actual == false or actual == nil
    else
        same = actual == expected
    end
    if not same then
        addProblem(problems, where .. ": wrote " .. tostring(expected) .. ", read back " .. tostring(actual))
    end
end

-- keepAi: also require carried AI components to keep their kind and digests.
function GuardedMaskWrite.compareEntries(expected, actual, keepAi)
    local problems = {}
    if #expected ~= #actual then
        addProblem(problems, string.format("mask count changed: wrote %d, read back %d", #expected, #actual))
        return problems
    end
    for index, entry in ipairs(expected) do
        compareValue(index, entry, actual[index], "masks", problems, false, keepAi)
    end
    table.sort(problems)
    return problems
end

local function versionLabel(version)
    version = version or LrApplication.versionTable()
    return tostring(version.major) .. "." .. tostring(version.minor)
end

function GuardedMaskWrite.capability(version, maskApi, depth)
    local label = versionLabel(version)
    local tested = depth and DEPTH_RANGE_LIGHTROOM_VERSIONS or TESTED_LIGHTROOM_VERSIONS
    local result = {
        available = false,
        tested_versions = sortedKeys(tested),
        photo_requirements = {
            process_versions = sortedKeys(TESTED_PROCESS_VERSIONS),
            compatible_mask_schema = true,
            device_depth = depth or nil,
        },
    }
    local partial = not depth and testedMacBuild(version)
    if partial then
        result.tested_versions[#result.tested_versions + 1] = label
        result.verified_operations = sortedKeys(MAC_16_1_OPERATIONS)
    end
    if not partial and not tested[label] then
        result.reason = "untested_version"
    elseif not maskApi.available then
        result.reason, result.call = maskApi.reason, maskApi.call
    else
        result.available = true
    end
    return result
end

local function requireTestedVersions(processVersion, operation)
    local version = LrApplication.versionTable()
    local lightroom = versionLabel(version)
    if testedMacBuild(version) then
        if not MAC_16_1_OPERATIONS[operation] then
            error("This mask operation is not verified on Lightroom Classic 16.1. Nothing was changed.", 0)
        end
    elseif not TESTED_LIGHTROOM_VERSIONS[lightroom] then
        error(string.format(
            "Lightroom Classic %s is not a version this tool has been tested on for writing mask geometry"
                .. " (tested: %s). Nothing was changed.",
            lightroom, table.concat(sortedKeys(TESTED_LIGHTROOM_VERSIONS), ", ")), 0)
    end
    if processVersion == nil or not TESTED_PROCESS_VERSIONS[tostring(processVersion)] then
        error(string.format(
            "The photo's process version (%s) is not one this tool has been tested on for writing mask"
                .. " geometry (tested: %s). Nothing was changed.",
            tostring(processVersion), table.concat(sortedKeys(TESTED_PROCESS_VERSIONS), ", ")), 0)
    end
end

function GuardedMaskWrite.requireDepthRangeVersion()
    local lightroom = versionLabel()
    if DEPTH_RANGE_LIGHTROOM_VERSIONS[lightroom] then return end
    error(string.format(
        "Lightroom Classic %s is not a version this tool has been tested on for writing depth range masks:"
            .. " it cannot tell whether the photo has a depth map (tested: %s). Nothing was changed.",
        lightroom, table.concat(sortedKeys(DEPTH_RANGE_LIGHTROOM_VERSIONS), ", ")), 0)
end

local function readEntries(catalog, photo)
    local settings
    catalog:withReadAccessDo(function() settings = photo:getDevelopSettings() end)
    settings = settings or {}
    local entries = settings.MaskGroupBasedCorrections
    if entries ~= nil and type(entries) ~= "table" then
        error("Lightroom returned mask data that is not a list", 0)
    end
    return deepClone(entries or {}, 0), settings.ProcessVersion
end

function GuardedMaskWrite.readEntries(catalog, photo)
    return (readEntries(catalog, photo))
end

function GuardedMaskWrite.preflight(catalog, photo, operation)
    local entries, processVersion = readEntries(catalog, photo)
    requireTestedVersions(processVersion, operation)
    local problems = GuardedMaskWrite.validateEntries(entries, "existing mask", operation)
    if #problems > 0 then
        error(string.format(
            "The masks already on this photo do not match the format this tool was tested with on"
                .. " Lightroom Classic %s, so nothing was written: %s",
            versionLabel(), describeProblems(problems)), 0)
    end
    return entries
end

local function writeEntries(catalog, photo, description, entries, beforeWrite)
    catalog:withWriteAccessDo(description, function()
        if beforeWrite then beforeWrite() end
        photo:applyDevelopSettings({ MaskGroupBasedCorrections = entries })
        Revision.invalidate(photo)
    end)
end

local function readBackUntilMatching(catalog, photo, expected, keepAi)
    local waited = 0
    while true do
        local actual = readEntries(catalog, photo)
        local mismatches = GuardedMaskWrite.compareEntries(expected, actual, keepAi)
        if #mismatches == 0 or waited >= READ_BACK_TIMEOUT_SECONDS then
            return actual, mismatches
        end
        LrTasks.sleep(READ_BACK_POLL_SECONDS)
        waited = waited + READ_BACK_POLL_SECONDS
    end
end

local function restorePrevious(catalog, photo, previous, keepAi)
    local wrote = LrTasks.pcall(writeEntries, catalog, photo, "Restore masks", previous)
    if not wrote then return false end
    local read, _, mismatches = LrTasks.pcall(readBackUntilMatching, catalog, photo, previous, keepAi)
    return read and #mismatches == 0
end

local function failAfterRollback(catalog, photo, previous, problems, keepAi)
    local restored = restorePrevious(catalog, photo, previous, keepAi)
    local summary = describeProblems(problems)
    Log.warn(string.format("Guarded mask write failed (restored=%s): %s", tostring(restored), summary))
    if restored then
        error("Lightroom did not keep the mask data that was written, so the photo's previous masks were"
            .. " restored: " .. summary, 0)
    end
    error("Lightroom did not keep the mask data that was written, and the previous masks could not be"
        .. " confirmed restored; check the photo's masks in Develop: " .. summary, 0)
end

function GuardedMaskWrite.apply(catalog, photo, spec)
    local previous = GuardedMaskWrite.preflight(catalog, photo, spec.operation)
    -- Only the 16.1 build admits AI kinds that were checked by their digests.
    local keepAi = testedMacBuild(LrApplication.versionTable())
    local working = deepClone(previous, 0)
    local pendingBefore = pendingIn(working)
    local proposed = spec.build(working)
    if type(proposed) ~= "table" then error("mask change produced no mask list", 0) end

    local problems = GuardedMaskWrite.validateEntries(proposed, "new mask", spec.operation)
    if #problems > 0 then
        error("The requested mask change does not match the format this tool was tested with, so nothing was"
            .. " written: " .. describeProblems(problems), 0)
    end
    if keepAi then
        local pending = pendingCarriedAi(pendingBefore, proposed)
        if #pending > 0 then
            error("An AI mask on this photo has not been computed yet, so nothing was written. Let Lightroom"
                .. " finish or update its AI settings, then try again: " .. describeProblems(pending), 0)
        end
    end

    local attempted = false
    local function beforeWrite()
        if spec.frame then spec.frame.requireCurrent(photo) end
        -- A copied pin depends on both photos' orientations until the write.
        if spec.copySource then spec.copySource.frame.requireCurrent(spec.copySource.photo) end
        attempted = true
    end
    local wrote, writeError = LrTasks.pcall(writeEntries, catalog, photo, spec.description, deepClone(proposed, 0), beforeWrite)
    if not wrote then
        -- A failed precondition must not trigger a write of the old array.
        if not attempted then error(writeError, 0) end
        failAfterRollback(catalog, photo, previous, { "Lightroom rejected the write: " .. tostring(writeError) }, keepAi)
    end

    local read, actual, mismatches = LrTasks.pcall(readBackUntilMatching, catalog, photo, proposed, keepAi)
    if not read then
        mismatches = { "the masks could not be read back: " .. tostring(actual) }
    end
    if #mismatches == 0 and spec.crossCheck then
        local checked, crossProblem = LrTasks.pcall(spec.crossCheck, actual)
        if not checked then
            mismatches = { "check against Lightroom's mask list failed: " .. tostring(crossProblem) }
        elseif crossProblem then
            mismatches = { crossProblem }
        end
    end
    if #mismatches > 0 then
        failAfterRollback(catalog, photo, previous, mismatches, keepAi)
    end
    return { previous = previous, entries = actual }
end

function GuardedMaskWrite.newCorrection(name, components)
    return {
        What = "Correction",
        CorrectionName = name,
        CorrectionActive = true,
        CorrectionAmount = 1,
        CorrectionMasks = components,
    }
end

function GuardedMaskWrite.findCorrection(entries, maskId)
    for index, entry in ipairs(entries) do
        if entry.CorrectionID ~= nil and tostring(entry.CorrectionID) == tostring(maskId) then
            return index, entry
        end
    end
    return nil
end

function GuardedMaskWrite.findComponent(entries, toolId)
    for entryIndex, entry in ipairs(entries) do
        for componentIndex, component in ipairs(entry.CorrectionMasks or {}) do
            if component.MaskID ~= nil and tostring(component.MaskID) == tostring(toolId) then
                return entryIndex, componentIndex, component
            end
        end
    end
    return nil
end

GuardedMaskWrite.TESTED_LIGHTROOM_VERSIONS = TESTED_LIGHTROOM_VERSIONS
GuardedMaskWrite.TESTED_PROCESS_VERSIONS = TESTED_PROCESS_VERSIONS
GuardedMaskWrite.DEPTH_RANGE_LIGHTROOM_VERSIONS = DEPTH_RANGE_LIGHTROOM_VERSIONS

return GuardedMaskWrite
