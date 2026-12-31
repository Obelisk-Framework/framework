--- Ordered, fail-fast migration runner.
--- Migrations can contain multiple DDL statements that are not transactional
--- on MySQL/MariaDB. A failure therefore stops startup at the first error;
--- only a verified migration marker allows the next migration to run.
MigrationService = {}

local function migrationPath(basePath, name)
    return basePath .. 'migrations/' .. name .. '.lua'
end

local function fail(label, migration, message)
    local detail = '[Obelisk] Migration failed (' .. label .. '): ' .. migration .. ' - ' .. tostring(message)
    print(detail)
    return false, detail
end

local function queryRows(sql, params)
    local ok, rows = pcall(Database.query, sql, params)
    if not ok then
        return nil, tostring(rows)
    end
    if type(rows) ~= 'table' then
        return nil, 'database query returned ' .. type(rows) .. ', expected a row table'
    end
    return rows
end

local function runOne(package, name)
    local label = package.label
    local selectSql = 'SELECT migration FROM migrations WHERE migration = ?'
    local rows, queryError = queryRows(selectSql, {name})
    if not rows then
        return fail(label, name, 'could not check migration marker: ' .. tostring(queryError))
    end
    if #rows > 0 then
        return true
    end

    local path = migrationPath(package.basePath, name)
    local source = LoadResourceFile(GetCurrentResourceName(), path)
    if type(source) ~= 'string' or source == '' then
        return fail(label, name, 'migration source is missing: ' .. path)
    end

    local chunk, compileError = load(source, '@' .. path)
    if not chunk then
        return fail(label, name, 'could not compile migration: ' .. tostring(compileError))
    end

    local loaded, migration = pcall(chunk)
    if not loaded then
        return fail(label, name, 'could not load migration: ' .. tostring(migration))
    end
    if type(migration) ~= 'table' or type(migration.up) ~= 'function' then
        return fail(label, name, 'migration must return a table with an up function')
    end

    print('[Obelisk] Running migration (' .. label .. '): ' .. name)
    local applied, result = pcall(migration.up)
    if not applied then
        return fail(label, name, result)
    end
    if result == false then
        return fail(label, name, 'up() returned false')
    end

    local inserted, insertError = pcall(function()
        return QueryBuilder.new('migrations'):insert({
            migration = name,
            batch = 1,
            created_at = Database.now(),
        })
    end)
    if not inserted then
        return fail(label, name, 'could not write migration marker: ' .. tostring(insertError))
    end

    -- Several connector APIs return an empty/ambiguous insert result for DDL
    -- adjacent startup work. Verify the marker with a SELECT instead of
    -- treating a nil/zero insert id as proof of persistence.
    local verified, verifyError = queryRows(selectSql, {name})
    if not verified then
        return fail(label, name, 'could not verify migration marker: ' .. tostring(verifyError))
    end
    if #verified == 0 then
        return fail(label, name, 'migration ran but its completion marker was not persisted; inspect the schema before retrying')
    end

    print('[Obelisk] Migration completed (' .. label .. '): ' .. name)
    return true
end

local function appendPackageTasks(tasks, package, packageIndex)
    if type(package.label) ~= 'string' or type(package.basePath) ~= 'string' or
       type(package.migrations) ~= 'table' then
        return false, 'invalid migration package descriptor'
    end

    local previousName
    for index, name in ipairs(package.migrations) do
        if type(name) ~= 'string' or name == '' then
            return false, 'invalid migration name in package ' .. package.label
        end
        if package.tier == 3 and previousName and name < previousName then
            return false, 'plugin migration registry is not chronological for ' .. package.label ..
                '; refusing to reorder migrations across package dependencies'
        end
        tasks[#tasks + 1] = {
            package = package,
            name = name,
            packageIndex = packageIndex,
            index = index,
        }
        previousName = name
    end
    return true
end

--- Run core and module migrations in package/registry order, then merge plugin
--- streams by migration name. The plugin registry is alphabetical and cannot
--- express dependencies; timestamped migration names provide a stable order
--- across plugins (e.g. garage tables are created before cardealer FKs).
--- Plugin package migration names must be chronological before the cross-plugin merge.
--- Package descriptor: { label, basePath, tier = 1|2|3, migrations = {} }.
--- @param packages table
--- @return boolean success
--- @return string|nil failure detail
function MigrationService.runPackages(packages)
    if type(packages) ~= 'table' then
        return false, 'migration packages must be a table'
    end

    local ordered = {}
    local pluginTasks = {}
    for packageIndex, package in ipairs(packages) do
        if type(package) ~= 'table' then
            return false, 'invalid migration package descriptor'
        end
        local tasks = package.tier == 3 and pluginTasks or ordered
        local ok, err = appendPackageTasks(tasks, package, packageIndex)
        if not ok then return false, err end
    end

    table.sort(pluginTasks, function(left, right)
        if left.name ~= right.name then return left.name < right.name end
        if left.packageIndex ~= right.packageIndex then return left.packageIndex < right.packageIndex end
        return left.index < right.index
    end)

    for _, task in ipairs(pluginTasks) do
        ordered[#ordered + 1] = task
    end

    for _, task in ipairs(ordered) do
        local ok, err = runOne(task.package, task.name)
        if not ok then
            return false, err
        end
    end
    return true
end

return MigrationService
