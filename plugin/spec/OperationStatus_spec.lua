local helper = require 'spec_helper'

describe('write result recovery', function()
    local journal, path, originalTime, now
    local id = string.rep('1', 32)
    local function get()
        return journal.get({ operation_id = id })
    end

    before_each(function()
        originalTime, now = os.time, 100
        os.time = function() return now end
        path = '/private/test.lrcat'
        helper.installImport({ LrApplication = {
            activeCatalog = function() return helper.fakeCatalog({ path = path }) end,
        } })
        package.loaded.OperationStatus = nil
        journal = require 'OperationStatus'
    end)

    after_each(function()
        os.time = originalTime
        package.loaded.OperationStatus = nil
    end)

    it('never exposes another catalog or reuses an active or retained key', function()
        assert.same({ status = 'unknown' }, get())
        local entry = journal.start('apply_develop_preset', id)
        assert.are.equal('running', get().status)
        assert.has_error(function() journal.start('copy_develop_settings', id) end)
        path = '/different.lrcat'
        assert.same({ status = 'unknown' }, get())
        journal.finish(entry, true, { complete = true, applied = 5, pending_ai_ids = {},
            hello = 'credential', token = 'secret', message = 'secret', image = { data = 'bytes' },
            results = { { path = 'private' } }, failed = { } })
        assert.same({ status = 'unknown' }, get())
        path = '/private/test.lrcat'
        assert.same({ status = 'completed', action = 'apply_develop_preset',
            result = { complete = true, applied = 5, pending_ai_ids = {}, failed = 0 } }, get())
        assert.has_error(function() journal.start('apply_develop_preset', id) end)
    end)

    it('keeps #573 write completion separate from AI failures and pending work', function()
        local entry = journal.start('copy_develop_settings', id)
        local reply = { success = true, complete = true, copied = 3,
            ai_updated_ids = { 4 }, ai_failed_ids = { 5 }, pending_ai_ids = { 6 } }
        journal.finish(entry, true, reply)
        assert.are.equal('partial', get().status)
        assert.same(reply, get().result)
    end)

    it('keeps resume paths and counts explaining a partial adjustment', function()
        local entry = journal.start('import_photos', id)
        local paths = { '/original/one.jpg', 'D:/photos/two.jpg' }
        journal.finish(entry, true, { complete = false, remaining_paths = paths })
        assert.same(paths, get().result.remaining_paths)
        local resetId = string.rep('2', 32)
        local result = { success = false, complete = true, reset = 1, unchanged = 2, failed = 0 }
        journal.finish(journal.start('reset_develop_adjustments', resetId), true, result)
        assert.same(result, journal.get({ operation_id = resetId }).result)
    end)

    it('expires from completion and forgets tombstones without retaining handler errors', function()
        local entry = journal.start('export_photos', id)
        now = now + 3600
        assert.are.equal('running', get().status)
        journal.finish(entry, false, 'private error text')
        assert.same({ status = 'partial', action = 'export_photos', result = { success = false } }, get())
        now = now + 900
        assert.same({ status = 'expired' }, get())
        now = now + 900
        assert.same({ status = 'unknown' }, get())
    end)

    it('evicts the oldest finished record without losing running operations', function()
        local entry = journal.start('export_photos', id)
        for i = 1, 128 do
            now = now + 1
            journal.finish(journal.start('export_photos', string.format('%032x', i)), true, { exported = 1 })
        end
        assert.are.equal('running', get().status)
        assert.are.equal('unknown', journal.get({ operation_id = string.format('%032x', 1) }).status)
        journal.finish(entry, true, { remaining_ids = { '4', '/photo.jpg' } })
        assert.same({ '4', '/photo.jpg' }, get().result.remaining_ids)
    end)
end)
