local JPEG_SIDECAR_RAW_EXTENSIONS = {}
local IMPORTABLE_EXTENSIONS = {}
for ext in ([[
    3fr ari arw bay cap cr2 cr3 crw dcr dcs drf eip erf fff gpr iiq k25 kdc mdc mef mos mrw
    nef nrw orf ori pef ptx pxn raf raw rw2 rwl sr2 srf srw x3f
]]):gmatch("%S+") do
    JPEG_SIDECAR_RAW_EXTENSIONS[ext] = true
    IMPORTABLE_EXTENSIONS[ext] = true
end
for ext in ([[
    dng avif heic heif hif jpe jpeg jpg jxl png psb psd tif tiff
]]):gmatch("%S+") do
    IMPORTABLE_EXTENSIONS[ext] = true
end

return { importable = IMPORTABLE_EXTENSIONS, sidecarRaw = JPEG_SIDECAR_RAW_EXTENSIONS }
