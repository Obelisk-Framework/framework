--- UUID identity behavior at schema and ORM write seams.
--- Run from the repository root: lua5.4 tests/uuid_orm_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local root = scriptDir .. '..'
dofile(scriptDir .. 'support/fivem_stubs.lua')
dofile(root .. '/core/server/ORM/Dialects/Init.lua')
dofile(root .. '/core/server/ORM/Dialects/MySQL.lua')
dofile(root .. '/core/server/ORM/Dialects/Postgres.lua')
dofile(root .. '/core/server/ORM/Database.lua')
dofile(root .. '/core/server/ORM/QueryBuilder.lua')
dofile(root .. '/core/server/ORM/Schema.lua')
dofile(root .. '/core/server/ORM/BaseModel.lua')
dofile(root .. '/core/server/Services/UUID.lua')

local function check(value, message)
    assert(value, message)
end

local function equal(actual, expected, message)
    assert(actual == expected, (message or 'values differ') .. ': expected ' ..
        tostring(expected) .. ', got ' .. tostring(actual))
end

local validUuid = '019535d6-8c00-7abc-8def-0123456789ab'

do
    check(UUID.isValid(validUuid), 'canonical lowercase UUIDv7 is valid')
    check(not UUID.isValid('019535d6-8c00-4abc-8def-0123456789ab'), 'non-v7 UUID is invalid')
    check(not UUID.isValid('019535d6-8c00-7abc-7def-0123456789ab'), 'non-RFC variant is invalid')

    local oldExport = exports.core
    exports.core = { generateUuidV7 = function() return validUuid end }
    equal(UUID.generate(), validUuid, 'Lua UUID service uses the server runtime export')
    exports.core = { generateUuidV7 = function() return 'malformed' end }
    check(not pcall(UUID.generate), 'Lua UUID service rejects malformed runtime output')
    exports.core = oldExport
end

do
    local oldDialect = Database.dialect
    local oldMetadata = Database.primaryKeyMetadata
    local originalLookup = Database.dialect.primaryKeyColumns
    Database.primaryKeyMetadata = {}
    Database.dialect.primaryKeyColumns = function()
        return {
            {table_name = 'native_ids', column_name = 'id', data_type = 'uuid'},
            {table_name = 'varchar_ids', column_name = 'id', data_type = 'character varying', character_maximum_length = 36},
            {table_name = 'legacy_ids', column_name = 'id', data_type = 'integer'},
            {table_name = 'join_rows', column_name = 'left_id', data_type = 'character varying', character_maximum_length = 36},
            {table_name = 'join_rows', column_name = 'right_id', data_type = 'character varying', character_maximum_length = 36},
        }
    end
    Database.loadPrimaryKeyMetadata()
    equal(Database.getPrimaryKeyKind('native_ids', 'id'), 'uuid', 'native UUID type is recognized')
    equal(Database.getPrimaryKeyKind('varchar_ids', 'id'), 'uuid', 'CHAR(36)/VARCHAR(36) is recognized')
    equal(Database.getPrimaryKeyKind('legacy_ids', 'id'), 'integer', 'legacy integer primary keys stay integer')
    equal(Database.getPrimaryKeyKind('join_rows', 'left_id'), nil, 'composite primary keys are not auto-generated')
    Database.dialect.primaryKeyColumns = originalLookup
    Database.dialect = oldDialect
    Database.primaryKeyMetadata = oldMetadata
end

do
    local statements = {}
    local oldQuery = Database.query
    local oldMetadata = Database.primaryKeyMetadata
    Database.primaryKeyMetadata = {}
    Database.query = function(sql)
        statements[#statements + 1] = sql
        return {}
    end

    Schema.create('uuid_records', function(table)
        table:id()
        table:uuid('owner_id')
        table:foreignId('parent_id'):constrained('uuid_records')
    end)

    Database.query = oldQuery
    equal(Database.getPrimaryKeyKind('uuid_records', 'id'), 'uuid',
        'Schema.create registers a UUID primary key immediately')
    check(statements[1]:find('`id` VARCHAR%(36%) NOT NULL', 1) ~= nil,
        'id() emits a cross-driver UUID string column')
    check(statements[1]:find('`owner_id` VARCHAR%(36%) NOT NULL', 1) ~= nil,
        'uuid() emits a UUID string column')
    check(statements[1]:find('`parent_id` VARCHAR%(36%) NOT NULL', 1) ~= nil,
        'foreignId() matches UUID primary key type')
    Database.primaryKeyMetadata = oldMetadata
end

do
    local oldGenerate = UUID.generate
    local oldUpdate = Database.update
    local oldMetadata = Database.primaryKeyMetadata
    local captured
    UUID.generate = function() return validUuid end
    Database.primaryKeyMetadata = { records = {column = 'id', kind = 'uuid'} }
    Database.update = function(sql, params)
        captured = {sql = sql, params = params}
        return 1
    end

    local id = QueryBuilder.new('records'):insert({name = 'row'})
    equal(id, validUuid, 'direct query builder inserts return the generated UUID')
    check(captured.sql:find('`id`', 1, true) ~= nil, 'generated UUID is inserted by QueryBuilder')
    local foundGeneratedUuid = false
    for _, value in ipairs(captured.params) do
        if value == validUuid then foundGeneratedUuid = true end
    end
    check(foundGeneratedUuid, 'generated UUID is bound to the insert')

    local supplied = '019535d6-8c00-7abc-8def-0123456789ac'
    equal(QueryBuilder.new('records'):insert({id = supplied, name = 'provided'}), supplied,
        'caller-supplied UUID primary keys are preserved')
    check(not pcall(function()
        QueryBuilder.new('records'):insert({id = 'not-a-uuid', name = 'invalid'})
    end), 'malformed UUID primary keys are rejected')

    Database.update = function() return 0 end
    check(not pcall(function() QueryBuilder.new('records'):insert({name = 'not persisted'}) end),
        'a zero-row insert cannot report a generated UUID')

    Database.update = oldUpdate
    UUID.generate = oldGenerate
    Database.primaryKeyMetadata = oldMetadata
end

do
    local oldGenerate = UUID.generate
    local oldUpdate = Database.update
    local oldMetadata = Database.primaryKeyMetadata
    UUID.generate = function() return validUuid end
    Database.primaryKeyMetadata = { records = {column = 'id', kind = 'uuid'} }

    Database.update = function() return 1 end
    local received, receivedError
    QueryBuilder.new('records'):insertAsync({name = 'async row'}, function(id, err)
        received, receivedError = id, err
    end)
    equal(received, validUuid, 'async insert returns its generated UUID only after one row')
    equal(receivedError, nil, 'async successful insert has no error')

    Database.update = function() return 0 end
    received, receivedError = nil, nil
    QueryBuilder.new('records'):insertAsync({name = 'not persisted'}, function(id, err)
        received, receivedError = id, err
    end)
    equal(received, nil, 'async zero-row insert does not return the generated UUID')
    check(type(receivedError) == 'string', 'async zero-row insert returns an error')

    Database.update = oldUpdate
    UUID.generate = oldGenerate
    Database.primaryKeyMetadata = oldMetadata
end

do
    local oldDialect = Database.dialect
    local oldMetadata = Database.primaryKeyMetadata
    Database.dialect = Dialects.resolve('postgres')
    Database.primaryKeyMetadata = {}
    local sql = QueryBuilder.new('audit_events'):buildInsertSql({event = 'created'})
    check(not sql:find('RETURNING', 1, true), 'Postgres inserts into no-primary-key tables omit RETURNING')
    Database.dialect = oldDialect
    Database.primaryKeyMetadata = oldMetadata
end

print('UUID ORM checks passed')
