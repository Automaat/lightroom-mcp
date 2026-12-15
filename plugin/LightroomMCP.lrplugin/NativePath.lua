local NativePath = {}

-- On Windows exists() accepts '/', but catalog:addPhoto() on LrC 16.0
-- rejects the same existing file. Normalize before lookup/copy/import so all
-- phases use one spelling. Do not change case or Unicode normalization.
function NativePath.fromInput(path)
    if type(path) ~= 'string' or path == '' then
        error('path must be a nonempty string', 0)
    end
    if WIN_ENV then return (path:gsub('/', '\\')) end
    return path
end

return NativePath
