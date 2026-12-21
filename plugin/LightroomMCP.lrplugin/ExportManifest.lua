local LrStringUtils = import 'LrStringUtils'
local ExportFile = require 'ExportFile'
local PathForms = require 'PathForms'
local PhotoSummary = require 'PhotoSummary'

local ExportManifest = {}

function ExportManifest.new(catalog, entries, photos)
    local raw = catalog:batchGetRawMetadata(photos, { 'uuid' })
    local manifest = { catalogId = PhotoSummary.catalogId(catalog), rows = {}, targets = {}, paths = {} }
    for i, entry in ipairs(entries) do
        local photo = entry.photo
        local row = { status = "missing" }
        if photo then
            row.id = tostring(photo.localIdentifier)
            row.uuid = (raw[photo] or {}).uuid
            row.status = "not_attempted"
            manifest.targets[#manifest.targets + 1] = row
        end
        manifest.rows[i] = row
    end
    return manifest
end

local function uncertain(row)
    row.status = "uncertain"
    row.metadata_incomplete = nil
    row.path, row.bytes, row.width, row.height, row.format = nil, nil, nil, nil, nil
end

-- A later overwrite invalidates even a previously verified proof.
local function attach(manifest, row, path, fileUtils)
    local key = LrStringUtils.lower(PathForms.toNfd(path))
    local previous = manifest.paths[key]
    manifest.paths[key] = row or false
    if previous then uncertain(previous) end
    if not row then return end
    if previous ~= nil or not row.uuid or #path > 4096 then
        uncertain(row)
        return
    end
    row.status, row.path = "exported", path
    local extension = path:match("%.([%w]+)$")
    if extension then
        local format = extension:lower()
        row.format = ({ jpg = "jpeg", tif = "tiff" })[format] or format
    end
    local ok = pcall(ExportFile.inspect, row, fileUtils)
    if not ok or not row.width or not row.bytes or not row.format then row.metadata_incomplete = true end
end

-- Only a one-to-one match inside this session proves identity. A rendition
-- without an id can be any unmatched photo, including one apparently skipped.
function ExportManifest.finishGroup(manifest, first, count, outcomes, skip, failed, fileUtils)
    local targets, seen = {}, {}
    for i = first, first + count - 1 do
        local row = manifest.targets[i]
        if targets[row.id] ~= nil then targets[row.id] = false else targets[row.id] = row end
    end
    for _, outcome in ipairs(outcomes) do
        if outcome.id then seen[outcome.id] = (seen[outcome.id] or 0) + 1 end
    end
    local unmatched, anonymousFailure = 0, nil
    for _, outcome in ipairs(outcomes) do
        local row = seen[outcome.id] == 1 and targets[outcome.id] or nil
        if not row then unmatched = unmatched + 1 end
        if outcome.reason then
            failed[#failed + 1] = { id = row and row.id, reason = outcome.reason }
            if not outcome.id then anonymousFailure = failed[#failed] end
            if row then row.status = "failed" end
        else
            attach(manifest, row, outcome.path, fileUtils)
        end
    end
    local skipped = 0
    for i = first, first + count - 1 do
        local row = manifest.targets[i]
        if row.status == "not_attempted" then
            -- One outcome per target and all other ids matched uniquely.
            -- Elimination can recover a retry id, never a proof path.
            if unmatched == 1 and anonymousFailure and #outcomes == count then
                anonymousFailure.id = row.id
                row.status = "failed"
                unmatched = 0
            elseif unmatched > 0 then
                uncertain(row)
            elseif skip then
                row.status = "skipped"
                skipped = skipped + 1
            else
                row.status = "failed"
                failed[#failed + 1] = { id = row.id, reason = "Lightroom rendered no file" }
            end
        end
    end
    if unmatched > 0 then manifest.unmatched = (manifest.unmatched or 0) + unmatched end
    return skipped
end

return ExportManifest
