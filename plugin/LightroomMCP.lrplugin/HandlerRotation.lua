local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local PhotoLookup = require 'PhotoLookup'
local Revision = require 'DevelopRevision'

local Handler = {}

-- Displayed quarter turns. Mirrored frames cycle in the opposite order.
local right = { AB = "BC", BC = "CD", CD = "DA", DA = "AB",
    BA = "AD", AD = "DC", DC = "CB", CB = "BA" }
local left = {}
for before, after in pairs(right) do left[after] = before end

local function rotateOne(photo, direction, row)
    if photo:getRawMetadata("fileFormat") == "VIDEO" then
        row.status = "unsupported_video"
        return
    end
    row.before = photo:getRawMetadata("orientation")
    local expected = (direction == "right" and right or left)[row.before]
    if not expected then error("Unknown orientation. No rotation attempted.", 0) end

    -- This command owns its transaction. Never retry a relative change, even
    -- when the SDK raises after applying it. Read back the actual outcome.
    local ok, err = LrTasks.pcall(function()
        Revision.invalidate(photo)
        if direction == "right" then photo:rotateRight() else photo:rotateLeft() end
    end)
    row.after = photo:getRawMetadata("orientation")
    for _ = 1, 10 do
        if row.after ~= row.before then break end
        LrTasks.sleep(0.05)
        row.after = photo:getRawMetadata("orientation")
    end
    if not ok then error(err, 0) end
    if row.after ~= expected then
        error("Expected orientation " .. expected .. ". Check the photo before retrying.", 0)
    end
    row.status = "rotated"
end

local inFlight = {}

function Handler.rotate(args, context)
    local ids, direction = args.photo_ids, args.direction
    if direction ~= "left" and direction ~= "right" then error("direction must be left or right") end
    if type(ids) ~= "table" or #ids < 1 or #ids > 100 then
        error("photo_ids must contain between 1 and 100 IDs or paths")
    end
    for _, id in ipairs(ids) do
        if type(id) ~= "number" and not (type(id) == "string" and id:find("%S")) then
            error("photo_ids must contain IDs or paths")
        end
    end
    -- Older Lightroom versions rotate the selection, potentially the entire grid.
    local version = LrApplication.versionTable() or {}
    if type(version.major) ~= "number" or type(version.minor) ~= "number"
        or version.major < 11 or (version.major == 11 and version.minor < 4) then
        error("Rotating individual photos requires Lightroom Classic 11.4 or later")
    end
    local resolved = PhotoLookup.resolveManyForWrite(LrApplication.activeCatalog(), ids)
    local results, seen = {}, {}
    local complete, success = true, true
    for i, entry in ipairs(resolved) do
        local photo = entry.photo
        local key = photo and photo.localIdentifier
        local row = { id = tostring(entry.id) }
        if not complete or (context and context:isCanceled()) then
            complete = false
            row.status = "not_attempted"
        elseif not photo then
            row.status = "missing"
        elseif seen[key] then
            row.status = "duplicate"
        else
            seen[key] = true
            if inFlight[key] then
                row.status, row.error = "failed", "Another rotation is in progress for this photo"
            else
                inFlight[key] = true
                local ok, err = LrTasks.pcall(rotateOne, photo, direction, row)
                inFlight[key] = nil
                if not ok then row.status, row.error = "failed", tostring(err) end
            end
        end
        results[i] = row
        if row.status ~= "rotated" and row.status ~= "duplicate" then success = false end
        if context and complete then context:report(i, #resolved, row.status) end
        if complete and i < #resolved then LrTasks.yield() end
    end
    return { success = success, complete = complete, results = results }
end

return Handler
