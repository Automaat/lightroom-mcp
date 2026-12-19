local FavoriteNames = {}

-- A copied Lightroom list is one CSV record. For a table, select only
-- the requested header so client notes cannot become photo candidates.
local function field(text, cursor)
    local start = text:find("[^ \t]", cursor) or (#text + 1)
    if text:sub(start, start) ~= '"' then
        local stop = text:find('[,"\r\n]', start) or (#text + 1)
        if text:sub(stop, stop) == '"' then error("Unexpected quote in favorites", 0) end
        local last = stop - 1
        while last >= start and text:sub(last, last):find("[ \t]") do last = last - 1 end
        return text:sub(start, last), stop
    end

    local parts = {}
    local i = start + 1
    while true do
        local quote = text:find('"', i, true)
        if not quote then error("Unclosed quote in favorites", 0) end
        parts[#parts + 1] = text:sub(i, quote - 1)
        if text:sub(quote + 1, quote + 1) ~= '"' then
            local stop = text:find("[^ \t]", quote + 1) or (#text + 1)
            if stop <= #text and not text:sub(stop, stop):find("[,\r\n]") then
                error("Unexpected text after quoted favorite", 0)
            end
            return table.concat(parts), stop
        end
        parts[#parts + 1] = '"'
        i = quote + 2
    end
end

function FavoriteNames.parse(text, header)
    if type(text) ~= "string" or #text > 65536 then error("Supply up to 65536 bytes of favorites", 0) end
    local names, column, width = {}, nil, nil
    local function add(name)
        if #name > 1024 or name:find("[/\\%c]") or name:match("^%s*$") then
            error("Expected a filename, without a path or control characters", 0)
        end
        if #names >= 100 then error("Preview up to 100 favorites at a time", 0) end
        names[#names + 1] = name
    end

    local cursor = text:sub(1, 3) == "\239\187\191" and 4 or 1
    while cursor <= #text do
        local row, separator = {}, nil
        repeat
            row[#row + 1], cursor = field(text, cursor)
            separator = text:sub(cursor, cursor)
            cursor = cursor + 1
        until separator ~= ","
        if separator == "\r" and text:sub(cursor, cursor) == "\n" then cursor = cursor + 1 end
        if #row > 1 or row[1] ~= "" then
            if not header then
                for _, name in ipairs(row) do add(name) end
            elseif not column then
                width = #row
                for i, label in ipairs(row) do
                    if label == header then
                        if column then error("Duplicate filename column", 0) end
                        column = i
                    end
                end
                if not column then error("Missing filename column", 0) end
            else
                if #row ~= width then error("Wrong number of CSV columns", 0) end
                add(row[column])
            end
        end
    end
    if #names == 0 then error("No favorites supplied", 0) end
    return names
end

return FavoriteNames
