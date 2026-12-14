-- Catalog write helpers for bulk metadata tools.
--
-- A function passed to withWriteAccessDo cannot yield. While it runs, no other
-- plug-in task runs either: not the heartbeat ping, not a 2-photo read. When
-- Lightroom also writes XMP sidecars for every changed photo ("Automatically
-- write changes into XMP"), one write transaction over hundreds of raw files
-- can hold the catalog long past the server's request timeout. The client
-- then sees a bare timeout, retries or sends more work, and Lightroom looks
-- hung for minutes.
--
-- `chunked` splits a bulk write into short transactions, yields between them
-- so pings and reads get a turn, stops at a chunk boundary when the request is
-- cancelled (the server sends cancel when it gives up on a call), and reports
-- how far it got. `write` waits a bounded time for the write gate and turns a
-- blocked gate into a clear "Lightroom is busy" error.

local LrTasks = import 'LrTasks'

local CatalogWrite = {}

-- Photos per write transaction. Small enough that one transaction (plus the
-- XMP writes Lightroom queues for it) finishes well inside the server timeout
-- on large raw files; large enough that a 1000-photo call is ~20 undo steps.
CatalogWrite.CHUNK_SIZE = 50

-- How long to wait for another task's write transaction (Lightroom's own, or
-- another tool call's) before giving up with BUSY_MESSAGE.
CatalogWrite.WAIT_SECONDS = 10

CatalogWrite.BUSY_MESSAGE = "Lightroom is busy: the catalog write lock is held by another task "
    .. "(another write, or Lightroom saving metadata/XMP to files). Nothing was written by this step; "
    .. "wait for Lightroom to settle and retry."

local function yield()
    if LrTasks.yield then LrTasks.yield() end
end

local function isBlockedError(err)
    local text = tostring(err)
    return text:find("blocked by another write access", 1, true) ~= nil
        or text:find("could not execute action", 1, true) ~= nil
end

-- One write transaction. Waits up to WAIT_SECONDS for the gate; if it does
-- not open, raises BUSY_MESSAGE instead of Lightroom's raw "blocked" error or
-- an indefinite wait.
function CatalogWrite.write(catalog, actionName, fn, waitSeconds)
    local ran = false
    local timedOut = false
    local ok, err = LrTasks.pcall(function()
        catalog:withWriteAccessDo(actionName, function()
            ran = true
            fn()
        end, {
            timeout = waitSeconds or CatalogWrite.WAIT_SECONDS,
            callback = function() timedOut = true end,
        })
    end)
    if not ok then
        if not ran and isBlockedError(err) then error(CatalogWrite.BUSY_MESSAGE, 0) end
        error(err, 0)
    end
    if timedOut or not ran then error(CatalogWrite.BUSY_MESSAGE, 0) end
end

-- Runs fn(item) for every item, CHUNK_SIZE items per write transaction.
-- Returns { done = <items processed>, cancelled = <bool> }.
-- If a chunk fails, the chunks before it stay committed, so the error says
-- how many items were already written.
function CatalogWrite.chunked(catalog, actionName, items, fn, context, chunkSize)
    local size = chunkSize or CatalogWrite.CHUNK_SIZE
    local total = #items
    local done = 0
    local ok, err = LrTasks.pcall(function()
        local start = 1
        while start <= total do
            if context and context.isCanceled and context:isCanceled() then
                return
            end
            local stop = math.min(start + size - 1, total)
            CatalogWrite.write(catalog, actionName, function()
                for i = start, stop do fn(items[i]) end
            end)
            done = stop
            if context and context.report then
                context:report(done, total, string.format("%s: %d of %d", actionName, done, total))
            end
            start = stop + 1
            if start <= total then yield() end
        end
    end)
    if not ok then
        local message = tostring(err)
        if done > 0 then
            message = string.format("%s (%d of %d items were already written before this error)",
                message, done, total)
        end
        error(message, 0)
    end
    return { done = done, cancelled = done < total }
end

return CatalogWrite
