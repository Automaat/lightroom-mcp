local fake = require 'fake_mask_develop'

local function setup()
    local ctx = fake.build({
        photos = {
            { id = "1", selectedMask = "other", masks = { other = { local_Exposure = -1 }, main = { local_Exposure = 2 } } },
            { id = "2", selectedMask = "previous", masks = { previous = {} } },
        },
        modules = { "HandlerMaskVisibility", "MaskSelection", "DevelopSession" },
        handler = "HandlerMaskVisibility",
    })
    ctx.mode, ctx.component, ctx.toggles = "masking", "other-tool", 0
    ctx.masks = {
        { ID = "main", Hidden = false, Tools = { { ID = "a", Hidden = false }, { ID = "b", Hidden = true } } },
        { ID = "other", Hidden = true, Tools = { { ID = "other-tool", Hidden = false } } },
    }
    local c = ctx.controller
    c.getAllMasks = function()
        assert.are.equal("develop", ctx.module)
        assert.are.equal(ctx.photos[1], ctx.active)
        return fake.deepCopy(ctx.masks)
    end
    c.getSelectedTool = function() return ctx.mode end
    c.selectTool = function(mode)
        ctx.mode = mode
        ctx.selectedMaskOf[ctx.active], ctx.component = nil, nil
    end
    c.getSelectedMask = function() return ctx.selectedMaskOf[ctx.active] end
    c.selectMask = function(id)
        assert.are.equal("masking", ctx.mode)
        ctx.selectedMaskOf[ctx.active], ctx.component = id, nil
    end
    c.getSelectedMaskTool = function() return ctx.component end
    c.selectMaskTool = function(id) ctx.component = id end
    c.toggleHideMask = function(id)
        assert.are.equal("main", id)
        assert.are.equal(id, c.getSelectedMask())
        ctx.toggles = ctx.toggles + 1
        ctx.masks[1].Hidden = not ctx.masks[1].Hidden
    end
    c.toggleHideMaskTool = function(id)
        assert.are.equal("main", c.getSelectedMask())
        assert.are.equal("a", id)
        assert.are.equal(id, c.getSelectedMaskTool())
        ctx.toggles = ctx.toggles + 1
        ctx.masks[1].Tools[1].Hidden = not ctx.masks[1].Tools[1].Hidden
    end
    function ctx.set(hidden, tool, mask)
        return ctx.Handler.setMaskVisibility({ photo_id = 1, mask_id = mask or "main", tool_id = tool, hidden = hidden })
    end
    return ctx
end

local function assertRestored(ctx)
    assert.are.equal("library", ctx.module)
    assert.are.equal(ctx.photos[1], ctx.active)
    assert.are.equal("masking", ctx.mode)
    assert.are.equal("other", ctx.controller.getSelectedMask())
    assert.are.equal("other-tool", ctx.component)
    assert.are.same({}, ctx.calls.setValue)
end

local function fails(fn, message)
    local ok, err = pcall(fn)
    assert.is_false(ok)
    assert.matches(message, tostring(err), 1, true)
end

describe("set_mask_visibility", function()
    for _, kind in ipairs({ "mask", "component" }) do
        it("sets just the " .. kind .. " flag once per change and preserves adjustments and selections", function()
            local ctx = setup()
            local id = kind == "component" and "a" or nil
            if id then ctx.masks[1].Hidden = true end
            local expected = fake.deepCopy(ctx.masks)
            local target = id and expected[1].Tools[1] or expected[1]
            for i, hidden in ipairs({ true, false }) do
                target.Hidden = hidden
                for _, changed in ipairs({ true, false }) do
                    assert.are.same({ success = true, photo_id = "1", mask_id = "main", tool_id = id,
                        hidden = hidden, changed = changed }, ctx.set(hidden, id))
                    assert.are.equal(i, ctx.toggles)
                    assert.are.same(expected, ctx.masks)
                    assertRestored(ctx)
                end
            end
        end)
    end

    it("rejects unknown, mismatched and malformed targets before selecting or toggling", function()
        local ctx = setup()
        fails(function() ctx.set(true, nil, "missing") end, "Mask not found")
        fails(function() ctx.set(true, "missing") end, "Tool not found")
        fails(function() ctx.set(true, "other-tool") end, "Tool not found")
        fails(function() ctx.set(true, "") end, "tool_id")
        fails(function() ctx.set("true") end, "boolean")
        ctx.masks[1].Tools[1].Hidden = nil
        fails(function() ctx.set(false, "a") end, "did not report visibility")
        assert.are.equal(0, ctx.toggles)
        assertRestored(ctx)
    end)

    it("waits for a delayed read-back without repeating the toggle", function()
        local ctx = setup()
        local read, lag = ctx.controller.getAllMasks, 3
        ctx.controller.getAllMasks = function()
            local masks = read()
            if ctx.toggles > 0 and lag > 0 then
                lag = lag - 1
                masks[1].Hidden = false
            end
            return masks
        end
        assert.is_true(ctx.set(true).changed)
        assert.are.equal(0, lag)
        assert.are.equal(1, ctx.toggles)
        assertRestored(ctx)
    end)

    it("waits for masks to load and tolerates a transient error after the toggle", function()
        local ctx = setup()
        local read, loading, confirming = ctx.controller.getAllMasks, true, true
        ctx.controller.getAllMasks = function()
            if loading then
                loading = false
                return {}
            end
            if ctx.toggles > 0 and confirming then
                confirming = false
                error("still loading")
            end
            return read()
        end
        assert.is_true(ctx.set(true, "a").changed)
        assert.is_false(confirming)
        assert.is_false(ctx.set(true, "a").changed)
        assert.are.equal(1, ctx.toggles)
        assert.are.same({ true }, ctx.calls.stopTracking)
        assertRestored(ctx)
    end)

    it("reports a persistent SDK read error without toggling again", function()
        local ctx = setup()
        local read = ctx.controller.getAllMasks
        ctx.controller.getAllMasks = function()
            if ctx.toggles > 0 then error("read unavailable") end
            return read()
        end
        fails(function() ctx.set(true) end, "read unavailable")
        assert.are.equal(1, ctx.toggles)
        assertRestored(ctx)
    end)

    it("rechecks the flag after selection yields", function()
        local ctx = setup()
        local choose = ctx.controller.selectMaskTool
        ctx.controller.selectMaskTool = function(id)
            choose(id)
            if id == "a" then ctx.masks[1].Tools[1].Hidden = true end
        end
        assert.is_false(ctx.set(true, "a").changed)
        assert.are.equal(0, ctx.toggles)
        assertRestored(ctx)
    end)

    it("restores selection on refused selection, SDK error and failed verification", function()
        local ctx = setup()
        local choose = ctx.controller.selectMaskTool
        ctx.controller.selectMaskTool = function(id) if id ~= "a" then choose(id) end end
        fails(function() ctx.set(true, "a") end, "could not select")
        assertRestored(ctx)
        ctx.controller.selectMaskTool = choose
        ctx.controller.toggleHideMaskTool = function() error("SDK error") end
        fails(function() ctx.set(true, "a") end, "SDK error")
        assertRestored(ctx)
        ctx.controller.toggleHideMask = function() ctx.toggles = ctx.toggles + 1 end
        fails(function() ctx.set(true) end, "did not confirm")
        assert.are.equal(1, ctx.toggles)
        assertRestored(ctx)
    end)

    it("restores an existing component on the same mask, a mask alone, or an empty panel", function()
        local ctx = setup()
        ctx.module, ctx.selectedMaskOf[ctx.active], ctx.component = "develop", "main", "b"
        ctx.set(true, "a")
        assert.are.equal("b", ctx.component)
        ctx.component = nil
        ctx.set(false, "a")
        assert.is_nil(ctx.component)
        assert.are.equal("main", ctx.controller.getSelectedMask())
        ctx.selectedMaskOf[ctx.active] = nil
        ctx.set(true)
        assert.is_nil(ctx.controller.getSelectedMask())
        assert.are.equal("masking", ctx.mode)
        assert.are.equal("develop", ctx.module)
    end)

    it("returns to the previous Develop tool", function()
        local ctx = setup()
        ctx.module, ctx.mode = "develop", "crop"
        ctx.set(true)
        assert.are.equal("crop", ctx.mode)
    end)

    it("reports when reopening the panel leaves a mask selected after a change", function()
        local ctx = setup()
        ctx.module, ctx.selectedMaskOf[ctx.active], ctx.component = "develop", nil, nil
        ctx.controller.selectTool = function(mode) ctx.mode = mode end
        fails(function() ctx.set(true) end, "Visibility changed")
        assert.are.equal(1, ctx.toggles)
        assert.is_false(ctx.set(true).changed)
    end)

    it("restores the original photo's mask and tool after switching photos", function()
        local ctx = setup()
        ctx.module, ctx.active, ctx.component = "develop", ctx.photos[2], "previous-tool"
        ctx.set(true, "a")
        assert.are.equal(ctx.photos[2], ctx.active)
        assert.are.equal("previous", ctx.controller.getSelectedMask())
        assert.are.equal("previous-tool", ctx.component)
        assert.are.equal("develop", ctx.module)
    end)
end)
