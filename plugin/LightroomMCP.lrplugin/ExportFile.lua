local ExportFile = {}

-- Read only the header. Source dimensions and export constraints cannot tell
-- us the size of the rendered file (crop, rotation, no-enlarge, etc.).
local function number(data, pos, count, little)
    if pos + count - 1 > #data then return nil end
    local value = 0
    for i = 0, count - 1 do
        value = value * 256 + data:byte(pos + (little and count - i - 1 or i))
    end
    return value
end

local function jpeg(data)
    local pos = 3
    while data:byte(pos) == 255 do
        repeat pos = pos + 1 until data:byte(pos) ~= 255
        local marker = data:byte(pos)
        local length = number(data, pos + 1, 2)
        if not length or length < 2 or marker == 218 or marker == 217 then return end
        if marker >= 192 and marker <= 207 and marker ~= 196 and marker ~= 200 and marker ~= 204 then
            if length < 8 then return end
            return number(data, pos + 6, 2), number(data, pos + 4, 2)
        end
        pos = pos + 1 + length
    end
end

-- Only ordinary TIFF. In a raw file the first IFD can be a thumbnail.
local function tiff(data, little)
    local pos = number(data, 5, 4, little)
    if not pos or pos < 8 then return end
    local count = number(data, pos + 1, 2, little)
    if not count or pos + 2 + count * 12 > #data then return end
    local sizes = {}
    for offset = pos + 3, pos + 2 + count * 12, 12 do
        local tag = number(data, offset, 2, little)
        local kind = number(data, offset + 2, 2, little)
        if (tag == 256 or tag == 257) and (kind == 3 or kind == 4)
            and number(data, offset + 4, 4, little) == 1 then
            sizes[tag] = number(data, offset + 8, kind == 3 and 2 or 4, little)
        end
    end
    return sizes[256], sizes[257]
end

local function dimensions(data, format)
    if data:sub(1, 2) == "\255\216" then
        return jpeg(data)
    elseif data:sub(1, 8) == "\137PNG\r\n\26\n" and data:sub(13, 16) == "IHDR" then
        return number(data, 17, 4), number(data, 21, 4)
    elseif data:sub(1, 4) == "8BPS" then
        return number(data, 19, 4), number(data, 15, 4)
    elseif format == "tiff" then
        if data:sub(1, 4) == "II\42\0" then return tiff(data, true) end
        if data:sub(1, 4) == "MM\0\42" then return tiff(data, false) end
    end
end

function ExportFile.inspect(row, fileUtils)
    local file = io.open(row.path, "rb")
    if file then
        local data = file:read(262144)
        file:close()
        if data then
            local width, height = dimensions(data, row.format)
            if width and height and width > 0 and height > 0 then
                row.width, row.height = width, height
            end
        end
    end
    row.bytes = fileUtils.fileAttributes(row.path).fileSize
end

return ExportFile
