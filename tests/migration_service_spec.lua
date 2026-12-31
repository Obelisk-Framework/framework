--- Migration runner regressions: fail-fast markers and cross-plugin order.
--- Run from the repository root: lua5.4 tests/migration_service_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(scriptDir .. 'support/fivem_stubs.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Init.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/MySQL.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Postgres.lua')
dofile(ROOT .. '/core/server/ORM/Database.lua')
dofile(ROOT .. '/core/server/ORM/QueryBuilder.lua')
dofile(ROOT .. '/core/server/Services/MigrationService.lua')

local function equal(actual, expected, message)
    assert(actual == expected, (message or 'values differ') .. ': expected ' .. tostring(expected) .. ', got ' .. tostring(actual))
end

local function setup(sourceByPath, options)
    options = options or {}
    local markers = {}
    for name in pairs(options.markers or {}) do
        markers[name] = true
    end
    local calls = {}
    local originalQuery = Database.query
    local originalNew = QueryBuilder.new
    local originalNow = Database.now
    local originalLoad = LoadResourceFile
    local originalCalls = _G.migrationCalls
    _G.migrationCalls = calls
    Database.now = function() return '2026-08-01 00:00:00' end
    Database.query = function(sql, params)
        if options.selectError then error(options.selectError) end
        local name = params and params[1]
        if options.selectNil then return nil end
        if markers[name] then return {{migration = name}} end
        return {}
    end
    QueryBuilder.new = function(tableName)
        equal(tableName, 'migrations', 'migration ledger uses the standard ORM insert path')
        return {insert = function(_, attributes)
            if options.insertError then error(options.insertError) end
            equal(attributes.batch, 1, 'migration marker has batch number')
            equal(attributes.created_at, '2026-08-01 00:00:00', 'migration marker has a timestamp')
            if options.insertWithoutMarker then return nil end
            markers[attributes.migration] = true
            return '019535d6-8c00-7abc-8def-0123456789ab'
        end}
    end
    LoadResourceFile = function(_, path)
        return sourceByPath[path]
    end

    local function cleanup()
        Database.query = originalQuery
        QueryBuilder.new = originalNew
        Database.now = originalNow
        LoadResourceFile = originalLoad
        _G.migrationCalls = originalCalls
    end
    return markers, calls, cleanup
end

local function migrationSource(label, body)
    return "return { up = function() table.insert(migrationCalls, '" .. label .. "'); " .. (body or '') .. ' end }'
end

do
    local existingMigrations = {
        '2026_08_17_010000_create_player_injuries_table',
        '2026_08_17_010001_create_player_illnesses_table',
        '2026_08_17_010002_create_player_states_table',
    }
    local existingMarkers = {}
    for _, name in ipairs(existingMigrations) do existingMarkers[name] = true end
    local markers, calls, cleanup = setup({}, {markers = existingMarkers})
    local ok, err = MigrationService.runPackages({
        {label = 'oblsk_characters', basePath = 'modules/oblsk_characters/server/', tier = 2,
            migrations = existingMigrations},
    })
    cleanup()
    assert(ok, tostring(err))
    for _, name in ipairs(existingMigrations) do
        equal(markers[name], true, 'a pre-existing core migration marker remains valid after ownership moves')
    end
    equal(table.concat(calls, ''), '', 'migrations recorded under the old owner must not run again')
end

do
    local sources = {
        ['core/server/database/migrations/core_ready.lua'] = migrationSource('core'),
        ['modules/items/server/migrations/module_ready.lua'] = migrationSource('module'),
        ['plugins/cardealer/server/migrations/2026_08_15_133000_create_cardealer.lua'] = migrationSource('dealer'),
        ['plugins/garage/server/migrations/2026_08_12_060000_create_garages.lua'] = migrationSource('garage'),
    }
    local _, calls, cleanup = setup(sources)
    local ok, err = MigrationService.runPackages({
        {label = 'core', basePath = 'core/server/database/', tier = 1, migrations = {'core_ready'}},
        {label = 'items', basePath = 'modules/items/server/', tier = 2, migrations = {'module_ready'}},
        {label = 'oblsk_cardealer', basePath = 'plugins/cardealer/server/', tier = 3, migrations = {'2026_08_15_133000_create_cardealer'}},
        {label = 'oblsk_garage', basePath = 'plugins/garage/server/', tier = 3, migrations = {'2026_08_12_060000_create_garages'}},
    })
    cleanup()
    assert(ok, tostring(err))
    equal(table.concat(calls, ','), 'core,module,garage,dealer',
        'core/modules must stay first and plugin migrations must merge chronologically')
end

do
    local sources = {
        ['plugins/alpha/server/migrations/2026_08_17_180000_add_a.lua'] = migrationSource('a'),
        ['plugins/zeta/server/migrations/2026_08_17_180000_add_z.lua'] = migrationSource('z'),
    }
    local _, calls, cleanup = setup(sources)
    local ok, err = MigrationService.runPackages({
        {label = 'zeta', basePath = 'plugins/zeta/server/', tier = 3,
            migrations = {'2026_08_17_180000_add_z'}},
        {label = 'alpha', basePath = 'plugins/alpha/server/', tier = 3,
            migrations = {'2026_08_17_180000_add_a'}},
    })
    cleanup()
    assert(ok, tostring(err))
    equal(table.concat(calls, ','), 'a,z',
        'plugin migrations with a tied timestamp must have a deterministic filename order')
end

do
    local sources = {
        ['plugins/shop/server/migrations/2026_08_02_later.lua'] = migrationSource('later'),
        ['plugins/shop/server/migrations/2026_08_01_earlier.lua'] = migrationSource('earlier'),
    }
    local _, calls, cleanup = setup(sources)
    local ok, err = MigrationService.runPackages({
        {label = 'oblsk_shop', basePath = 'plugins/shop/server/', tier = 3,
            migrations = {'2026_08_02_later', '2026_08_01_earlier'}},
    })
    cleanup()
    assert(not ok and tostring(err):find('not chronological', 1, true),
        'a non-chronological plugin manifest must fail before migrations can be reordered')
    equal(table.concat(calls, ','), '', 'invalid package order must be rejected before any migration runs')
end

do
    local sources = {
        ['core/server/database/migrations/fails.lua'] = 'return { up = function() error("DDL failed") end }',
        ['core/server/database/migrations/should_not_run.lua'] = migrationSource('later'),
    }
    local markers, calls, cleanup = setup(sources)
    local ok, err = MigrationService.runPackages({
        {label = 'core', basePath = 'core/server/database/', tier = 1, migrations = {'fails', 'should_not_run'}},
    })
    cleanup()
    assert(not ok and tostring(err):find('DDL failed', 1, true), 'failed up() must abort the package run')
    equal(markers.fails, nil, 'failed migration must not be marked complete')
    equal(table.concat(calls, ','), '', 'a later migration must not run after failure')
end

do
    local sources = {
        ['core/server/database/migrations/unverified.lua'] = migrationSource('ran'),
    }
    local markers, calls, cleanup = setup(sources, {insertWithoutMarker = true})
    local ok, err = MigrationService.runPackages({
        {label = 'core', basePath = 'core/server/database/', tier = 1, migrations = {'unverified'}},
    })
    cleanup()
    assert(not ok and tostring(err):find('marker was not persisted', 1, true),
        'missing marker verification must abort startup')
    equal(markers.unverified, nil, 'unverified marker must remain absent')
    equal(table.concat(calls, ','), 'ran', 'migration up() should run once before marker verification')
end

do
    local sources = {
        ['core/server/database/migrations/marker_read_failed.lua'] = migrationSource('must_not_run'),
    }
    local _, calls, cleanup = setup(sources, {selectError = 'marker query failed'})
    local ok, err = MigrationService.runPackages({
        {label = 'core', basePath = 'core/server/database/', tier = 1, migrations = {'marker_read_failed'}},
    })
    cleanup()
    assert(not ok and tostring(err):find('marker query failed', 1, true),
        'a failed migration-marker read must be treated as an error')
    equal(table.concat(calls, ','), '', 'migration must not run after marker lookup failure')
end

print('migration service checks passed')
