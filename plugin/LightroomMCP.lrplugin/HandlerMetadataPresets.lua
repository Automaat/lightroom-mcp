local LrApplication = import 'LrApplication'
local LrStringUtils = import 'LrStringUtils'

local CatalogWrite = require 'CatalogWrite'
local PhotoLookup = require 'PhotoLookup'

local Handler = {}

local function nonBlank(value)
    return type(value) == "string" and value:find("%S") ~= nil
end

-- SDK identifiers can be paths. Only ever pass back a value from the
-- current SDK listing, without opening it or accepting an arbitrary file.
function Handler.listMetadataPresets()
    local presets = {}
    for name, id in pairs(LrApplication.metadataPresets() or {}) do
        if nonBlank(name) and nonBlank(id) then
            presets[#presets + 1] = { name = name, id = id }
        end
    end
    table.sort(presets, function(a, b) return a.name < b.name end)
    return { presets = presets, count = #presets }
end

function Handler.resolvePreset(args)
    if (args.preset_id ~= nil) == (args.preset_name ~= nil)
        or not nonBlank(args.preset_id or args.preset_name) then
        error("Give exactly one non-empty preset_id or preset_name")
    end
    local name = args.preset_name and LrStringUtils.lower(args.preset_name)
    local found
    for _, preset in ipairs(Handler.listMetadataPresets().presets) do
        if args.preset_id == preset.id or (name and name == LrStringUtils.lower(preset.name)) then
            if found and found.id ~= preset.id then
                error("Ambiguous metadata preset name. Use preset_id from list_metadata_presets")
            end
            if not found or preset.name == args.preset_name then found = preset end
        end
    end
    if not found or (name and found.name ~= args.preset_name) then
        error("Metadata preset not found. Use an exact name or id from list_metadata_presets")
    end
    return found
end

function Handler.applyMetadataPreset(args, context)
    local ids = args.photo_ids
    if type(ids) ~= "table" or #ids == 0 or #ids > 1000 then
        error("photo_ids must contain 1 to 1000 photo IDs or paths")
    end
    for _, id in ipairs(ids) do
        if type(id) ~= "number" and not nonBlank(id) then error("Invalid photo ID or path") end
    end
    local preset = Handler.resolvePreset(args)
    local catalog = LrApplication.activeCatalog()
    local photos, missing, seen = {}, {}, {}
    for _, entry in ipairs(PhotoLookup.resolveManyForWrite(catalog, ids)) do
        local photo = entry.photo
        if not photo then
            missing[#missing + 1] = tostring(entry.id)
        elseif not seen[photo.localIdentifier] then
            seen[photo.localIdentifier] = true
            photos[#photos + 1] = photo
        end
    end
    local progress = CatalogWrite.chunked(catalog, "Apply Metadata Preset", photos, function(photo)
        photo:applyMetadataPreset(preset.id)
    end, context)
    return {
        preset = preset,
        applied = progress.done,
        missing = missing,
        cancelled = progress.cancelled or nil,
    }
end

return Handler
