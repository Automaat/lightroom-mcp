local LrDate = import 'LrDate'
local BatchReceipt = require 'BatchReceipt'
local CheckedDevelop = require 'CheckedDevelop'

local BatchReview = {}
local session = import('LrUUID').generateUUID()

local function review(request, context, resolve)
    local catalog, targets, missing = resolve(request)
    local check = CheckedDevelop.run(catalog, targets, missing, { dry_run = true }, context)
    if check.cancelled then error("Review cancelled. Preview again.", 0) end
    local proposal = {
        action = request.items and "set_develop_settings" or "update_ai_settings",
        catalog_id = check.catalog_id, pre_edit_snapshot = true,
        changes = {}, excluded = {}, warnings = {
            "Each write requires a new snapshot. Stopping does not undo completed writes.",
        },
    }
    if request.ai_photo_ids then
        table.insert(proposal.warnings, "AI updates can open dialogs. Only saved mask markers are verified.")
    end
    local approved = {}
    for i, row in ipairs(check.results) do
        local changed = row.ai_components ~= nil
        local unavailable = false
        for _, field in pairs(row.settings or {}) do
            if field.status ~= "unchanged" then changed = true end
            if field.status == "unavailable" then unavailable = true end
        end
        if row.state == "preview" and changed then
            if unavailable then
                table.insert(proposal.warnings, "Photo " .. row.photo_id .. " has unavailable before values.")
            end
            targets[i].expected = row.revision
            table.insert(approved, targets[i])
            table.insert(proposal.changes, row)
        else
            table.insert(proposal.excluded, {
                photo_id = row.photo_id, reason = row.reason or (row.state == "preview" and "unchanged" or row.state),
            })
        end
    end
    for _, id in ipairs(missing) do
        table.insert(proposal.excluded, { photo_id = tonumber(id), reason = "missing" })
    end
    proposal.revision = BatchReceipt.fingerprint({ session, proposal })
    return proposal, catalog, approved
end

function BatchReview.preview(request, context, resolve)
    local proposal = review(request, context, resolve)
    return proposal
end

function BatchReview.apply(approval, context, resolve)
    -- Recheck the entire proposal before the first snapshot. CheckedDevelop
    -- checks each bound revision again inside both of its write gates.
    local proposal, catalog, approved = review(approval.request, nil, resolve)
    if proposal.revision ~= approval.revision or #approved == 0 then
        error("Batch changed or empty. Preview again before approving.", 0)
    end
    local deadline = LrDate.currentTime() + 240
    local progress = {
        isCanceled = function() return (context and context:isCanceled()) or LrDate.currentTime() >= deadline end,
        report = function(_, i, total)
            if context then context:report(i, total, proposal.action) end
        end,
    }
    local result = CheckedDevelop.run(catalog, approved, {}, { pre_edit_snapshot = true }, progress)
    result.action = proposal.action
    result.recovery = "Inspect History and snapshots, including on skipped photos. Preview only remaining_ids again."
    if approval.request.ai_photo_ids then
        result.ai_updated_ids, result.ai_failed_ids, result.pending_ai_ids = {}, {}, {}
        for _, row in ipairs(result.results) do
            if row.state == "verified" then table.insert(result.ai_updated_ids, row.photo_id)
            elseif row.ai_attempted then table.insert(result.ai_failed_ids, row.photo_id)
            else table.insert(result.pending_ai_ids, row.photo_id) end
        end
        result.recovery = "Check AI Edit Status and snapshots, including on skipped photos. Preview only pending_ai_ids again."
    else
        -- Only this summary includes pre-write failures. Keep cancellation
        -- independent of whether a photo was skipped for another reason.
        result.remaining_ids = {}
        for i, row in ipairs(result.results) do
            if not approved[i].settingsAttempted then table.insert(result.remaining_ids, row.photo_id) end
        end
    end
    return result
end

return BatchReview
