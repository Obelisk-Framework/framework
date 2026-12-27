--- Invalid or malformed required registries must stop before schema mutations.
--- Run from the repository root: lua5.4 tests/bootstrap_registry_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'
dofile(scriptDir .. 'support/fivem_stubs.lua')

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

LoadResourceFile = originalLoad
print = originalPrint
Database = originalDatabase
Schema = originalSchema
MigrationService = originalMigrationService
Storage = originalStorage
ItemService = originalItems
Obelisk = originalObelisk

print('bootstrap registry checks passed')
