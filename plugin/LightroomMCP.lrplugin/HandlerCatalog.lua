local LrApplication = import 'LrApplication'
local LrPathUtils = import 'LrPathUtils'

local HandlerCatalog = {}

function HandlerCatalog.getCatalogInfo(_params)
    local path = LrApplication.activeCatalog():getPath()
    if type(path) ~= "string" or path == "" then
        error("Lightroom returned no path for the open catalog")
    end
    local version = LrApplication.versionTable() or {}
    return {
        path = path,
        name = LrPathUtils.removeExtension(LrPathUtils.leafName(path)),
        lightroom_version = {
            major = version.major,
            minor = version.minor,
            revision = version.revision,
            build = version.build,
        },
    }
end

return HandlerCatalog
