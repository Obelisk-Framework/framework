--- Invalid or malformed required registries must stop before schema mutations.
--- Run from the repository root: lua5.4 tests/bootstrap_registry_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'
dofile(scriptDir .. 'support/fivem_stubs.lua')
dofile(ROOT .. '/core/server/Services/PluginService.lua')

local originalLoad = LoadResourceFile
local originalPrint = print
local originalDatabase = Database
local originalSchema = Schema
local originalMigrationService = MigrationService
local originalStorage = Storage
local originalItems = ItemService
local originalObelisk = Obelisk

local files = {
    ['modules/registry.json'] = '{"modules":[]}',
    ['plugins/registry.json'] = '{"plugins":[]}',
}
local schemaTouched = false
local migrationRunnerCalled = false
local output = {}
LoadResourceFile = function(_, path) return files[path] end
print = function(message) output[#output + 1] = tostring(message) end
Database = {
    init = function() return true end,
    isReady = function() return false end,
    loadPrimaryKeyMetadata = function() return {} end,
}
Schema = {
    hasTable = function() schemaTouched = true; return false end,
    create = function() schemaTouched = true end,
}
MigrationService = {
    runPackages = function() migrationRunnerCalled = true; return true end,
}
Storage = {init = function() return true end}
ItemService = {registerRequirements = function() end, hasBinding = function() return true end}
Obelisk = {
    on = function() end,
    _markReady = function() end,
    _markFailed = function() end,
}

local invalidRegistries = {
    {name = 'invalid JSON', content = '{invalid JSON'},
    {name = 'wrong array shape', content = '{"migrations":{"unexpected":"entry"}}'},
}
for _, case in ipairs(invalidRegistries) do
    files['core/server/database/migrations.json'] = case.content
    schemaTouched = false
    migrationRunnerCalled = false
    output = {}

    local ok, err = pcall(dofile, ROOT .. '/core/server/bootstrap.lua')

    assert(ok, tostring(err))
    assert(not schemaTouched, case.name .. ' must be rejected before migrations table DDL')
    assert(not migrationRunnerCalled, case.name .. ' must not be treated as an empty migration list')
    local message = table.concat(output, '\n')
    assert(message:find('core/server/database/migrations.json', 1, true),
        case.name .. ' startup failure should identify the core registry')
    assert(message:find('Startup aborted', 1, true), case.name .. ' should report a fail-fast registry error')
end

files['plugins/registry.json'] = '{"plugins":["dependent"]}'
files['plugins/dependent/plugin.json'] =
    '{"name":"dependent","dependencies":{"modules":["missing_module"]}}'
schemaTouched = false
migrationRunnerCalled = false
output = {}
local dependencyOk, dependencyErr = pcall(dofile, ROOT .. '/core/server/bootstrap.lua')
assert(dependencyOk, tostring(dependencyErr))
assert(not schemaTouched, 'missing plugin dependencies must be rejected before schema mutations')
assert(not migrationRunnerCalled, 'missing plugin dependencies must stop before migration execution')
local dependencyOutput = table.concat(output, '\n')
assert(dependencyOutput:find('requires missing module missing_module', 1, true),
    'dependency error should name the unavailable module: ' .. dependencyOutput)

local function validatePlugins(modules, plugins, descriptors)
    return PluginService.validate(modules, plugins, function(path)
        if path == 'fxmanifest.lua' then return "version '1.7.3'" end
        return descriptors[path]
    end)
end

local order, descriptorMap = validatePlugins({'items'}, {'app', 'optional', 'base'}, {
    ['plugins/app/plugin.json'] =
        '{"name":"app","frameworkMajor":1,"dependencies":{"modules":["items"],"plugins":["base"]},"optionalDependencies":{"modules":["absent"],"plugins":["optional"]}}',
    ['plugins/base/plugin.json'] = '{"name":"base","frameworkMajor":1}',
    ['plugins/optional/plugin.json'] = '{"name":"optional","frameworkMajor":1}',
})
assert(order and order[1] == 'base' and order[2] == 'optional' and order[3] == 'app',
    'installed required and optional plugins should precede their dependent')
assert(descriptorMap.app.dependencies.modules[1] == 'items')

local optionalOrder = validatePlugins({}, {'legacy'}, {})
assert(optionalOrder and optionalOrder[1] == 'legacy', 'missing descriptors and optional deps must remain compatible')
assert(not validatePlugins({}, {'app'}, {
    ['plugins/app/plugin.json'] = '{"name":"app","dependencies":{"plugins":["missing"]}}',
}), 'missing hard plugin dependencies must fail validation')
assert(not validatePlugins({}, {'app', 'app'}, {}), 'duplicate registry plugin names must fail validation')
assert(not validatePlugins({}, {'first', 'second'}, {
    ['plugins/first/plugin.json'] = '{"name":"first","dependencies":{"plugins":["second"]}}',
    ['plugins/second/plugin.json'] = '{"name":"second","dependencies":{"plugins":["first"]}}',
}), 'plugin dependency cycles must fail validation')
assert(not validatePlugins({}, {'app'}, {
    ['plugins/app/plugin.json'] = '{"name":"app","frameworkMajor":2}',
}), 'framework major must match the resource manifest')

LoadResourceFile = originalLoad
print = originalPrint
Database = originalDatabase
Schema = originalSchema
MigrationService = originalMigrationService
Storage = originalStorage
ItemService = originalItems
Obelisk = originalObelisk

print('bootstrap registry checks passed')
