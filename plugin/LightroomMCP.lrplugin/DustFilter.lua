-- Lightroom stores Remove > Dust as one entry of FilterList.Filters, next to
-- Denoise ("Enhance"). An entry without Images is a request: updateAISettings
-- detects the dust of that photo and fills Images, one per removed area, or
-- drops the entry when it finds none (live check on LrC 16.1.0).
local DustFilter = {}

DustFilter.NAME = "Dust Removal"

-- What Lightroom keeps of a Dust-only preset once applied: identical for every
-- photo, with none of the preset photo's detected areas.
local REQUEST = {
    CompressedSettings = "CD611670FD9CF45A09C006978250C355",
    FilterID = 6,
    MinDisplayVersion = 285212672,
    MinEditVersion = 285540352,
    Name = "Dust Removal",
    OrderIndexD = 1,
    OrderIndexN = 750000000,
    Table_CD611670FD9CF45A09C006978250C355 = [==[}3000[s7^pk95Jad'IwSmd?GvWM(4C4)2BRIY9@^fYXfRTNmg2:X=c{:LXF!'(}$(Bu5Shn3Giz^bc2jC{^zgdgU%sXd#'DWQ4[*vrB*MQp]ho0E:Rpfd6lu4'Vr]^k(OmsF)f)x%5ym/:oSG%dCRTo0Nh4%MSGk$@t1ss:9VIIHefd3iuQSG{i1{iPbrGebi1GqB{R'Zyx4es:i]Y*{f5B]tj$b*'#$8/0TqvM(I1a+*f]=`N+q=Gf:QDx'UUb]VxND1M-hFI69}{1DwGR=FMxgW*4AszXXO0yJ.z**l3$uL1]==],
    Title = "$$$/CRaw/Filter/DustRemoval/FilterPanelTitle=Dust Removal",
}

local BOUNDS = {
    "SrcBoundsTop", "SrcBoundsLeft", "SrcBoundsBottom", "SrcBoundsRight",
    "DstBoundsTop", "DstBoundsLeft", "DstBoundsBottom", "DstBoundsRight",
    "SrcDefaultCropAreaTop", "SrcDefaultCropAreaLeft", "SrcDefaultCropAreaBottom", "SrcDefaultCropAreaRight",
    "DstDefaultCropAreaTop", "DstDefaultCropAreaLeft", "DstDefaultCropAreaBottom", "DstDefaultCropAreaRight",
}

-- The entries of FilterList, or nil and a reason when the format is unknown.
function DustFilter.entries(settings)
    local list = settings.FilterList
    if list == nil then return {} end
    if type(list) ~= "table" then return nil, "FilterList is not a table" end
    if next(list) == nil then return {} end
    if type(list.Filters) ~= "table" then return nil, "FilterList has no Filters" end
    for key in pairs(list) do
        if key ~= "Filters" then return nil, "unknown FilterList key " .. tostring(key) end
    end
    local seen = {}
    for _, entry in ipairs(list.Filters) do
        if type(entry) ~= "table" or type(entry.Name) ~= "string" then return nil, "unknown filter format" end
        if entry.Name == DustFilter.NAME and seen[entry.Name] then return nil, "more than one Dust filter" end
        seen[entry.Name] = true
    end
    return list.Filters
end

-- "absent", "pending" (requested, not computed) or "computed" with its area count.
function DustFilter.state(entries)
    for _, entry in ipairs(entries) do
        if entry.Name == DustFilter.NAME then
            local count = type(entry.Images) == "table" and #entry.Images or 0
            if count > 0 then return "computed", count end
            return "pending"
        end
    end
    return "absent"
end

-- Lightroom raises a visible "Invalid parameters for constructing an AgRect"
-- error for a filter without bounds, so a request always carries them. It
-- replaces them with the photo's own while computing.
function DustFilter.withRequest(entries, width, height)
    local request = {}
    for key, value in pairs(REQUEST) do request[key] = value end
    for _, key in ipairs(BOUNDS) do
        request[key] = key:find("Bottom", 1, true) and height or key:find("Right", 1, true) and width or 0
    end
    local filters = {}
    for i, entry in ipairs(entries) do filters[i] = entry end
    filters[#filters + 1] = request
    return { Filters = filters }
end

-- Writing FilterList replaces every filter, so the others must read back with
-- the same settings and still computed.
function DustFilter.othersKept(before, after)
    local function signatures(entries)
        local result, count = {}, 0
        for _, entry in ipairs(entries) do
            if entry.Name ~= DustFilter.NAME then
                local images = type(entry.Images) == "table" and #entry.Images or 0
                local key = entry.Name .. "|" .. tostring(entry.CompressedSettings) .. "|" .. images
                result[key] = (result[key] or 0) + 1
                count = count + 1
            end
        end
        return result, count
    end
    local left, leftCount = signatures(before)
    local right, rightCount = signatures(after)
    if leftCount ~= rightCount then return false end
    for key, count in pairs(left) do
        if right[key] ~= count then return false end
    end
    return true
end

return DustFilter
