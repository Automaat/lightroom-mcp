local LrApplication = import 'LrApplication'
local LrDate = import 'LrDate'
local LrTasks = import 'LrTasks'

local AIMaskData = require 'AIMaskData'
local CatalogWrite = require 'CatalogWrite'
local DevelopSession = require 'DevelopSession'
local DustFilter = require 'DustFilter'
local Log = require 'Log'
local PhotoLookup = require 'PhotoLookup'
local Revision = require 'DevelopRevision'
local RuntimeSupport = require 'RuntimeSupport'

local HandlerDust = {}

local TOOL = "remove_dust"
local ACTION = "Remove Dust"
local MAX_PHOTOS = 100
-- One photo took 8-11 s, and about 50 s with Denoise and a Sky mask to update.
-- Stop early enough for the last one to end inside the server's 300 s.
local TIME_BUDGET_SECONDS = 200
local SAVE_WAIT_SECONDS = 5
local COMPUTE_WAIT_SECONDS = 15
local PROCESS_VERSION = 15.4

local function requireSupport()
    local support = RuntimeSupport.dust(LrApplication.versionTable() or {})
    if not support.available then
        error(TOOL .. " writes an undocumented setting verified only on macOS with Lightroom Classic "
            .. RuntimeSupport.DUST_TESTED_BUILD .. "; nothing was written", 0)
    end
end

local function requirePhotoIds(ids)
    if type(ids) ~= "table" or #ids < 1 or #ids > MAX_PHOTOS then
        error("photo_ids must contain 1 to " .. MAX_PHOTOS .. " IDs or paths")
    end
    for _, id in ipairs(ids) do
        if type(id) ~= "number" and not (type(id) == "string" and id:find("%S")) then
            error("photo_ids must contain IDs or paths")
        end
    end
end

local function read(catalog, photo)
    local settings
    catalog:withReadAccessDo(function() settings = photo:getDevelopSettings() end)
    if type(settings) ~= "table" then error("Develop settings unavailable", 0) end
    local entries, problem = DustFilter.entries(settings)
    if not entries then error("Unknown filter format: " .. problem, 0) end
    return { settings = settings, entries = entries, masks = AIMaskData.scan(settings) }
end

local function writeFilters(catalog, photo, filterList)
    CatalogWrite.write(catalog, ACTION, function()
        Revision.invalidate(photo)
        photo:applyDevelopSettings({ FilterList = filterList }, ACTION)
    end)
end

local function restore(catalog, photo, before)
    local ok = LrTasks.pcall(function()
        writeFilters(catalog, photo, { Filters = before.entries })
        if not DevelopSession.waitFor(function()
            local now = read(catalog, photo)
            return DustFilter.state(now.entries) == DustFilter.state(before.entries)
                and DustFilter.othersKept(before.entries, now.entries)
        end, SAVE_WAIT_SECONDS) then error("filters did not read back", 0) end
    end)
    return ok and "previous filters restored" or "previous filters could not be restored; check the photo's History"
end

local function compute(catalog, photo, before)
    -- A second transaction: the update does not see settings written in its own.
    CatalogWrite.write(catalog, "Update AI Settings", function()
        Revision.invalidate(photo)
        if photo:updateAISettings() == false then error("Lightroom did not complete the AI update", 0) end
    end)
    local after, state, count
    DevelopSession.waitFor(function()
        after = read(catalog, photo)
        state, count = DustFilter.state(after.entries)
        return state ~= "pending" and not after.masks.pending
    end, COMPUTE_WAIT_SECONDS)
    if state == "pending" then error("Lightroom did not detect dust on this photo", 0) end
    if not DustFilter.othersKept(before.entries, after.entries) then
        error("Lightroom changed another filter, such as Denoise", 0)
    end
    if after.masks.count ~= before.masks.count or after.masks.pending
        or (after.masks.failed and not before.masks.failed) then
        error("an AI mask is incomplete after the update", 0)
    end
    if state == "absent" then return { status = "none_found" } end
    return { status = "applied", area_count = count }
end

local function removeDust(catalog, photo)
    local format, dimensions
    catalog:withReadAccessDo(function()
        format = photo:getRawMetadata("fileFormat")
        dimensions = photo:getRawMetadata("dimensions")
    end)
    if format == "VIDEO" then return { status = "skipped", reason = "video" } end
    if type(photo.updateAISettings) ~= "function" then error("Lightroom does not support updateAISettings", 0) end

    local before = read(catalog, photo)
    if tonumber(before.settings.ProcessVersion) ~= PROCESS_VERSION then
        return { status = "skipped", reason = "needs process version 15.4 (Version 6)" }
    end
    local state, count = DustFilter.state(before.entries)
    if state == "computed" then return { status = "unchanged", area_count = count } end
    if state == "absent" then
        if type(dimensions) ~= "table" or not (tonumber(dimensions.width) and tonumber(dimensions.height)) then
            error("Lightroom reported no dimensions for this photo", 0)
        end
        writeFilters(catalog, photo, DustFilter.withRequest(before.entries, dimensions.width, dimensions.height))
    end

    local ok, result = LrTasks.pcall(function()
        if not DevelopSession.waitFor(function()
            local now = read(catalog, photo)
            return DustFilter.state(now.entries) ~= "absent" and DustFilter.othersKept(before.entries, now.entries)
        end, SAVE_WAIT_SECONDS) then error("Lightroom did not save the Dust setting", 0) end
        return compute(catalog, photo, before)
    end)
    if ok then return result end
    return { status = "failed", reason = tostring(result) .. "; " .. restore(catalog, photo, before) }
end

function HandlerDust.remove(args, context)
    requirePhotoIds(args.photo_ids)
    requireSupport()
    local catalog = LrApplication.activeCatalog()
    local startedAt = LrDate.currentTime()
    local resolved = PhotoLookup.resolveManyForWrite(catalog, args.photo_ids)
    local counts = { applied = 0, none_found = 0, unchanged = 0, skipped = 0, failed = 0 }
    local results, remaining, seen = {}, {}, {}

    DevelopSession.run(TOOL, catalog, false, function()
        for index, entry in ipairs(resolved) do
            local result
            if #remaining > 0 or (context and context:isCanceled())
                or LrDate.currentTime() - startedAt >= TIME_BUDGET_SECONDS then
                remaining[#remaining + 1] = tostring(entry.id)
            elseif not entry.photo then
                result = { status = "skipped", reason = "photo not found" }
            elseif seen[entry.photo] then
                result = { status = "skipped", reason = "duplicate" }
            else
                seen[entry.photo] = true
                local ok, value = LrTasks.pcall(removeDust, catalog, entry.photo)
                result = ok and value or { status = "failed", reason = tostring(value) }
            end
            if result then
                result.id = tostring(entry.id)
                counts[result.status] = counts[result.status] + 1
                results[#results + 1] = result
                if context then context:report(index, #resolved, ACTION .. ": " .. result.id) end
            end
            if LrTasks.yield then LrTasks.yield() end
        end
    end)

    Log.info(string.format("removeDust: %d applied, %d none found, %d unchanged, %d skipped, %d failed, %d not reached",
        counts.applied, counts.none_found, counts.unchanged, counts.skipped, counts.failed, #remaining))
    local complete = #remaining == 0
    return {
        success = complete and counts.failed == 0,
        complete = complete,
        applied = counts.applied,
        none_found = counts.none_found,
        unchanged = counts.unchanged,
        skipped = counts.skipped,
        failed = counts.failed,
        results = results,
        remaining_ids = not complete and remaining or nil,
        seconds = math.floor((LrDate.currentTime() - startedAt) * 10 + 0.5) / 10,
    }
end

return HandlerDust
