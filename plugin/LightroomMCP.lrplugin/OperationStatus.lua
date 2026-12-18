local LrApplication = import 'LrApplication'
local PhotoSummary = require 'PhotoSummary'

local OperationStatus = {}
local entries = {}
local LIMIT, TTL = 128, 15 * 60

local function keyFor(id)
    if type(id) ~= 'string' or #id ~= 32 or not id:match('^[0-9a-f]+$') then
        error('Invalid operation_id', 0)
    end
    return PhotoSummary.catalogId(LrApplication.activeCatalog()) .. id
end

-- Keep a short tombstone after discarding a result. Never evict a running
-- write, even if a Lightroom dialog holds it open past the retention time.
function OperationStatus.prune()
    local now = os.time()
    local count, oldest = 0, nil
    for key, entry in pairs(entries) do
        local age = entry.finished and now - entry.finished
        if age and age >= 2 * TTL then
            entries[key] = nil
        else
            count = count + 1
            if age and age >= TTL and entry.reply.status ~= 'expired' then entry.reply = { status = 'expired' } end
            if age and (not oldest or entry.finished < entries[oldest].finished) then oldest = key end
        end
    end
    return count, oldest
end

function OperationStatus.get(args)
    local key = keyFor(args.operation_id)
    OperationStatus.prune()
    return entries[key] and entries[key].reply or { status = 'unknown' }
end

function OperationStatus.start(action, id)
    local key = keyFor(id)
    local count, oldest = OperationStatus.prune()
    if entries[key] then error('Duplicate operation_id. Check get_operation_status before retrying.', 0) end
    if count >= LIMIT then
        if not oldest then error('Too many running operations', 0) end
        entries[oldest] = nil
    end
    local entry = { reply = { status = 'running', action = action } }
    entries[key] = entry
    return entry
end

-- Project scalar counts and photo selectors only. Never keep the request,
-- raw errors, messages, per-photo records, image bytes or arbitrary fields.
local function summaryOf(result)
    local summary = {}
    for _, field in ipairs({
        'success', 'complete', 'cancelled', 'dry_run', 'applied', 'copied', 'updated',
        'ai_updated', 'exported', 'imported', 'created', 'failed', 'removed', 'skipped', 'missing',
        'reset', 'changed', 'unchanged', 'amount_changed',
    }) do
        local value = result[field]
        if type(value) == 'number' or type(value) == 'boolean' then summary[field] = value end
        if type(value) == 'table' then summary[field] = #value end
    end
    for _, field in ipairs({
        'pending_ai_ids', 'remaining_ids', 'remaining_paths', 'ai_updated_ids', 'ai_failed_ids', 'missing_ids', 'unsupported_ids',
    }) do
        local ids = result[field]
        if type(ids) == 'table' then
            local copy = {}
            for i, id in ipairs(ids) do
                if i > 1000 or not (type(id) == 'number' or (type(id) == 'string' and #id <= 4096
                    and (id:match('^%d+$') or id:match('^[/\\]') or id:match('^%a:[/\\]')))) then
                    summary.incomplete = true
                    copy = nil
                    break
                end
                copy[i] = id
            end
            summary[field] = copy
        end
    end
    return summary
end

function OperationStatus.finish(entry, ok, result)
    local summary = ok and type(result) == 'table' and summaryOf(result) or { success = false }
    local partial = summary.cancelled or summary.complete == false or summary.success == false
        or summary.incomplete or (summary.failed or 0) ~= 0
        or #(summary.pending_ai_ids or {}) > 0 or #(summary.remaining_ids or {}) > 0
        or #(summary.remaining_paths or {}) > 0
        or #(summary.ai_failed_ids or {}) > 0
    entry.finished = os.time()
    entry.reply.status = partial and 'partial' or 'completed'
    entry.reply.result = summary
end

return OperationStatus
