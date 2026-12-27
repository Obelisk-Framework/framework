--- Every tracked core migration must be registered exactly once.
--- Run from the repository root: lua5.4 tests/migration_registry_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local root = scriptDir .. '..'
dofile(scriptDir .. 'support/fivem_stubs.lua')

local function read(path)
    local file = assert(io.open(path, 'r'), 'cannot read ' .. path)
    local contents = file:read('*a')
    file:close()
    return contents
end

local registry = json.decode(read(root .. '/core/server/database/migrations.json'))
local listed = {}
for _, name in ipairs(registry.migrations or {}) do
    assert(not listed[name], 'duplicate migration registry entry: ' .. name)
    listed[name] = true
    local migrationPath = root .. '/core/server/database/migrations/' .. name .. '.lua'
    assert(io.open(migrationPath, 'r'), 'registered migration file is missing: ' .. migrationPath)
end

local unregistered = {}
local command = "find " .. root .. "/core/server/database/migrations -maxdepth 1 -type f -name '*.lua' -print"
local pipe = assert(io.popen(command, 'r'), 'could not enumerate core migrations')
for path in pipe:lines() do
    local name = path:match('([^/]+)%.lua$')
    if name and not listed[name] then
        unregistered[#unregistered + 1] = name
    end
end
assert(pipe:close(), 'could not finish enumerating core migrations')

if #unregistered > 0 then
    table.sort(unregistered)
    error('core migration files missing from migrations.json: ' .. table.concat(unregistered, ', '))
end

local expectedTimestampColumns = {
    ['2026_08_17_010000_create_player_injuries_table'] = {'created_at', 'treated_at'},
    ['2026_08_17_010001_create_player_illnesses_table'] = {'onset_at', 'treated_at'},
    ['2026_08_17_010002_create_player_states_table'] = {'state_since', 'updated_at'},
}
for migration, columns in pairs(expectedTimestampColumns) do
    local source = read(root .. '/core/server/database/migrations/' .. migration .. '.lua')
    for _, column in ipairs(columns) do
        assert(source:find("t:timestamp('" .. column .. "')", 1, true),
            migration .. ' must store ' .. column .. ' using the Database.now timestamp contract')
        assert(not source:find("t:integer('" .. column .. "')", 1, true),
            migration .. ' must not create an integer time column for ' .. column)
    end
end

print('core migration registry covers all ' .. tostring(#registry.migrations) .. ' files')
