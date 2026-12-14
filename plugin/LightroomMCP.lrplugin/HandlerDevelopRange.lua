local LrApplication = import 'LrApplication'
local LrDevelopController = import 'LrDevelopController'
local LrTasks = import 'LrTasks'

local DevelopSession = require 'DevelopSession'
local PhotoLookup = require 'PhotoLookup'

local Handler = {}

local MAX_NAMES = 50
local SUFFIX = '2012'

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

local function requireNames(names)
    if type(names) ~= 'table' or #names == 0 then
        error('names must be a nonempty array of slider names', 0)
    end
    local count, seen = 0, {}
    for key, name in pairs(names) do
        if type(key) ~= 'number' or key < 1 or key > #names or key ~= math.floor(key) then
            error('names must be an array without gaps', 0)
        end
        if type(name) ~= 'string' or not name:find('^%S+$') then
            error('names must contain slider names without spaces', 0)
        end
        if seen[name] then error('names contains ' .. name .. ' twice', 0) end
        seen[name] = true
        count = count + 1
    end
    if count > MAX_NAMES then error('names accepts at most ' .. MAX_NAMES .. ' entries', 0) end
    return names
end

local function target(args)
    local id = args.photo_id
    if (type(id) ~= 'string' or not id:find('%S')) and not finite(id) then
        error('photo_id is required', 0)
    end
    for _, name in ipairs({ 'getRange', 'getValue' }) do
        if type(LrDevelopController[name]) ~= 'function' then
            error('get_develop_range needs LrDevelopController.' .. name, 0)
        end
    end
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.resolveOne(catalog, id)
    if not photo then error('Photo not found: ' .. tostring(id), 0) end
    return catalog, photo
end

local function message(err)
    return (tostring(err):gsub('^[^:\n]+:%d+: ', ''))
end

local function readParameter(parameter)
    local ok, low, high = LrTasks.pcall(LrDevelopController.getRange, parameter)
    if not ok then return nil, message(low) end
    if not finite(low) or not finite(high) or low > high then
        return nil, 'Lightroom reports no range for ' .. parameter
    end
    local read, value = LrTasks.pcall(LrDevelopController.getValue, parameter)
    if not read then return nil, message(value) end
    -- LrC 16.0.1 answers getRange(-100, 100) for any unknown name; only the
    -- nil value from getValue tells it apart from a real slider.
    if value == nil then
        return nil, 'Lightroom has no value for ' .. parameter .. ' on this photo (unknown name, or not used for this file type)'
    end
    return { min = low, max = high, value = value }
end

local function readWithoutSuffixFallback(name)
    local entry, err = readParameter(name)
    if entry or #name <= #SUFFIX or name:sub(-#SUFFIX) ~= SUFFIX then return entry, err end
    local parameter = name:sub(1, -#SUFFIX - 1)
    local retried = readParameter(parameter)
    if not retried then return nil, err end
    retried.parameter = parameter
    return retried
end

function Handler.get(args)
    args = args or {}
    local names = requireNames(args.names)
    local catalog, photo = target(args)
    return DevelopSession.withPhoto('get_develop_range', catalog, photo, function()
        local ranges = {}
        for _, name in ipairs(names) do
            if catalog:getTargetPhoto() ~= photo then
                error('Another photo became active in Develop; get_develop_range stopped', 0)
            end
            local entry, err = readWithoutSuffixFallback(name)
            entry = entry or { error = err }
            entry.name = name
            ranges[#ranges + 1] = entry
        end
        return { photo_id = tostring(photo.localIdentifier), ranges = ranges }
    end)
end

return Handler
