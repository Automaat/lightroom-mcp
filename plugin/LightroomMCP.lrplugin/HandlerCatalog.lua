local LrApplication = import 'LrApplication'
local LrPathUtils = import 'LrPathUtils'
local LrDevelopController = import 'LrDevelopController'
local LrSelection = import 'LrSelection'

local GuardedMaskWrite = require 'GuardedMaskWrite'
local RuntimeSupport = require 'RuntimeSupport'
local pluginVersion = require('Info').VERSION

local HandlerCatalog = {}

function HandlerCatalog.getCatalogInfo(_params)
    local catalog = LrApplication.activeCatalog()
    local path = catalog:getPath()
    if type(path) ~= "string" or path == "" then
        error("Lightroom returned no path for the open catalog")
    end
    local version = LrApplication.versionTable and LrApplication.versionTable() or {}
    local capabilities = RuntimeSupport.features(version, LrDevelopController, catalog, LrSelection)
    capabilities.mask_geometry = GuardedMaskWrite.capability(version, capabilities.list_masks)
    capabilities.depth_range = GuardedMaskWrite.capability(version, capabilities.list_masks, true)
    return {
        path = path,
        name = LrPathUtils.removeExtension(LrPathUtils.leafName(path)),
        platform = WIN_ENV and "windows" or MAC_ENV and "macos" or "unknown",
        plugin_version = pluginVersion,
        capabilities = capabilities,
        lightroom_version = {
            major = version.major,
            minor = version.minor,
            revision = version.revision,
            build = version.build,
        },
    }
end

return HandlerCatalog
