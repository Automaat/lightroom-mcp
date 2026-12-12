local helper = require 'spec_helper'

local yields

local function load()
    yields = 0
    helper.installImport({
        LrTasks = { pcall = pcall, yield = function() yields = yields + 1 end },
    })
    package.loaded.CatalogWrite = nil
    return require 'CatalogWrite'
end

-- A catalog whose write gate records each transaction and its timeout params.
local function recordingCatalog(behaviour)
    local catalog = { transactions = {} }
    function catalog.withWriteAccessDo(_, name, fn, timeoutParams)
        local tx = { name = name, params = timeoutParams, items = 0 }
        table.insert(catalog.transactions, tx)
        catalog.current = tx
        if behaviour then return behaviour(fn, timeoutParams, #catalog.transactions) end
        fn()
    end
    return catalog
end

local function range(n)
    local items = {}
    for i = 1, n do items[i] = i end
    return items
end

describe("CatalogWrite.write", function()
    it("passes a bounded wait to withWriteAccessDo", function()
        local CatalogWrite = load()
        local catalog = recordingCatalog()
        local ran = false
        CatalogWrite.write(catalog, "Set Keywords", function() ran = true end)
        assert.is_true(ran)
        assert.are.equal(CatalogWrite.WAIT_SECONDS, catalog.transactions[1].params.timeout)
        assert.are.equal("function", type(catalog.transactions[1].params.callback))
    end)

    it("reports a busy catalog when the wait times out", function()
        local CatalogWrite = load()
        local catalog = recordingCatalog(function(_, params) params.callback() end)
        assert.has_error(function()
            CatalogWrite.write(catalog, "Set Keywords", function() end)
        end, CatalogWrite.BUSY_MESSAGE)
    end)

    it("turns Lightroom's 'blocked by another write access call' error into the busy message", function()
        local CatalogWrite = load()
        local catalog = recordingCatalog(function()
            error("LrCatalog:withWriteAccessDo: could not execute action 'Set Keywords'. "
                .. "It was blocked by another write access call, and no timeout parameters were provided.")
        end)
        assert.has_error(function()
            CatalogWrite.write(catalog, "Set Keywords", function() end)
        end, CatalogWrite.BUSY_MESSAGE)
    end)

    it("passes a handler error through unchanged", function()
        local CatalogWrite = load()
        local catalog = recordingCatalog()
        assert.has_error(function()
            CatalogWrite.write(catalog, "Set Keywords", function() error("Keyword not resolved: x", 0) end)
        end, "Keyword not resolved: x")
    end)
end)

describe("CatalogWrite.chunked", function()
    it("writes in transactions of CHUNK_SIZE and yields between them", function()
        local CatalogWrite = load()
        local catalog = recordingCatalog()
        local seen = {}
        local r = CatalogWrite.chunked(catalog, "Set Location", range(120), function(i)
            seen[#seen + 1] = i
            catalog.current.items = catalog.current.items + 1
        end, nil, 50)
        assert.are.same({ done = 120, cancelled = false }, r)
        assert.are.equal(3, #catalog.transactions)
        assert.are.same({ 50, 50, 20 },
            { catalog.transactions[1].items, catalog.transactions[2].items, catalog.transactions[3].items })
        assert.are.same(range(120), seen)
        assert.are.equal(2, yields)
    end)

    it("uses one transaction and never yields for a small call", function()
        local CatalogWrite = load()
        local catalog = recordingCatalog()
        CatalogWrite.chunked(catalog, "Set Location", range(2), function() end)
        assert.are.equal(1, #catalog.transactions)
        assert.are.equal(0, yields)
    end)

    it("stops at the next chunk boundary once the request is cancelled", function()
        local CatalogWrite = load()
        local catalog = recordingCatalog()
        local context = { cancelled = false }
        function context:isCanceled() return self.cancelled end
        local r = CatalogWrite.chunked(catalog, "Set Keywords", range(120), function(i)
            if i == 10 then context.cancelled = true end
        end, context, 50)
        assert.are.same({ done = 50, cancelled = true }, r)
        assert.are.equal(1, #catalog.transactions)
    end)

    it("reports progress after each chunk", function()
        local CatalogWrite = load()
        local catalog = recordingCatalog()
        local reports = {}
        local context = { isCanceled = function() return false end }
        function context:report(done, total) reports[#reports + 1] = done .. "/" .. total end
        CatalogWrite.chunked(catalog, "Set GPS", range(120), function() end, context, 50)
        assert.are.same({ "50/120", "100/120", "120/120" }, reports)
    end)

    it("says how many items were already written when a later chunk is blocked", function()
        local CatalogWrite = load()
        local catalog = recordingCatalog(function(fn, params, n)
            if n == 2 then params.callback() return end
            fn()
        end)
        local ok, err = pcall(CatalogWrite.chunked, catalog, "Set Keywords", range(120), function() end, nil, 50)
        assert.is_false(ok)
        assert.truthy(err:find(CatalogWrite.BUSY_MESSAGE, 1, true))
        assert.truthy(err:find("50 of 120 items were already written", 1, true))
    end)
end)
