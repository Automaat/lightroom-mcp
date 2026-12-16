local ProcessVersionLabel = {}

-- LrC 16.0 zh_CN returns localized display strings from getProcessVersion.
-- Keep the public MCP contract canonical and do not guess unknown versions.
function ProcessVersionLabel.canonical(value)
    if type(value) ~= 'string' then return nil end
    local number = value:match('^Version%s+([1-6])$')
        or value:match('^版本%s*([1-6])$')
    return number and ('Version ' .. number) or nil
end

return ProcessVersionLabel
