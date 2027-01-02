--- Obelisk Framework Bootstrap (Server)
--- Initializes all core systems and runs migrations/seeders

print([[
  
  ╔═══════════════════════════════════════╗
  ║   OBELISK FRAMEWORK - SERVER INIT    ║
  ║   Modern FiveM Framework v1.0.0      ║
  ╚═══════════════════════════════════════╝
  
]])

-- Gate connections on the full server boot result. This handler is installed
-- before any required-module check or asynchronous database initialization.
Obelisk.on('playerConnecting', function(_, _, deferrals)
    deferrals.defer()
    Wait(0)
    Obelisk.ready(function(ready)
        if ready then
            deferrals.done()
        else
            deferrals.done('Obelisk framework failed to start. Please try again later.')
        end
    end)
end)

-- Initialize Storage (no DB dependency, so this doesn't need to wait on the
-- Database.init() thread below).
local storageCallOk, storageReady = pcall(function() return Storage.init() end)
if not storageCallOk or not storageReady then
    print('[Obelisk] WARNING: storage service failed to initialize. See the [Storage] FATAL message above. Continuing without file storage.')
end

local function runMigrations(migrationPackages)
    if not Schema.hasTable('migrations') then
        Schema.create('migrations', function(table)
            table:id()
            table:string('migration', 255):unique()
            table:integer('batch')
            table:timestamp('created_at')
        end)
    end

    local succeeded, migrationError = MigrationService.runPackages(migrationPackages)
    if not succeeded then
        print('[Obelisk] Startup aborted: migrations did not complete. The schema may be partially applied; assess it before retrying.')
        print('[Obelisk] Migration error: ' .. tostring(migrationError))
        return false, migrationError
    end

    print('[Obelisk] Migrations complete')
    return true
end

local function runSeeders()
    print('[Obelisk] Running seeders...')

    local seeders = {
        'DefaultActionsSeeder'
    }

    for _, seeder in ipairs(seeders) do
        local seederModule = LoadResourceFile(GetCurrentResourceName(), 'core/server/database/seeders/' .. seeder .. '.lua')

        if seederModule then
            local seederFunc = load(seederModule)
            if seederFunc then
                local seederTable = seederFunc()
                if seederTable and seederTable.run then
                    local success, err = pcall(seederTable.run)
                    if success then
                        print('[Obelisk] ✓ Seeder completed: ' .. seeder)
                    else
                        print('[Obelisk] ✗ Seeder failed: ' .. seeder .. ' - ' .. tostring(err))
                    end
                end
            end
        end
    end

    print('[Obelisk] Seeders complete')
end

local function loadRegistry(path, key, required)
    local content = LoadResourceFile(GetCurrentResourceName(), path)
    if not content then
        if required then
            error('required registry is missing: ' .. path)
        end
        return {}
    end
    local ok, decoded = pcall(json.decode, content)
    if not ok or type(decoded) ~= 'table' then
        error('could not parse registry ' .. path .. ': ' .. tostring(decoded))
    end
    local entries = decoded[key]
    if type(entries) ~= 'table' then
        error('registry ' .. path .. ' must contain an array named "' .. key .. '"')
    end
    local entryCount, maxIndex = 0, 0
    for index in pairs(entries) do
        if type(index) ~= 'number' or index < 1 or index % 1 ~= 0 then
            error('registry ' .. path .. ' field "' .. key .. '" must be an array')
        end
        entryCount = entryCount + 1
        if index > maxIndex then maxIndex = index end
    end
    if entryCount ~= maxIndex then
        error('registry ' .. path .. ' field "' .. key .. '" has a missing array entry')
    end
    for index = 1, maxIndex do
        local name = entries[index]
        if type(name) ~= 'string' or name == '' then
            error('registry ' .. path .. ' has an invalid ' .. key .. ' entry at index ' .. index)
        end
    end
    return entries
end

local function appendMigrationPackages(packages, names, root, tier)
    for _, name in ipairs(names) do
        local basePath = root .. '/' .. name .. '/server/'
        packages[#packages + 1] = {
            label = name,
            basePath = basePath,
            tier = tier,
            migrations = loadRegistry(basePath .. 'migrations.json', 'migrations', false),
        }
    end
end

local function prepareStartup()
    -- Validate every provisioned registry before making schema changes. A
    -- malformed core registry must fail startup, not masquerade as an empty
    -- migration set. Per-package migration registries remain optional because
    -- modules and plugins without migrations legitimately omit them.
    local modules = loadRegistry('modules/registry.json', 'modules', true)
    local plugins = loadRegistry('plugins/registry.json', 'plugins', true)
    local orderedPlugins, _, pluginError = PluginService.validate(modules, plugins, function(path)
        return LoadResourceFile(GetCurrentResourceName(), path)
    end)
    if not orderedPlugins then error(pluginError) end

    local packages = {
        {
            label = 'core',
            basePath = 'core/server/database/',
            tier = 1,
            migrations = loadRegistry('core/server/database/migrations.json', 'migrations', true),
        },
    }
    appendMigrationPackages(packages, modules, 'modules', 2)
    appendMigrationPackages(packages, orderedPlugins, 'plugins', 3)

    return modules, orderedPlugins, packages
end

local function registerCoreActions()
    print('[Obelisk] Registering core actions...')

    ActionService.register('use_interaction', function(player, data)
        -- This is handled by InteractionService
        print('[Action] use_interaction called by player ' .. player:getSource())
    end, { label = 'Interact', default_key = 'E' })

    -- This action is registered after the module/plugin sync while startup is
    -- still gated. Persist it before the database releases consumers.
    local synced, reason = ActionService.sync()
    if not synced then return false, reason end

    print('[Obelisk] Core actions registered')
    return true
end

local function initializeServer()
    -- Initialize Database
    if not Database.init() then
        print('[Obelisk] Startup aborted: no database connector available. See the [Database] FATAL message above.')
        return false, 'no database connector available'
    end

    print('[Obelisk] Database initialized')

    -- Run migrations
    print('[Obelisk] Running migrations...')

    local prepared, moduleNames, pluginNames, migrationPackages = pcall(prepareStartup)
    if not prepared then
        print('[Obelisk] Startup aborted: ' .. tostring(moduleNames))
        return false, moduleNames
    end

    local lifecycleOrder = {}
    for _, name in ipairs(moduleNames) do lifecycleOrder[#lifecycleOrder + 1] = {kind = 'module', name = name} end
    for _, name in ipairs(pluginNames) do lifecycleOrder[#lifecycleOrder + 1] = {kind = 'plugin', name = name} end
    local lifecycleContext = {modules = moduleNames, plugins = pluginNames}
    local registered, registerError = LifecycleService.run('register', lifecycleOrder, lifecycleContext)
    if not registered then return false, registerError end

    local migrationsSucceeded, migrationError = runMigrations(migrationPackages)
    if not migrationsSucceeded then
        return false, migrationError
    end

    -- Register definitions after migrations and before seeders so they can
    -- resolve their persisted action IDs without a database-ready callback.
    local actionsSynced, actionSyncError = ActionService.sync()
    if not actionsSynced then
        print('[Obelisk] Startup aborted: action registry sync failed: ' .. tostring(actionSyncError))
        return false, actionSyncError
    end

    runSeeders()

    local coreActionsRegistered, coreActionsError = registerCoreActions()
    if not coreActionsRegistered then
        print('[Obelisk] Startup aborted: core action registry sync failed: ' .. tostring(coreActionsError))
        return false, coreActionsError
    end

    -- Restore persisted entities before Database.markReady releases consumers.
    local streamerReady, streamerError = pcall(EntityStreamerService.init)
    if not streamerReady then
        print('[Obelisk] Startup aborted: entity streamer initialization failed: ' .. tostring(streamerError))
        return false, streamerError
    end

    if not Database.markReady() then
        print('[Obelisk] Startup aborted: database connector became unavailable before bootstrap completed.')
        return false, 'database connector became unavailable before bootstrap completed'
    end

    local booted, bootError = LifecycleService.run('boot')
    if not booted then return false, bootError end

    InteractionService.load()

    -- Start scheduled jobs after the actions they may call have been registered.
    SchedulerService.startTickLoop()

    -- Weather
    WeatherService.boot(os.time())
    WeatherService.startTick()
    WeatherService.startExposureTick()

    local started, startError = LifecycleService.run('start')
    if not started then return false, startError end

    print([[

  ╔═══════════════════════════════════════╗
  ║     OBELISK FRAMEWORK - READY        ║
  ╚═══════════════════════════════════════╝

]])
    return true
end

Citizen.CreateThread(function()
    local callOk, ready, reason = pcall(initializeServer)
    if not callOk then
        reason = ready
        ready = false
        print('[Obelisk] Startup exception: ' .. tostring(reason))
    end
    if ready then
        Obelisk._markReady()
    else
        Obelisk._markFailed(reason)
    end
end)

-- Player disconnection handler - cleanup injury state
Obelisk.on('playerDropped', function()
    InjuryService.cancelBleedTimer(source)
end)

-- Resource stop handler
Obelisk.on('onResourceStop', function(resourceName)
    if resourceName == GetCurrentResourceName() then
        LifecycleService.run('stop')
        print('[Obelisk] Framework stopping...')
    end
end)
