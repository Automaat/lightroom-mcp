-- Photo-local state for this plug-in session. A catalog write can finish
-- before getDevelopSettings publishes its values, even within one editCount.
local Revision = {}
local generations, pending, checking = {}, {}, {}
local lastRestore = {}
local controllerPhoto

function Revision.generation(photo)
    return generations[photo.localIdentifier] or 0
end

function Revision.invalidate(photo)
    generations[photo.localIdentifier] = Revision.generation(photo) + 1
    lastRestore[photo.localIdentifier] = nil
end

-- A photo whose camera profile was not installed keeps its name in
-- MissingCameraProfile, which getDevelopSettings does not return. Lightroom
-- renders that profile, or the fallback, whatever CameraProfile says. Clear it
-- when a write names a profile (live check on LrC 16.1).
function Revision.forWrite(settings)
    if settings.CameraProfile == nil then return settings end
    local result = { MissingCameraProfile = "" }
    for key, value in pairs(settings) do result[key] = value end
    return result
end

-- DevelopSession serializes controller operations. They have their own
-- read-back loops, during which the stored settings can still be stale.
function Revision.controller(photo)
    controllerPhoto = photo and photo.localIdentifier
    if photo then Revision.invalidate(photo) end
end

function Revision.tolerance(key, value)
    if type(value) ~= "number" then return 0 end
    return key == "Exposure2012" and 0.005 or 1e-6
end

function Revision.equal(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    if #a ~= #b then return false end
    for i, value in ipairs(a) do if b[i] ~= value then return false end end
    return true
end

function Revision.matches(key, requested, saved)
    return Revision.equal(requested, saved) or (type(requested) == "number" and type(saved) == "number"
        and math.abs(saved - requested) <= Revision.tolerance(key, requested))
end

-- Merge outstanding fields so a later write to a different slider cannot
-- confirm an earlier one. Never retain entire SDK settings or mask data.
function Revision.wrote(photo, values, allowed)
    Revision.invalidate(photo)
    local id = photo.localIdentifier
    local entry = pending[id] or { values = {} }
    for key, value in pairs(type(values) == "table" and values or {}) do
        if not allowed or allowed[key] then entry.values[key] = value end
    end
    if next(entry.values) then pending[id] = entry end
end

function Revision.confirmed(photo, settings)
    local id = photo.localIdentifier
    if id == controllerPhoto then return false end
    local entry = pending[id]
    if not entry then return true end
    if type(settings) ~= "table" then return false end
    if entry.previous then
        local saved = require('BatchReceipt').fingerprint(settings)
        if saved == entry.previous then return false end
        if lastRestore[id] then lastRestore[id].saved = saved end
    end
    for key, value in pairs(entry.values) do
        if not Revision.matches(key, value, settings[key]) then return false end
    end
    pending[id] = nil
    return true
end

function Revision.beginCheck(photo)
    local id = photo.localIdentifier
    if checking[id] then return false end
    checking[id] = true
    return true
end

function Revision.endCheck(photo)
    checking[photo.localIdentifier] = nil
end

-- Lightroom does not expose a snapshot's settings before it is applied.
-- Do not restore over an unsettled write, or trust the pre-restore image.
function Revision.beforeRestore(photo)
    local settings = photo:getDevelopSettings()
    if checking[photo.localIdentifier] or type(settings) ~= "table" or not Revision.confirmed(photo, settings) then
        error("Develop edit still pending. Wait for Lightroom to confirm it before restoring.", 0)
    end
    return require('BatchReceipt').fingerprint(settings), Revision.generation(photo)
end

function Revision.restore(photo, snapshot, before, generation)
    local previous, current = Revision.beforeRestore(photo)
    if generation ~= current or before ~= previous then error("Develop settings changed before restore", 0) end
    -- Retrying a confirmed restore cannot publish another change. Skip the
    -- SDK call only for the same snapshot and the same complete settings.
    local id = photo.localIdentifier
    local last = lastRestore[id]
    if last and last.saved == previous and last.snapshotId == snapshot.snapshotID
        and last.globalId == snapshot.id_global and last.name == snapshot.name then return end
    photo:applyDevelopSnapshot(snapshot.snapshotID)
    Revision.invalidate(photo)
    lastRestore[id] = { snapshotId = snapshot.snapshotID, globalId = snapshot.id_global, name = snapshot.name }
    pending[id] = { values = {}, previous = previous }
end

return Revision
