--- Regression coverage for the bundled resource's script globs and load order.
--- Run from the repository root: lua5.4 tests/manifest_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local root = scriptDir .. '..'

local file = assert(io.open(root .. '/fxmanifest.lua', 'r'))
local manifest = file:read('*a')
file:close()

local required = {
    'modules/*?/shared/**/*.lua',
    'plugins/*?/shared/**/*.lua',
    'modules/*?/server/**/*.lua',
    'plugins/*?/server/**/*.lua',
    'modules/*?/client/**/*.lua',
    'plugins/*?/client/**/*.lua',
}
local sharedExamples = {
    'modules/*?/shared/**/*.lua.example',
    'plugins/*?/shared/**/*.lua.example',
}

-- Cfx MatchFiles enters recursive wildcard traversal when a path component
-- has a slash after it, but builds that traversal base with substr(0,
-- slashPos - 1). With a bare `*`, that drops the wildcard; `*?` leaves the
-- `*` in the prefix while keeping the segment non-empty.
local function cfxRecursiveBase(pattern)
    local firstSlash = assert(pattern:find('/', 1, true), 'pattern must have a slash')
    local slash = assert(pattern:find('/', firstSlash + 1, true), 'pattern must have a directory wildcard slash')
    return pattern:sub(1, slash - 2)
end

assert(cfxRecursiveBase('modules/*/shared/**/*.lua') == 'modules/',
    'regression fixture no longer models Cfx dropping the bare directory wildcard')
assert(cfxRecursiveBase('modules/*?/shared/**/*.lua') == 'modules/*',
    'Cfx-safe wildcard must preserve the module directory wildcard for recursive traversal')

for _, pattern in ipairs(required) do
    assert(manifest:find("'" .. pattern .. "'", 1, true),
        'fxmanifest.lua is missing the Cfx-safe script pattern ' .. pattern)
end

local filesBlock = assert(manifest:match('files%s*{(.-)}'), 'fxmanifest.lua must declare a files block')
local sharedScriptsBlock = assert(manifest:match('shared_scripts%s*{(.-)}'), 'fxmanifest.lua must declare shared_scripts')
assert(sharedScriptsBlock:find("'core/locales/*.lua'", 1, true),
    'core locale files must load as shared scripts')
assert(sharedScriptsBlock:find("'plugins/*?/locales/*.lua'", 1, true),
    'plugin locale files must load as shared scripts')
for _, pattern in ipairs(sharedExamples) do
    assert(filesBlock:find("'" .. pattern .. "'", 1, true),
        'fxmanifest.lua must package shared config examples: ' .. pattern)
    assert(cfxRecursiveBase(pattern) == pattern:sub(1, 7) .. '/*',
        'shared example file pattern must preserve the module/plugin wildcard: ' .. pattern)
    assert(not sharedScriptsBlock:find("'" .. pattern .. "'", 1, true),
        'shared config examples must be packaged as files, not executed as scripts: ' .. pattern)
end
assert(not filesBlock:find('/server/**/*.lua.example', 1, true)
    and not filesBlock:find('/client/**/*.lua.example', 1, true),
    'only shared config examples must be distributed to clients')

for _, pattern in ipairs({
    'modules/*/shared/**/*.lua',
    'plugins/*/shared/**/*.lua',
    'modules/*/server/**/*.lua',
    'plugins/*/server/**/*.lua',
    'modules/*/client/**/*.lua',
    'plugins/*/client/**/*.lua',
}) do
    assert(not manifest:find("'" .. pattern .. "'", 1, true),
        'fxmanifest.lua still has the wildcard segment Cfx drops before recursion: ' .. pattern)
end

local moduleServer = assert(manifest:find("'modules/*?/server/**/*.lua'", 1, true))
local pluginServer = assert(manifest:find("'plugins/*?/server/**/*.lua'", 1, true))
local entityGroupService = assert(manifest:find("'core/server/Services/streaming/EntityGroupService.lua'", 1, true))
local coreServices = assert(manifest:find("'core/server/Services/*.lua'", 1, true))
local serverBootstrap = assert(manifest:find("'core/server/bootstrap.lua'", 1, true))
assert(moduleServer < serverBootstrap and pluginServer < serverBootstrap,
    'module and plugin server scripts must load before bootstrap consumes their globals')
assert(entityGroupService < coreServices,
    'group entity service must load before the top-level service glob consumes its registry')

local hasRelationships = assert(manifest:find("'core/server/ORM/HasRelationships.lua'", 1, true))
local hasAttributes = assert(manifest:find("'core/server/ORM/HasAttributes.lua'", 1, true))
local baseModel = assert(manifest:find("'core/server/ORM/BaseModel.lua'", 1, true))
assert(hasRelationships < baseModel and hasAttributes < baseModel,
    'ORM traits must load before BaseModel installs their methods')

local moduleClient = assert(manifest:find("'modules/*?/client/**/*.lua'", 1, true))
local pluginClient = assert(manifest:find("'plugins/*?/client/**/*.lua'", 1, true))
local clientTranslations = assert(manifest:find("'core/client/TranslationsService.lua'", 1, true))
local clientBootstrap = assert(manifest:find("'core/client/bootstrap.lua'", 1, true))
assert(moduleClient < clientBootstrap and pluginClient < clientBootstrap,
    'module and plugin client scripts must load before client bootstrap')
assert(clientTranslations < clientBootstrap,
    'client translation callbacks must register before client bootstrap')

print('manifest glob and load-order checks passed')
