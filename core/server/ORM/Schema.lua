--- Schema Builder - Laravel-inspired database schema management
Schema = {}

--- Blueprint class for defining table structure
local Blueprint = {}
Blueprint.__index = Blueprint

-- PostgreSQL identifier limits are 63 bytes; MySQL/MariaDB allows 64 for
-- index and constraint names. Keep the shared default at 63 so generated
-- names fit both dialects. Preserve the readable prefix and hash the complete
-- name so long names remain deterministic and distinct in normal use.
local MAX_SCHEMA_IDENTIFIER_BYTES = 63

local function compactIdentifier(name)
    if #name <= MAX_SCHEMA_IDENTIFIER_BYTES then
        return name
    end

    local hash = 2166136261
    for i = 1, #name do
        hash = (hash ~ name:byte(i)) & 0xffffffff
        hash = (hash * 16777619) & 0xffffffff
    end
    local suffix = '_' .. string.format('%08x', hash)
    return name:sub(1, MAX_SCHEMA_IDENTIFIER_BYTES - #suffix) .. suffix
end

local function indexName(tableName, columns, suffix)
    return compactIdentifier(tableName .. '_' .. table.concat(columns, '_') .. '_' .. suffix)
end

local function foreignKeyName(tableName, columnName)
    return compactIdentifier(tableName .. '_' .. columnName .. '_foreign')
end

local function isPostgres()
    local driver = Database.config and Database.config.driver
    return driver == 'postgres' or driver == 'postgresql'
end

local function queryRows(sql, params, operation)
    local rows = Database.query(sql, params or {})
    if type(rows) ~= 'table' then
        error('Schema.' .. operation .. ': database did not return a result table', 3)
    end
    return rows
end

function Blueprint.new(tableName)
    local self = setmetatable({}, Blueprint)
    self.tableName = tableName
    self.columns = {}
    self.indexes = {}
    self.foreignKeys = {}
    self.dropForeignIds = {}
    return self
end

--- Add an auto-incrementing integer primary key
function Blueprint:id(name)
    name = name or 'id'
    table.insert(self.columns, {
        name = name,
        kind = 'integer',
        opts = {},
        autoIncrement = true,
        primary = true,
        nullable = false
    })
    return self
end

--- Add a string column
function Blueprint:string(name, length)
    table.insert(self.columns, {
        name = name,
        kind = 'string',
        opts = { length = length or 255 },
        nullable = false
    })
    return self
end

--- Add a text column
function Blueprint:text(name)
    table.insert(self.columns, { name = name, kind = 'text', opts = {}, nullable = false })
    return self
end

--- Add a mediumBlob column
function Blueprint:mediumBlob(name)
    table.insert(self.columns, { name = name, kind = 'mediumBlob', opts = {}, nullable = false })
    return self
end

--- Add a JSON column
function Blueprint:json(name)
    table.insert(self.columns, { name = name, kind = 'json', opts = {}, nullable = false })
    return self
end

--- Add an integer column
function Blueprint:integer(name)
    table.insert(self.columns, { name = name, kind = 'integer', opts = {}, nullable = false })
    return self
end

--- Add a big integer column
function Blueprint:bigInteger(name)
    table.insert(self.columns, { name = name, kind = 'bigInteger', opts = {}, nullable = false })
    return self
end

--- Add an unsigned integer column
function Blueprint:unsignedInteger(name)
    table.insert(self.columns, {
        name = name, kind = 'integer', opts = { unsigned = true }, nullable = false
    })
    return self
end

--- Add a float column
function Blueprint:float(name, precision, scale)
    table.insert(self.columns, {
        name = name, kind = 'float', opts = { precision = precision, scale = scale }, nullable = false
    })
    return self
end

--- Add a decimal column
function Blueprint:decimal(name, precision, scale)
    table.insert(self.columns, {
        name = name,
        kind = 'decimal',
        opts = { precision = precision or 8, scale = scale or 2 },
        nullable = false
    })
    return self
end

--- Add a boolean column
function Blueprint:boolean(name)
    table.insert(self.columns, {
        name = name, kind = 'boolean', opts = {}, nullable = false, default = 0
    })
    return self
end

--- Add a date column
function Blueprint:date(name)
    table.insert(self.columns, { name = name, kind = 'date', opts = {}, nullable = false })
    return self
end

--- Add a datetime column
function Blueprint:datetime(name)
    table.insert(self.columns, { name = name, kind = 'datetime', opts = {}, nullable = false })
    return self
end

--- Add a timestamp column
function Blueprint:timestamp(name)
    table.insert(self.columns, { name = name, kind = 'timestamp', opts = {}, nullable = false })
    return self
end

--- Add timestamps (created_at, updated_at). Both default to CURRENT_TIMESTAMP
--- at the DB level; updated_at is NOT auto-refreshed by the database (no
--- portable equivalent of MySQL's ON UPDATE CURRENT_TIMESTAMP in Postgres) —
--- BaseModel already sets it on every save via Database.now(), so no DB-level
--- trigger is needed.
function Blueprint:timestamps()
    table.insert(self.columns, {
        name = 'created_at', kind = 'timestamp', opts = {}, nullable = false, default = 'CURRENT_TIMESTAMP'
    })
    table.insert(self.columns, {
        name = 'updated_at', kind = 'timestamp', opts = {}, nullable = false, default = 'CURRENT_TIMESTAMP'
    })
    return self
end

--- Add an enum column
function Blueprint:enum(name, values)
    table.insert(self.columns, { name = name, kind = 'enum', opts = { values = values }, nullable = false })
    return self
end

--- Set the nullability of the last column. `value` defaults to `true`, so
--- `:nullable()` reads naturally for "this column is optional". Pass
--- `false` to require it: `:nullable(false)`.
function Blueprint:nullable(value)
    if value == nil then value = true end
    if #self.columns > 0 then
        self.columns[#self.columns].nullable = value
    end
    return self
end

--- Mark the last-defined column as an alteration of an existing column
--- rather than a new one, for use inside Schema.table(...). Only meaningful
--- there — Schema.create() ignores the flag since every column is new.
---
--- SCOPE, today: only NULLABILITY changes are fully wired end-to-end, i.e.
---     table:string('nickname'):nullable():change()
--- The dialects' alterModifyColumnStatements() also support changing a
--- column's type/default via the internal `_explicitType`/`_explicitDefault`
--- flags, but no Blueprint method sets those flags yet — that's a future
--- addition, not a current capability. Until it exists, a :change() column's
--- type and default are restated from the live column as introspected, and
--- :change() should be used for nullability changes only.
function Blueprint:change()
    if #self.columns > 0 then
        self.columns[#self.columns].change = true
    end
    return self
end

--- Set default value for last column
function Blueprint:default(value)
    if #self.columns > 0 then
        self.columns[#self.columns].default = value
    end
    return self
end

--- Make the last column unsigned (integer/bigInteger only; Postgres has no
--- unsigned integer types, so this is a no-op under that dialect).
function Blueprint:unsigned()
    if #self.columns > 0 then
        local col = self.columns[#self.columns]
        if col.kind == 'integer' or col.kind == 'bigInteger' then
            col.opts.unsigned = true
        end
    end
    return self
end

--- Add an index
function Blueprint:index(columns, name)
    -- If no columns specified, use the last column defined
    if columns == nil and #self.columns > 0 then
        columns = {self.columns[#self.columns].name}
    elseif type(columns) == 'string' then
        columns = {columns}
    end

    -- Ensure columns is a table before using table.concat
    if columns and type(columns) == 'table' then
        name = compactIdentifier(name or indexName(self.tableName, columns, 'index'))
        table.insert(self.indexes, {
            name = name,
            columns = columns,
            unique = false
        })
    end

    return self
end

--- Add a unique index
function Blueprint:unique(columns, name)
    -- If no columns specified, use the last column defined
    if columns == nil and #self.columns > 0 then
        columns = {self.columns[#self.columns].name}
    elseif type(columns) == 'string' then
        columns = {columns}
    end
    
    -- Ensure columns is a table before using table.concat
    if columns and type(columns) == 'table' then
        name = compactIdentifier(name or indexName(self.tableName, columns, 'unique'))
        table.insert(self.indexes, {
            name = name,
            columns = columns,
            unique = true
        })
    end
    
    return self
end

--- Add a foreign key.
---
--- Returns a chainable builder used as
--- `t:foreign('a_id'):references('id'):on('as'):onDelete('CASCADE')`. Every
--- link is defined with method (`:`) syntax because every call site in the
--- codebase chains with `:` — defining them as plain closures taking one
--- argument silently bound the chain table itself as the argument (a colon
--- call passes the receiver first), so `references`/`on` ended up holding a
--- table instead of a name and the emitted SQL was unusable.
function Blueprint:foreign(column)
    local blueprint = self
    local fk = {
        column = column,
        references = nil,
        on = nil,
        onDelete = 'RESTRICT',
        onUpdate = 'RESTRICT'
    }

    local registered = false
    --- Add the key to the blueprint exactly once, however many terminal
    --- methods the caller chains. Also makes it the target of the
    --- Blueprint-level `:onDelete()`/`:onUpdate()` setters, so
    --- `...:onDelete('CASCADE'):onUpdate('CASCADE')` works (the first call
    --- returns the blueprint, not this builder).
    local function register()
        if not registered then
            registered = true
            table.insert(blueprint.foreignKeys, fk)
        end
        blueprint._lastForeignKey = fk
        return blueprint
    end

    local terminal = {}

    --- Register the key with the default RESTRICT actions. Only needed when
    --- neither `:onDelete()` nor `:onUpdate()` is called, since those
    --- register it themselves.
    function terminal:getBlueprint()
        return register()
    end

    function terminal:onDelete(action)
        fk.onDelete = action
        return register()
    end

    function terminal:onUpdate(action)
        fk.onUpdate = action
        return register()
    end

    local onStep = {}
    function onStep:on(refTable)
        fk.on = refTable
        return terminal
    end

    local referencesStep = {}
    function referencesStep:references(refColumn)
        fk.references = refColumn
        return onStep
    end

    return referencesStep
end

--- Guess the referenced table name from a foreign key column by Laravel
--- convention: strip a trailing `_id`, then pluralize (`garage_id` ->
--- `garages`, `base_vehicle_id` -> `base_vehicles`).
local function guessForeignTable(column)
    local base = column:gsub('_id$', '')
    if base:match('[^aeiou]y$') then
        return base:sub(1, -2) .. 'ies'
    elseif base:match('s$') or base:match('x$') or base:match('ch$') or base:match('sh$') then
        return base .. 'es'
    end
    return base .. 's'
end

--- Add a foreign key column. Pair with `:constrained()` to also add the FK
--- constraint: `t:foreignId('garage_id'):constrained()`.
---
--- The emitted type MUST match exactly what `:id()` emits for the referenced
--- primary key — InnoDB rejects a foreign key whose column type or
--- signedness differs from the referenced column (MySQL error 3780).
--- `:id()` goes through `columnType('integer', opts, true)`, whose
--- auto-increment branch returns a plain `INT` and ignores `opts.unsigned`
--- entirely. So this must be `integer` with NO `unsigned` flag: `BIGINT
--- UNSIGNED` or even `INT UNSIGNED` referencing `INT` would fail to create.
function Blueprint:foreignId(name)
    table.insert(self.columns, {
        name = name, kind = 'integer', opts = {}, nullable = false
    })
    self._lastForeignIdColumn = name
    return self
end

--- Add a foreign key constraint for the column just added by `:foreignId()`.
--- @param refTable string|nil defaults to the pluralized column (minus `_id`)
--- @param refColumn string|nil defaults to `'id'`
function Blueprint:constrained(refTable, refColumn)
    local column = self._lastForeignIdColumn
    if not column then
        error('constrained() must immediately follow foreignId()')
    end

    local fk = {
        column = column,
        references = refColumn or 'id',
        on = refTable or guessForeignTable(column),
        onDelete = 'RESTRICT',
        onUpdate = 'RESTRICT'
    }
    table.insert(self.foreignKeys, fk)
    self._lastForeignKey = fk
    return self
end

--- Set the ON DELETE action of the foreign key just added by `:constrained()`
--- (or `:foreign():references():on()`, which already defaults to RESTRICT).
function Blueprint:onDelete(action)
    if self._lastForeignKey then
        self._lastForeignKey.onDelete = action
    end
    return self
end

--- Set the ON UPDATE action of the foreign key just added by `:constrained()`.
function Blueprint:onUpdate(action)
    if self._lastForeignKey then
        self._lastForeignKey.onUpdate = action
    end
    return self
end

function Blueprint:cascadeOnDelete() return self:onDelete('CASCADE') end
function Blueprint:nullOnDelete()    return self:onDelete('SET NULL') end
function Blueprint:restrictOnDelete() return self:onDelete('RESTRICT') end
function Blueprint:cascadeOnUpdate() return self:onUpdate('CASCADE') end
function Blueprint:nullOnUpdate()    return self:onUpdate('SET NULL') end
function Blueprint:restrictOnUpdate() return self:onUpdate('RESTRICT') end

--- Queue a drop of the unique index, foreign key constraint, and column for a foreignId column.
function Blueprint:dropForeignId(name)
    table.insert(self.dropForeignIds, name)
    return self
end

--- Build the CREATE TABLE statement(s). Returns a list because Postgres
--- can't express non-unique indexes inline (see Dialects/Postgres.lua) — the
--- first element is always the CREATE TABLE itself; any further elements are
--- standalone CREATE INDEX statements that must run after it.
--- @return string[] statements
function Blueprint:toSql()
    local dialect = Database.dialect
    local q = dialect.quoteIdentifier

    local sql = 'CREATE TABLE IF NOT EXISTS ' .. q(self.tableName) .. ' (\n'

    local columnDefs = {}
    for _, col in ipairs(self.columns) do
        local typeStr = dialect.columnType(col.kind, col.opts, col.autoIncrement)
        local def = '  ' .. q(col.name) .. ' ' .. typeStr

        if not col.nullable then
            def = def .. ' NOT NULL'
        end

        if col.autoIncrement then
            def = def .. dialect.autoIncrementSuffix()
        end

        if col.default ~= nil then
            def = def .. ' DEFAULT ' .. dialect.formatDefault(col.kind, col.default)
        end

        table.insert(columnDefs, def)
    end

    sql = sql .. table.concat(columnDefs, ',\n')

    for _, col in ipairs(self.columns) do
        if col.primary then
            sql = sql .. ',\n  PRIMARY KEY (' .. q(col.name) .. ')'
            break
        end
    end

    for _, clause in ipairs(dialect.inlineConstraints(self.indexes, q)) do
        sql = sql .. ',\n  ' .. clause
    end

    for _, fk in ipairs(self.foreignKeys) do
        sql = sql .. ',\n  CONSTRAINT ' .. q(foreignKeyName(self.tableName, fk.column)) ..
              ' FOREIGN KEY (' .. q(fk.column) .. ') REFERENCES ' ..
              q(fk.on) .. '(' .. q(fk.references) .. ') ON DELETE ' .. fk.onDelete ..
              ' ON UPDATE ' .. fk.onUpdate
    end

    sql = sql .. '\n)' .. dialect.tableOptions() .. ';'

    local statements = { sql }
    for _, stmt in ipairs(dialect.standaloneIndexStatements(self.tableName, self.indexes, q)) do
        table.insert(statements, stmt)
    end

    return statements
end

--- Helper to build a quoted column list for indexes
function Blueprint:buildColumnList(columns)
    local dialect = Database.dialect
    local quoted = {}
    for _, col in ipairs(columns) do
        table.insert(quoted, dialect.quoteIdentifier(col))
    end
    return table.concat(quoted, ', ')
end

--- Schema static methods

--- Create a new table
function Schema.create(tableName, callback)
    local blueprint = Blueprint.new(tableName)
    callback(blueprint)
    local statements = blueprint:toSql()

    print('[Schema] Creating table: ' .. tableName)
    local result
    for _, sql in ipairs(statements) do
        print('[Schema] SQL: ' .. sql)
        result = Database.query(sql, {})
    end
    print('[Schema] Result: ' .. json.encode(result))
    return result
end

--- Drop a table
function Schema.drop(tableName)
    local sql = 'DROP TABLE IF EXISTS ' .. Database.dialect.quoteIdentifier(tableName)
    print('[Schema] Dropping table: ' .. tableName)
    return Database.query(sql, {})
end

--- Check if a table exists
function Schema.hasTable(tableName)
    local sql = 'SELECT COUNT(*) as count FROM information_schema.TABLES WHERE ' ..
                Database.dialect.tableExistsPredicate() .. ' AND TABLE_NAME = ?'
    local result = queryRows(sql, {tableName}, 'hasTable')
    return result[1] ~= nil and (tonumber(result[1].count) or 0) > 0
end

local indexMetadata
local indexMatches
local foreignKeyMetadata

local function trim(value)
    return tostring(value or ''):gsub('^%s+', ''):gsub('%s+$', '')
end

local function normalizedDefault(value, kind)
    if value == nil then return nil end
    local normalized = trim(value)
    if normalized == '' then return nil end
    normalized = normalized:gsub('::[%w_ ]+$', '')
    local quotedLiteral = normalized:sub(1, 1) == "'" and normalized:sub(-1) == "'"
    if quotedLiteral then
        normalized = normalized:sub(2, -2):gsub("''", "'")
    end
    local lower = normalized:lower()

    if kind == 'boolean' then
        if lower == 'true' or lower == '1' then return 'true' end
        if lower == 'false' or lower == '0' then return 'false' end
        return normalized
    end

    -- Temporal expressions are meaningful only as SQL values. Keep quoted
    -- string defaults literal so VARCHAR DEFAULT 'CURRENT_TIMESTAMP()' does
    -- not collapse into an expression.
    if not quotedLiteral then
        if kind == 'timestamp' or kind == 'datetime' then
            lower = lower:gsub('%(%s*%)$', '')
            if lower == 'current_timestamp' or lower == 'now' then
                return 'current_timestamp'
            end
        end
    end
    return normalized
end

local function columnTypeMatches(dialect, col, currentInfo)
    local expected = trim(dialect.columnType(col.kind, col.opts or {}, col.autoIncrement)):lower()
    if isPostgres() then
        local actual = trim(currentInfo.type):lower()
        local expectedBase, expectedArgs = expected:match('^([^%(]+)%s*%((.*)%)$')
        expectedBase = expectedBase or expected
        if expectedBase == 'varchar' then expectedBase = 'character varying' end
        if expectedBase == 'timestamp' then expectedBase = 'timestamp without time zone' end
        if expectedBase == 'float' then
            expectedBase = (tonumber(expectedArgs) and tonumber(expectedArgs) <= 24) and 'real' or 'double precision'
        end
        if actual ~= expectedBase then return false end
        if expectedBase == 'character varying' then
            return tonumber(currentInfo.length) == tonumber(expectedArgs)
        elseif expectedBase == 'numeric' and expectedArgs then
            local precision, scale = expectedArgs:match('^(%d+)%s*,%s*(%d+)$')
            return tonumber(currentInfo.precision) == tonumber(precision) and
                   tonumber(currentInfo.scale) == tonumber(scale)
        end
        return true
    end

    local actual = trim(currentInfo.columnType or currentInfo.type):lower():gsub('%s+', ' ')
    expected = expected:gsub('%s+', ' ')
    -- MySQL/MariaDB report integer display widths that are not part of the
    -- column's storage definition. Preserve unsigned and every other type
    -- modifier while removing only those legacy widths.
    local integerTypes = {'tinyint', 'smallint', 'mediumint', 'int', 'integer', 'bigint'}
    for _, integerType in ipairs(integerTypes) do
        if integerType ~= 'tinyint' then
            expected = expected:gsub('^' .. integerType .. '%(%d+%)', integerType)
            actual = actual:gsub('^' .. integerType .. '%(%d+%)', integerType)
        end
    end
    if expected == 'integer' then expected = 'int' end
    if actual == 'integer' then actual = 'int' end
    return actual == expected
end

local function columnDefinitionMatches(dialect, col, currentInfo)
    if not columnTypeMatches(dialect, col, currentInfo) then return false end
    if currentInfo.nullable ~= col.nullable then return false end

    local expectedDefault = normalizedDefault(
        col.default ~= nil and dialect.formatDefault(col.kind, col.default) or nil, col.kind)
    local actualDefault = normalizedDefault(currentInfo.default, col.kind)
    if expectedDefault ~= actualDefault then return false end
    return true
end

function Schema.assertColumnDefinition(tableName, columnName, kind, options, nullable, default)
    local dialect = Database.dialect
    local currentInfo = dialect.introspectColumn(tableName, columnName)
    if not currentInfo then
        error('Schema.assertColumnDefinition: missing column ' .. tableName .. '.' .. columnName, 2)
    end
    local col = {
        name = columnName,
        kind = kind,
        opts = options or {},
        nullable = nullable == true,
        default = default,
    }
    if not columnDefinitionMatches(dialect, col, currentInfo) then
        local expectedType = dialect.columnType(kind, options or {}, false)
        local expectedDefault = default ~= nil and dialect.formatDefault(kind, default) or nil
        error('Schema.assertColumnDefinition: existing column ' .. tableName .. '.' .. columnName ..
              ' does not match the expected definition (expected type=' .. tostring(expectedType) ..
              ', nullable=' .. tostring(nullable == true) .. ', default=' .. tostring(expectedDefault) ..
              '; got type=' .. tostring(currentInfo.columnType or currentInfo.type) ..
              ', nullable=' .. tostring(currentInfo.nullable) .. ', default=' ..
              tostring(currentInfo.default) .. ')', 2)
    end
    return true
end

--- Modify an existing table
function Schema.table(tableName, callback)
    local dialect = Database.dialect
    local q = dialect.quoteIdentifier
    local blueprint = Blueprint.new(tableName)
    blueprint.isAltering = true
    callback(blueprint)

    for _, col in ipairs(blueprint.dropForeignIds) do
        Schema.dropForeignId(tableName, col)
    end

    local statements = {}

    for _, col in ipairs(blueprint.columns) do
        if col.change then
            local currentInfo = dialect.introspectColumn(tableName, col.name)
            if not currentInfo then
                error('Schema.table: cannot :change() column "' .. col.name ..
                      '" on table "' .. tableName .. '" — it does not exist', 2)
            end
            for _, stmt in ipairs(dialect.alterModifyColumnStatements(tableName, col, currentInfo, q)) do
                table.insert(statements, stmt)
            end
        else
            local currentInfo = dialect.introspectColumn(tableName, col.name)
            if currentInfo then
                if not columnDefinitionMatches(dialect, col, currentInfo) then
                    error('Schema.table: existing column ' .. tableName .. '.' .. col.name ..
                          ' does not match the requested definition', 2)
                end
            else
                local typeStr = dialect.columnType(col.kind, col.opts, col.autoIncrement)
                local def = q(col.name) .. ' ' .. typeStr

                if not col.nullable then
                    def = def .. ' NOT NULL'
                end

                if col.default ~= nil then
                    def = def .. ' DEFAULT ' .. dialect.formatDefault(col.kind, col.default)
                end

                table.insert(statements, 'ALTER TABLE ' .. q(tableName) .. ' ADD COLUMN ' .. def .. ';')
            end
        end
    end

    for _, idx in ipairs(blueprint.indexes) do
        local metadata = indexMetadata(tableName, idx.name)
        if metadata then
            if not indexMatches(metadata, idx) then
                error('Schema.table: existing index ' .. idx.name .. ' on ' .. tableName ..
                      ' does not match the requested definition', 2)
            end
        else
            for _, stmt in ipairs(dialect.alterAddIndexStatements(tableName, idx, q)) do
                table.insert(statements, stmt)
            end
        end
    end

    for _, fk in ipairs(blueprint.foreignKeys) do
        local constraintName = foreignKeyName(tableName, fk.column)
        local constraints = foreignKeyMetadata(tableName, fk.column)
        local existing
        for _, constraint in ipairs(constraints) do
            if constraint.name == constraintName then
                existing = constraint
                break
            elseif constraint.referencedTable == fk.on and constraint.referencedColumn == fk.references then
                existing = constraint
            else
                error('Schema.table: a different foreign key already uses ' .. tableName .. '.' .. fk.column, 2)
            end
        end
        if existing then
            local existingDelete = type(existing.onDelete) == 'string' and existing.onDelete:upper() or nil
            local existingUpdate = type(existing.onUpdate) == 'string' and existing.onUpdate:upper() or nil
            if existing.referencedTable ~= fk.on or existing.referencedColumn ~= fk.references or
               existingDelete ~= fk.onDelete:upper() or existingUpdate ~= fk.onUpdate:upper() then
                error('Schema.table: existing foreign key on ' .. tableName .. '.' .. fk.column ..
                      ' does not match the requested target or update/delete rules', 2)
            end
        else
            table.insert(statements,
                'ALTER TABLE ' .. q(tableName) .. ' ADD CONSTRAINT ' .. q(constraintName) ..
                ' FOREIGN KEY (' .. q(fk.column) .. ') REFERENCES ' .. q(fk.on) .. '(' .. q(fk.references) .. ')' ..
                ' ON DELETE ' .. fk.onDelete .. ' ON UPDATE ' .. fk.onUpdate .. ';')
        end
    end

    for _, sql in ipairs(statements) do
        Database.query(sql, {})
    end
end

--- Check if a column exists
function Schema.hasColumn(tableName, columnName)
    local sql = 'SELECT COUNT(*) as count FROM information_schema.COLUMNS WHERE ' ..
                Database.dialect.tableExistsPredicate() .. ' AND TABLE_NAME = ? AND COLUMN_NAME = ?'
    local result = queryRows(sql, {tableName, columnName}, 'hasColumn')
    return result[1] ~= nil and (tonumber(result[1].count) or 0) > 0
end

--- Drop a column
function Schema.dropColumn(tableName, columnName)
    if not Schema.hasColumn(tableName, columnName) then
        return true
    end
    local q = Database.dialect.quoteIdentifier
    local sql = 'ALTER TABLE ' .. q(tableName) .. ' DROP COLUMN ' .. q(columnName)
    return Database.query(sql, {})
end

indexMetadata = function(tableName, indexNameValue)
    local rows
    if isPostgres() then
        rows = queryRows(
            'SELECT idx.relname AS index_name, i.indisunique AS is_unique, ' ..
            'att.attname AS column_name, key.ordinality AS seq_in_index ' ..
            'FROM pg_class tbl JOIN pg_namespace ns ON ns.oid = tbl.relnamespace ' ..
            'JOIN pg_index i ON i.indrelid = tbl.oid JOIN pg_class idx ON idx.oid = i.indexrelid ' ..
            'JOIN LATERAL unnest(i.indkey) WITH ORDINALITY AS key(attnum, ordinality) ' ..
            'ON key.ordinality <= i.indnkeyatts ' ..
            'JOIN pg_attribute att ON att.attrelid = tbl.oid AND att.attnum = key.attnum ' ..
            'WHERE ns.nspname = current_schema() AND tbl.relname = ? AND idx.relname = ? ' ..
            'ORDER BY key.ordinality',
            {tableName, indexNameValue}, 'hasIndex')
    else
        rows = queryRows(
            'SELECT INDEX_NAME AS index_name, NON_UNIQUE AS non_unique, ' ..
            'COLUMN_NAME AS column_name, SEQ_IN_INDEX AS seq_in_index ' ..
            'FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() ' ..
            'AND TABLE_NAME = ? AND INDEX_NAME = ? ORDER BY SEQ_IN_INDEX',
            {tableName, indexNameValue}, 'hasIndex')
    end

    if #rows == 0 then return nil end
    local metadata = {name = indexNameValue, unique = true, columns = {}}
    for _, row in ipairs(rows) do
        local unique = row.is_unique
        if unique == nil then unique = row.IS_UNIQUE end
        if unique ~= nil then
            unique = unique == true or unique == 1 or unique == '1' or unique == 't' or unique == 'true'
        else
            local nonUnique = row.non_unique
            if nonUnique == nil then nonUnique = row.NON_UNIQUE end
            unique = tonumber(nonUnique) == 0
        end
        metadata.unique = metadata.unique and unique
        local column = row.column_name or row.COLUMN_NAME
        if column then metadata.columns[#metadata.columns + 1] = column end
    end
    return metadata
end

indexMatches = function(metadata, index)
    if metadata.unique ~= index.unique then return false end
    if #metadata.columns == 0 then return true end
    if #metadata.columns ~= #index.columns then return false end
    for position, column in ipairs(index.columns) do
        if metadata.columns[position] ~= column then return false end
    end
    return true
end

--- Check for an index with an exact name on a table in the active schema.
function Schema.hasIndex(tableName, indexNameValue)
    return indexMetadata(tableName, indexNameValue) ~= nil
end

--- Check whether an exact-name index is unique. Returns false if it is absent.
function Schema.hasUniqueIndex(tableName, indexNameValue)
    local metadata = indexMetadata(tableName, indexNameValue)
    return metadata ~= nil and metadata.unique
end

foreignKeyMetadata = function(tableName, columnName)
    local rows
    if isPostgres() then
        rows = queryRows(
            'SELECT con.conname AS constraint_name, ref.relname AS referenced_table_name, ' ..
            'ref_att.attname AS referenced_column_name, con.confdeltype AS delete_rule_code, ' ..
            'con.confupdtype AS update_rule_code ' ..
            'FROM pg_constraint con JOIN pg_class tbl ON tbl.oid = con.conrelid ' ..
            'JOIN pg_namespace ns ON ns.oid = tbl.relnamespace JOIN pg_class ref ON ref.oid = con.confrelid ' ..
            'JOIN LATERAL unnest(con.conkey) WITH ORDINALITY AS local_key(attnum, ordinality) ON true ' ..
            'JOIN LATERAL unnest(con.confkey) WITH ORDINALITY AS ref_key(attnum, ordinality) ' ..
            'ON ref_key.ordinality = local_key.ordinality ' ..
            'JOIN pg_attribute local_att ON local_att.attrelid = tbl.oid AND local_att.attnum = local_key.attnum ' ..
            'JOIN pg_attribute ref_att ON ref_att.attrelid = ref.oid AND ref_att.attnum = ref_key.attnum ' ..
            "WHERE con.contype = 'f' AND ns.nspname = current_schema() AND tbl.relname = ? AND local_att.attname = ?",
            {tableName, columnName}, 'foreignKeyMetadata')
    else
        rows = queryRows(
            'SELECT kcu.CONSTRAINT_NAME AS constraint_name, kcu.REFERENCED_TABLE_NAME AS referenced_table_name, ' ..
            'kcu.REFERENCED_COLUMN_NAME AS referenced_column_name, rc.DELETE_RULE AS delete_rule, ' ..
            'rc.UPDATE_RULE AS update_rule FROM information_schema.KEY_COLUMN_USAGE kcu ' ..
            'JOIN information_schema.REFERENTIAL_CONSTRAINTS rc ON rc.CONSTRAINT_SCHEMA = kcu.CONSTRAINT_SCHEMA ' ..
            'AND rc.TABLE_NAME = kcu.TABLE_NAME AND rc.CONSTRAINT_NAME = kcu.CONSTRAINT_NAME ' ..
            'WHERE kcu.TABLE_SCHEMA = DATABASE() AND kcu.TABLE_NAME = ? AND kcu.COLUMN_NAME = ? ' ..
            'AND kcu.REFERENCED_TABLE_NAME IS NOT NULL',
            {tableName, columnName}, 'foreignKeyMetadata')
    end
    local postgresRules = {
        a = 'NO ACTION',
        r = 'RESTRICT',
        c = 'CASCADE',
        n = 'SET NULL',
        d = 'SET DEFAULT',
    }
    local constraints = {}
    for _, row in ipairs(rows) do
        local onDelete = row.delete_rule or row.DELETE_RULE
        local onUpdate = row.update_rule or row.UPDATE_RULE
        if isPostgres() then
            onDelete = postgresRules[row.delete_rule_code or row.DELETE_RULE_CODE]
            onUpdate = postgresRules[row.update_rule_code or row.UPDATE_RULE_CODE]
        end
        constraints[#constraints + 1] = {
            name = row.constraint_name or row.CONSTRAINT_NAME,
            referencedTable = row.referenced_table_name or row.REFERENCED_TABLE_NAME,
            referencedColumn = row.referenced_column_name or row.REFERENCED_COLUMN_NAME,
            onDelete = onDelete,
            onUpdate = onUpdate,
        }
    end
    return constraints
end

--- Drop the actual foreign key on this column. Older CREATE TABLE migrations
--- emitted unnamed constraints, so their database-assigned name can differ
--- from the current naming convention. When a column has multiple FKs, prefer
--- the convention name; otherwise fail safely instead of deleting an
--- ambiguous constraint.
function Schema.dropForeign(tableName, columnName)
    local q = Database.dialect.quoteIdentifier
    local expectedName = foreignKeyName(tableName, columnName)
    local constraintNames = {}
    for _, constraint in ipairs(foreignKeyMetadata(tableName, columnName)) do
        if type(constraint.name) == 'string' and constraint.name ~= '' then
            constraintNames[#constraintNames + 1] = constraint.name
        end
    end
    if #constraintNames == 0 then return true end

    local constraintName
    for _, name in ipairs(constraintNames) do
        if name == expectedName then
            constraintName = name
            break
        end
    end
    if not constraintName and #constraintNames == 1 then
        constraintName = constraintNames[1]
    end
    if not constraintName then
        error('Schema.dropForeign: multiple foreign keys use ' .. tableName .. '.' .. columnName ..
              ' and none matches the generated name', 2)
    end

    local sql
    if isPostgres() then
        sql = 'ALTER TABLE ' .. q(tableName) .. ' DROP CONSTRAINT ' .. q(constraintName)
    else
        sql = 'ALTER TABLE ' .. q(tableName) .. ' DROP FOREIGN KEY ' .. q(constraintName)
    end
    return Database.query(sql, {})
end

--- Drop the unique index derived from table and column names if it exists.
function Schema.dropUnique(tableName, columnName)
    local q = Database.dialect.quoteIdentifier
    local name = indexName(tableName, {columnName}, 'unique')
    local metadata = indexMetadata(tableName, name)
    if not metadata then return true end
    if not metadata.unique then
        error('Schema.dropUnique: expected unique index ' .. name .. ' on ' .. tableName, 2)
    end

    local sql
    if isPostgres() then
        local constraints = queryRows(
            'SELECT con.conname AS constraint_name FROM pg_constraint con ' ..
            'JOIN pg_class tbl ON tbl.oid = con.conrelid JOIN pg_namespace ns ON ns.oid = tbl.relnamespace ' ..
            "WHERE ns.nspname = current_schema() AND tbl.relname = ? AND con.conname = ? AND con.contype = 'u'",
            {tableName, name}, 'dropUnique')
        if #constraints > 0 then
            sql = 'ALTER TABLE ' .. q(tableName) .. ' DROP CONSTRAINT ' .. q(name)
        else
            sql = 'DROP INDEX ' .. q(name)
        end
    else
        sql = 'ALTER TABLE ' .. q(tableName) .. ' DROP INDEX ' .. q(name)
    end
    return Database.query(sql, {})
end

--- Drop the FK first because it may depend on the supporting index, then the
--- convention-named unique index if present, then the column.
function Schema.dropForeignId(tableName, columnName)
    Schema.dropForeign(tableName, columnName)
    Schema.dropUnique(tableName, columnName)
    Schema.dropColumn(tableName, columnName)
end

--- Rename a column
function Schema.renameColumn(tableName, from, to)
    local sql = Database.dialect.renameColumnSQL(tableName, from, to)
    return Database.query(sql, {})
end

--- Rename a table
function Schema.renameTable(from, to)
    local sql = Database.dialect.renameTableSQL(from, to)
    return Database.query(sql, {})
end

-- Exposed for unit tests that need to construct/inspect a Blueprint directly
-- (e.g. verifying :change() without driving a full Schema.table() call).
Schema.Blueprint = Blueprint

return Schema
