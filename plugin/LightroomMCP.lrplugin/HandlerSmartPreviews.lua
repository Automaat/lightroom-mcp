local LrApplication = import 'LrApplication'
local LrFileUtils = import 'LrFileUtils'
local LrTasks = import 'LrTasks'

local PhotoLookup = require 'PhotoLookup'

local Handler = {}

-- On 16.0.1 this can stay true with only a Smart Preview, or false after reconnect.
local function lightroomHint(photo)
    local ok, available = LrTasks.pcall(function() return photo:checkPhotoAvailability() end)
    if not ok or type(available) ~= "boolean" then return "unknown" end
    return available and "online" or "offline"
end

function Handler.originalState(path)
    if type(path) ~= "string" or path == "" then return "unknown" end
    local ok, kind = LrTasks.pcall(function() return LrFileUtils.exists(path) end)
    if ok and kind == "file" then return "online" end
    if ok and kind == false then return "offline" end
    return "unknown"
end

function Handler.previewState(photo, format)
    if format == "VIDEO" then return "unsupported_video" end
    local ok, info = LrTasks.pcall(function() return photo:getRawMetadata("smartPreviewInfo") end)
    if not ok or type(info) ~= "table" then return "unknown" end
    if next(info) == nil then return "absent" end
    local path, size = info.smartPreviewPath, info.smartPreviewSize
    if type(path) ~= "string" or path == "" then return "unknown" end
    return "present", {
        smartPreviewPath = path,
        smartPreviewSize = type(size) == "number" and size or nil,
    }
end

function Handler.availability(photo, raw)
    local state, info = Handler.previewState(photo, raw.fileFormat)
    return {
        original = Handler.originalState(raw.path),
        lightroomHint = lightroomHint(photo),
        smartPreview = state,
        smartPreviewInfo = info,
    }
end

local function process(photo, remove, path)
    local state = Handler.previewState(photo, photo:getRawMetadata("fileFormat"))
    if state == "unsupported_video" then return state end
    if remove then
        if state ~= "present" then return state end
        local status, detail = photo:deleteSmartPreview()
        if status == "deleted" then return status end
        return "failed", detail
    end
    if state == "present" then return "existed" end
    local original = Handler.originalState(path)
    if original ~= "online" then return original end
    -- The catalog bulk API can return early without identifying why it stopped.
    local status = photo:buildSmartPreview()
    if status == "created" or status == "existed" then return status end
    return "failed"
end

-- Overlapping SDK builds of the same original can return a spurious failure.
-- Virtual copies share its preview. Recheck state after the first build ends.
local building = {}
local function buildOne(photo, context)
    local path = photo:getRawMetadata("path")
    local key = path or photo
    while building[key] do
        LrTasks.sleep(0.05)
        if context and context:isCanceled() then return "not_attempted" end
    end
    building[key] = true
    local ok, status, detail = LrTasks.pcall(process, photo, false, path)
    building[key] = nil
    if not ok then error(status, 0) end
    return status, detail
end

local function run(ids, context, remove)
    if type(ids) ~= "table" or #ids < 1 or #ids > 100 then
        error("photo_ids must contain between 1 and 100 IDs or paths")
    end
    for _, id in ipairs(ids) do
        if type(id) ~= "number" and not (type(id) == "string" and id:find("%S")) then
            error("photo_ids must contain IDs or paths")
        end
    end
    local catalog = LrApplication.activeCatalog()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, ids)
    local results, seen = {}, {}
    local complete, success = true, true
    for i, entry in ipairs(resolved) do
        local photo = entry.photo
        local row = { id = tostring(entry.id) }
        if not photo then
            row.status = "missing"
        elseif seen[photo] then
            row.status = "duplicate"
        elseif not complete or (context and context:isCanceled()) then
            complete = false
            row.status = "not_attempted"
        else
            seen[photo] = true
            local ok, status, detail
            if remove then
                ok, status, detail = LrTasks.pcall(process, photo, true)
            else
                ok, status, detail = LrTasks.pcall(buildOne, photo, context)
            end
            row.status = ok and status or "failed"
            if row.status == "not_attempted" then complete = false end
            if not ok then row.error = tostring(status)
            elseif detail then row.error = tostring(detail) end
        end
        results[i] = row
        if row.status ~= "created" and row.status ~= "existed" and row.status ~= "deleted"
            and row.status ~= "absent" and row.status ~= "duplicate" then success = false end
        if context and complete then context:report(i, #resolved, row.status) end
        if complete and i < #resolved then LrTasks.yield() end
    end
    return { success = success, complete = complete, results = results }
end

function Handler.build(args, context)
    return run(args.photo_ids, context, false)
end

function Handler.remove(args, context)
    if args.confirm ~= true then error("confirm must be true to remove Smart Previews") end
    return run(args.photo_ids, context, true)
end

return Handler
