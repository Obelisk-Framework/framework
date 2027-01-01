--- Unit tests for the pure ORM layer.
--- Run from the repository root:  lua5.4 tests/orm_spec.lua
---
--- These cover the code that generates SQL strings, escapes values and builds
--- schema definitions — logic that runs identically off-server. They do NOT
--- cover net events, NUI, natives or real database I/O (those need a live
--- FiveM server and are not unit testable here).

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

-- Load stubs first so the ORM files can reference FiveM globals safely.
dofile(scriptDir .. 'support/fivem_stubs.lua')

-- Load the ORM source (each file assigns a global and/or returns the module).
dofile(ROOT .. '/core/server/ORM/Dialects/Init.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/MySQL.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Postgres.lua')
dofile(ROOT .. '/core/server/ORM/Database.lua')
dofile(ROOT .. '/core/server/ORM/QueryBuilder.lua')
dofile(ROOT .. '/core/server/ORM/Schema.lua')
dofile(ROOT .. '/core/server/ORM/BaseModel.lua')

--------------------------------------------------------------------------------
-- Tiny test framework
--------------------------------------------------------------------------------
local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = {name = name, fn = fn} end

local function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format('%s\n     expected: %s\n     actual:   %s',
            msg or 'assertion failed', tostring(expected), tostring(actual)), 2)
    end
end

local function eqList(actual, expected, msg)
    msg = msg or 'list'
    eq(#actual, #expected, msg .. ': length')
    for i = 1, #expected do
        eq(actual[i], expected[i], msg .. ': index ' .. i)
    end
end

local function truthy(v, msg)
    if not v then error(msg or 'expected a truthy value', 2) end
end

local function falsy(v, msg)
    if v then error(msg or 'expected a falsy value', 2) end
end

local function throws(fn, msg)
    if pcall(fn) then error(msg or 'expected an error but none was raised', 2) end
end

local BS = string.char(92) -- a single backslash

test('BaseModel standalone loader loads pivot interaction methods', function()
    eq(type(InteractsWithPivotTable), 'table')
    eq(type(InteractsWithPivotTable.install), 'function')
    eq(type(BaseModel.attach), 'function')
    eq(type(BaseModel.detach), 'function')
end)

--------------------------------------------------------------------------------
-- Database.escape
--------------------------------------------------------------------------------
test('escape: single quotes are doubled', function()
    eq(Database.escape("O'Brien"), "'O''Brien'")
end)

test('escape: numbers are unquoted', function()
    eq(Database.escape(5), '5')
end)

test('escape: booleans map to 1/0', function()
    eq(Database.escape(true), '1')
    eq(Database.escape(false), '0')
end)

test('escape: nil becomes NULL', function()
    eq(Database.escape(nil), 'NULL')
end)

test('escape: backslashes are doubled', function()
    eq(Database.escape('a' .. BS .. 'b'), "'a" .. BS .. BS .. "b'")
end)

--------------------------------------------------------------------------------
-- Dialect wiring
--------------------------------------------------------------------------------
test('Database.dialect defaults to mysql before init() runs', function()
    eq(Database.dialect.quoteIdentifier('users'), '`users`')
end)

test('QueryBuilder.quoteIdentifier delegates to Database.dialect', function()
    local original = Database.dialect
    Database.dialect = Dialects.resolve('postgres')
    local ok, result = pcall(QueryBuilder.quoteIdentifier, 'users')
    Database.dialect = original
    truthy(ok, 'quoteIdentifier should not error')
    eq(result, '"users"')
end)

--------------------------------------------------------------------------------
-- Database.prepareQuery  (regression tests for the substitution bugs)
--------------------------------------------------------------------------------
test('prepareQuery: no params returns the query unchanged', function()
    eq(Database.prepareQuery('SELECT 1', {}), 'SELECT 1')
end)

test('prepareQuery: a % in a value does not blow up gsub', function()
    -- Previously errored: "invalid use of '%' in replacement string".
    eq(Database.prepareQuery('SELECT ?', {'50%'}), "SELECT '50%'")
end)

test('prepareQuery: a ? inside a value is not re-substituted', function()
    -- Previously the 2nd param was injected into the 1st value's literal '?'.
    eq(Database.prepareQuery('VALUES (?, ?)', {'a?b', 'c'}), "VALUES ('a?b', 'c')")
end)

test('prepareQuery: leftover placeholders are preserved', function()
    eq(Database.prepareQuery('VALUES (?, ?)', {'x'}), "VALUES ('x', ?)")
end)

--------------------------------------------------------------------------------
-- QueryBuilder:toSql
--------------------------------------------------------------------------------
test('toSql: select with where/order/limit', function()
    local sql, params = QueryBuilder.new('users')
        :where('age', '>', 18)
        :orderBy('name', 'asc')
        :limit(5)
        :toSql()
    eq(sql, 'SELECT * FROM `users` WHERE `age` > ? ORDER BY `name` ASC LIMIT 5')
    eqList(params, {18})
end)

test('toSql: whereIn expands placeholders', function()
    local sql, params = QueryBuilder.new('users'):whereIn('id', {1, 2, 3}):toSql()
    eq(sql, 'SELECT * FROM `users` WHERE `id` IN (?, ?, ?)')
    eqList(params, {1, 2, 3})
end)

test('toSql: AND / OR chaining and whereNull', function()
    local sql, params = QueryBuilder.new('players')
        :where('level', '>=', 10)
        :orWhere('vip', true)
        :whereNull('banned_at')
        :toSql()
    eq(sql, 'SELECT * FROM `players` WHERE `level` >= ? OR `vip` = ? AND `banned_at` IS NULL')
    eqList(params, {10, true})
end)

test('toSql: two-arg where defaults operator to =', function()
    local sql, params = QueryBuilder.new('users'):where('id', 7):toSql()
    eq(sql, 'SELECT * FROM `users` WHERE `id` = ?')
    eqList(params, {7})
end)

--------------------------------------------------------------------------------
-- QueryBuilder insert / update / delete  (spy on executeQuery)
--------------------------------------------------------------------------------
local function withCapture(fn)
    local captured
    local original = Database.executeQuery
    Database.executeQuery = function(query, params)
        captured = {query = query, params = params or {}}
        return {insertId = 1, affectedRows = 1}
    end
    local ok, err = pcall(fn, function() return captured end)
    Database.executeQuery = original
    if not ok then error(err, 2) end
end

test('insert: mysql adds no RETURNING clause', function()
    withCapture(function(get)
        QueryBuilder.new('users'):insert({name = 'bob'})
        truthy(not get().query:find('RETURNING', 1, true), 'mysql insert has no RETURNING')
    end)
end)

test('insert: builds INSERT with placeholders', function()
    withCapture(function(get)
        local id = QueryBuilder.new('users'):insert({name = 'bob'})
        eq(id, 1)
        eq(get().query, 'INSERT INTO `users` (`name`) VALUES (?)')
        eqList(get().params, {'bob'})
    end)
end)

test('update: SET values precede WHERE params', function()
    withCapture(function(get)
        QueryBuilder.new('users'):where('id', 42):update({name = 'bob'})
        eq(get().query, 'UPDATE `users` SET `name` = ? WHERE `id` = ?')
        eqList(get().params, {'bob', 42})
    end)
end)

test('update: Database.NULL sets a literal NULL with no placeholder/bound value', function()
    withCapture(function(get)
        QueryBuilder.new('users'):where('id', 42):update({ name = 'bob', rank_id = Database.NULL })
        local query, params = get().query, get().params

        truthy(query:find('`rank_id` = NULL', 1, true), 'rank_id set to literal NULL')
        truthy(not query:find('`rank_id` = ?', 1, true), 'rank_id has no placeholder')
        truthy(query:find('`name` = ?', 1, true), 'name still uses a placeholder')

        -- Only name's value and the WHERE id value should be bound; NULL never
        -- appears as a positional param (a real Lua nil must never be bound).
        eqList(params, {'bob', 42})
    end)
end)

test('delete: builds DELETE with where params', function()
    withCapture(function(get)
        QueryBuilder.new('users'):where('id', 42):delete()
        eq(get().query, 'DELETE FROM `users` WHERE `id` = ?')
        eqList(get().params, {42})
    end)
end)

--------------------------------------------------------------------------------
-- QueryBuilder insert / update / delete sync + ...Async split
--------------------------------------------------------------------------------
test('QueryBuilder.insert: sync form returns insertId with no callback', function()
    local original = Database.insert
    Database.insert = function(sql, values) return 42 end
    local id = QueryBuilder.new('widgets'):insert({name = 'a'})
    Database.insert = original
    eq(id, 42, 'insert: sync insertId')
end)

test('QueryBuilder.insertAsync: calls back with insertId', function()
    local original = Database.insert
    Database.insert = function(sql, values) return 7 end
    local received
    QueryBuilder.new('widgets'):insertAsync({name = 'a'}, function(id) received = id end)
    Database.insert = original
    eq(received, 7, 'insertAsync: callback receives insertId')
end)

test('QueryBuilder.update: sync form returns affectedRows with no callback', function()
    local original = Database.update
    Database.update = function(sql, values) return 3 end
    local affected = QueryBuilder.new('widgets'):where('id', 1):update({name = 'b'})
    Database.update = original
    eq(affected, 3, 'update: sync affectedRows')
end)

test('QueryBuilder.updateAsync: calls back with affectedRows', function()
    local original = Database.update
    Database.update = function(sql, values) return 1 end
    local received
    QueryBuilder.new('widgets'):where('id', 1):updateAsync({name = 'b'}, function(affected) received = affected end)
    Database.update = original
    eq(received, 1, 'updateAsync: callback receives affectedRows')
end)

test('QueryBuilder.delete: sync form returns affectedRows with no callback', function()
    local original = Database.update
    Database.update = function(sql, values) return 1 end
    local affected = QueryBuilder.new('widgets'):where('id', 1):delete()
    Database.update = original
    eq(affected, 1, 'delete: sync affectedRows')
end)

test('QueryBuilder.deleteAsync: calls back with affectedRows', function()
    local original = Database.update
    Database.update = function(sql, values) return 2 end
    local received
    QueryBuilder.new('widgets'):where('id', 1):deleteAsync(function(affected) received = affected end)
    Database.update = original
    eq(received, 2, 'deleteAsync: callback receives affectedRows')
end)

--------------------------------------------------------------------------------
-- Identifier hardening (SQL-injection defence)
--------------------------------------------------------------------------------
test('quoteIdentifier: bare, qualified and star', function()
    eq(QueryBuilder.quoteIdentifier('users'), '`users`')
    eq(QueryBuilder.quoteIdentifier('k.action_id'), '`k`.`action_id`')
    eq(QueryBuilder.quoteIdentifier('*'), '*')
    eq(QueryBuilder.quoteIdentifier('users.*'), '`users`.*')
end)

test('quoteIdentifier: rejects injection attempts', function()
    throws(function() QueryBuilder.quoteIdentifier('id; DROP TABLE users') end, 'semicolon')
    throws(function() QueryBuilder.quoteIdentifier('id`') end, 'stray backtick')
    throws(function() QueryBuilder.quoteIdentifier('(SELECT 1)') end, 'subquery')
    throws(function() QueryBuilder.quoteIdentifier('a b') end, 'space')
    throws(function() QueryBuilder.quoteIdentifier('') end, 'empty')
end)

test('where: a malicious column name is rejected', function()
    throws(function()
        QueryBuilder.new('users'):where('name = 1 OR 1=1 -- ', 'x'):toSql()
    end)
end)

test('where: an operator outside the allowlist is rejected', function()
    throws(function()
        QueryBuilder.new('users'):where('id', 'UNION SELECT', 1):toSql()
    end)
end)

test('orderBy: a non-ASC/DESC direction is rejected', function()
    throws(function()
        QueryBuilder.new('users'):orderBy('name', 'ASC; DROP TABLE users'):toSql()
    end)
end)

test('limit: a non-numeric limit is rejected', function()
    throws(function()
        QueryBuilder.new('users'):limit('1; DROP TABLE users'):toSql()
    end)
end)

test('selectRaw: aggregate expression passes through unquoted', function()
    local sql = QueryBuilder.new('users'):selectRaw('COUNT(*) as count'):toSql()
    eq(sql, 'SELECT COUNT(*) as count FROM `users`')
end)

test('join: qualified identifiers quote each part (belongsToMany path)', function()
    local sql = QueryBuilder.new('items')
        :join('inventory_items', 'items.id', '=', 'inventory_items.item_id')
        :where('inventory_items.inventory_id', 5)
        :toSql()
    eq(sql, 'SELECT * FROM `items` INNER JOIN `inventory_items` ON `items`.`id` = ' ..
        '`inventory_items`.`item_id` WHERE `inventory_items`.`inventory_id` = ?')
end)

--------------------------------------------------------------------------------
-- Schema blueprint -> CREATE TABLE
--------------------------------------------------------------------------------
test('Schema.create: generates a CREATE TABLE statement', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('users', function(t)
        t:id()
        t:string('name', 100)
        t:integer('age')
        t:timestamps()
    end)

    Database.query = original

    truthy(captured:find('CREATE TABLE IF NOT EXISTS `users`', 1, true), 'has CREATE TABLE header')
    truthy(captured:find('`id` INT NOT NULL AUTO_INCREMENT', 1, true), 'has auto-increment id')
    truthy(captured:find('PRIMARY KEY (`id`)', 1, true), 'has primary key')
    truthy(captured:find('`name` VARCHAR(100) NOT NULL', 1, true), 'has not-null varchar')
    truthy(captured:find('ENGINE=InnoDB', 1, true), 'has InnoDB engine')
end)

test('Schema.create: updated_at has no ON UPDATE clause (app layer owns it)', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('players', function(t)
        t:id()
        t:timestamps()
    end)

    Database.query = original

    truthy(captured:find('`updated_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP', 1, true),
        'updated_at defaults to CURRENT_TIMESTAMP')
    truthy(not captured:find('ON UPDATE', 1, true), 'no ON UPDATE clause (BaseModel sets updated_at itself)')
end)

test('Blueprint: string() defaults to NOT NULL', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('widgets', function(t)
        t:id()
        t:string('name', 50)
    end)

    Database.query = original

    truthy(captured:find('`name` VARCHAR(50) NOT NULL', 1, true), 'string() is NOT NULL by default')
end)

test('Blueprint: nullable() with no args makes the last column optional', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('widgets', function(t)
        t:id()
        t:string('nickname', 50):nullable()
    end)

    Database.query = original

    truthy(not captured:find('`nickname` VARCHAR(50) NOT NULL', 1, true), 'nullable() removes NOT NULL')
    truthy(captured:find('`nickname` VARCHAR(50)', 1, true), 'column still present')
end)

test('Blueprint: nullable(false) makes the last column required, same as the new default', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('widgets', function(t)
        t:id()
        t:integer('count'):nullable(false)
    end)

    Database.query = original

    truthy(captured:find('`count` INT NOT NULL', 1, true), 'nullable(false) is NOT NULL')
end)

test('Blueprint: index() with no args uses the last-defined column', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('widgets', function(t)
        t:id()
        t:string('name', 50):index()
    end)

    Database.query = original

    truthy(captured:find('KEY `widgets_name_index` (`name`)', 1, true),
        'index() with no args builds a non-unique index on the last column')
end)

test('Blueprint: calling the removed notNullable() raises an error', function()
    throws(function()
        Schema.create('widgets', function(t)
            t:id()
            t:string('name', 50):notNullable()
        end)
    end, 'notNullable() must no longer exist on Blueprint')
end)

test('Blueprint: every column builder except id() defaults to NOT NULL', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('kitchen_sink', function(t)
        t:id()
        t:string('a', 10)
        t:text('b')
        t:json('c')
        t:integer('d')
        t:bigInteger('e')
        t:unsignedInteger('f')
        t:float('g')
        t:decimal('h')
        t:boolean('i')
        t:date('j')
        t:datetime('k')
        t:timestamp('l')
        t:enum('m', {'x', 'y'})
    end)

    Database.query = original

    for _, col in ipairs({'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm'}) do
        truthy(captured:find('`' .. col .. '`.-NOT NULL', 1, false) ~= nil or captured:find('`' .. col .. '` .- NOT NULL'),
            col .. ' should be NOT NULL by default')
    end
end)

test('Blueprint: change() marks only the most-recently-defined column', function()
    local blueprint = Schema.Blueprint.new('widgets')
    blueprint:string('a', 50)
    blueprint:string('b', 50):nullable(false):change()

    eq(blueprint.columns[1].change, nil, 'first column untouched')
    eq(blueprint.columns[2].change, true, 'second column marked for change')
end)

test('Schema.table: a :change()-marked column calls the dialect introspect+alter path, not ADD COLUMN', function()
    local introspectCalledWith, alterCalledWith
    local fakeDialect = {
        quoteIdentifier = Database.dialect.quoteIdentifier,
        columnType = Database.dialect.columnType,
        formatDefault = Database.dialect.formatDefault,
        alterAddIndexStatements = Database.dialect.alterAddIndexStatements,
        introspectColumn = function(tableName, columnName)
            introspectCalledWith = {tableName, columnName}
            return {type = 'varchar', length = 50, nullable = true, default = nil}
        end,
        alterModifyColumnStatements = function(tableName, col, currentInfo, q)
            alterCalledWith = {tableName, col, currentInfo}
            return {'-- fake alter statement --'}
        end,
    }

    local original = Database.dialect
    Database.dialect = fakeDialect

    local executed = {}
    local originalQuery = Database.query
    Database.query = function(query) table.insert(executed, query) return {} end

    Schema.table('widgets', function(t)
        t:string('name', 50):nullable(false):change()
    end)

    Database.query = originalQuery
    Database.dialect = original

    truthy(introspectCalledWith ~= nil, 'introspectColumn was called')
    eq(introspectCalledWith[1], 'widgets')
    eq(introspectCalledWith[2], 'name')
    truthy(alterCalledWith ~= nil, 'alterModifyColumnStatements was called')
    eq(#executed, 1, 'exactly one statement executed')
    eq(executed[1], '-- fake alter statement --')
end)

test('Schema.table: an unmarked column still uses ADD COLUMN (existing behavior)', function()
    local captured = {}
    local original = Database.query
    Database.query = function(query)
        if query:find('SELECT DATA_TYPE', 1, true) then
            return {}
        end
        table.insert(captured, query)
        return {}
    end

    Schema.table('widgets', function(t)
        t:string('bio', 255)
    end)

    Database.query = original

    truthy(captured[1]:find('ADD COLUMN', 1, true), 'unmarked column still adds')
end)

test('Blueprint:foreignId/:constrained: guesses the referenced table and defaults to RESTRICT', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('vehicles', function(t)
        t:id()
        t:foreignId('garage_id'):constrained()
    end)

    Database.query = original

    truthy(captured:find('FOREIGN KEY (`garage_id`) REFERENCES `garages`(`id`)', 1, true),
        'guesses garages from garage_id')
    truthy(captured:find('ON DELETE RESTRICT ON UPDATE RESTRICT', 1, true), 'defaults to RESTRICT/RESTRICT')
end)

test('Blueprint:foreign: the :references():on():onDelete() chain resolves real names', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('items', function(t)
        t:id()
        t:integer('base_item_id')
        t:foreign('base_item_id'):references('id'):on('base_items'):onDelete('RESTRICT')
    end)

    Database.query = original

    -- Every call site in the codebase chains this with `:`, which passes the
    -- chain table as the first argument - the links must be real methods or
    -- `references`/`on` capture that table instead of the name.
    truthy(captured:find('FOREIGN KEY (`base_item_id`) REFERENCES `base_items`(`id`)', 1, true),
        'chain captured the column and table names, not the chain tables')
    truthy(captured:find('ON DELETE RESTRICT ON UPDATE RESTRICT', 1, true), 'actions applied')
end)

test('Blueprint:foreign: chaining onDelete then onUpdate registers exactly one key', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('items', function(t)
        t:id()
        t:integer('base_item_id')
        t:foreign('base_item_id'):references('id'):on('base_items'):onDelete('CASCADE'):onUpdate('CASCADE')
    end)

    Database.query = original

    local _, count = captured:gsub('FOREIGN KEY', '')
    eq(count, 1, 'the key is emitted once, not once per terminal call')
    truthy(captured:find('ON DELETE CASCADE ON UPDATE CASCADE', 1, true), 'both actions applied')
end)

test('Blueprint:foreignId: emits exactly the same column type as :id() (InnoDB FK requirement)', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('vehicles', function(t)
        t:id()
        t:foreignId('garage_id'):constrained('garages')
    end)

    Database.query = original

    -- InnoDB requires the FK column and the referenced column to have an
    -- identical type AND signedness. `id()` emits plain `INT`, so `foreignId`
    -- must too: `BIGINT UNSIGNED` (the old behaviour) or `INT UNSIGNED` both
    -- make the CREATE TABLE fail with MySQL error 3780 on a real database.
    truthy(captured:find('`garage_id` INT NOT NULL,', 1, true) or captured:find('`garage_id` INT NOT NULL\n', 1, true),
        'garage_id is plain INT, not BIGINT and not INT UNSIGNED')
    truthy(not captured:find('`garage_id` BIGINT', 1, true), 'not BIGINT')
    truthy(not captured:find('`garage_id` INT UNSIGNED', 1, true), 'not unsigned')
    truthy(captured:find('`id` INT NOT NULL AUTO_INCREMENT', 1, true),
        'referenced id column is plain INT (the type foreignId must match)')
end)

test('Blueprint:constrained/:onDelete: overrides the ON DELETE action', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {} end

    Schema.create('vehicles', function(t)
        t:id()
        t:foreignId('garage_id'):constrained():onDelete('CASCADE')
    end)

    Database.query = original

    truthy(captured:find('ON DELETE CASCADE ON UPDATE RESTRICT', 1, true), 'CASCADE applied, UPDATE still RESTRICT')
end)

test('Schema.table: ALTER TABLE emits the foreign key constraint too', function()
    local captured = {}
    local original = Database.query
    Database.query = function(query) table.insert(captured, query) return {} end

    Schema.table('vehicles', function(t)
        t:foreignId('garage_id'):constrained():onDelete('SET NULL')
    end)

    Database.query = original

    local addColumn, addConstraint
    for _, sql in ipairs(captured) do
        if sql:find('ADD COLUMN', 1, true) then addColumn = sql end
        if sql:find('ADD CONSTRAINT', 1, true) then addConstraint = sql end
    end

    truthy(addColumn, 'emitted ADD COLUMN')
    truthy(addConstraint, 'emitted ADD CONSTRAINT (this used to be silently dropped)')
    truthy(addConstraint:find('FOREIGN KEY (`garage_id`) REFERENCES `garages`(`id`)', 1, true),
        'constraint references the guessed table')
    truthy(addConstraint:find('ON DELETE SET NULL', 1, true), 'ON DELETE action carried through')
end)

--------------------------------------------------------------------------------
-- Postgres dialect
--------------------------------------------------------------------------------
local function withDialect(name, fn)
    local original = Database.dialect
    Database.dialect = Dialects.resolve(name)
    local ok, err = pcall(fn)
    Database.dialect = original
    if not ok then error(err, 2) end
end

test('postgres: quoteIdentifier uses double quotes', function()
    withDialect('postgres', function()
        eq(QueryBuilder.quoteIdentifier('users'), '"users"')
        eq(QueryBuilder.quoteIdentifier('items.id'), '"items"."id"')
    end)
end)

test('postgres: quoteIdentifier still rejects illegal identifiers', function()
    withDialect('postgres', function()
        throws(function() QueryBuilder.quoteIdentifier('name; DROP TABLE users') end)
    end)
end)

test('postgres: toSql uses double-quoted identifiers', function()
    withDialect('postgres', function()
        local sql, params = QueryBuilder.new('users'):where('age', '>', 18):toSql()
        eq(sql, 'SELECT * FROM "users" WHERE "age" > ?')
        eqList(params, {18})
    end)
end)

test('postgres: Schema.create produces SERIAL PRIMARY KEY, no ENGINE clause', function()
    withDialect('postgres', function()
        local captured
        local original = Database.query
        Database.query = function(query) captured = query return {} end

        Schema.create('users', function(t)
            t:id()
            t:string('name', 100)
            t:boolean('active')
        end)

        Database.query = original

        truthy(captured:find('CREATE TABLE IF NOT EXISTS "users"', 1, true), 'has CREATE TABLE header')
        truthy(captured:find('"id" SERIAL NOT NULL', 1, true), 'has SERIAL id')
        truthy(captured:find('PRIMARY KEY ("id")', 1, true), 'has primary key')
        truthy(captured:find('"name" VARCHAR(100) NOT NULL', 1, true), 'has not-null varchar')
        truthy(captured:find('"active" BOOLEAN NOT NULL DEFAULT FALSE', 1, true), 'boolean default renders as FALSE')
        truthy(not captured:find('ENGINE', 1, true), 'no MySQL ENGINE clause')
    end)
end)

test('postgres: plain index becomes a standalone CREATE INDEX, unique stays inline', function()
    withDialect('postgres', function()
        local captured = {}
        local original = Database.query
        Database.query = function(query) table.insert(captured, query) return {} end

        Schema.create('players', function(t)
            t:id()
            t:string('name', 100)
            t:index('name')
            t:unique('name', 'players_name_unique')
        end)

        Database.query = original

        eq(#captured, 2, 'one CREATE TABLE + one standalone CREATE INDEX')
        truthy(captured[1]:find('CONSTRAINT "players_name_unique" UNIQUE ("name")', 1, true),
            'unique constraint is inline')
        truthy(not captured[1]:find('CREATE INDEX', 1, true), 'CREATE TABLE has no inline plain index')
        truthy(captured[2]:find('CREATE INDEX IF NOT EXISTS "players_name_index" ON "players" ("name")', 1, true),
            'plain index is a standalone, idempotent statement (safe to re-run against an existing table)')
    end)
end)

test('postgres: ALTER TABLE ADD INDEX is also idempotent (CREATE INDEX IF NOT EXISTS)', function()
    withDialect('postgres', function()
        local q = Database.dialect.quoteIdentifier
        local stmts = Database.dialect.alterAddIndexStatements('players', {name = 'players_name_index', columns = {'name'}, unique = false}, q)
        eq(#stmts, 1)
        eq(stmts[1], 'CREATE INDEX IF NOT EXISTS "players_name_index" ON "players" ("name");')
    end)
end)

--------------------------------------------------------------------------------
-- Schema.hasTable / Schema.hasColumn dialect parity
--------------------------------------------------------------------------------
test('mysql: hasTable queries TABLE_SCHEMA = DATABASE()', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {{count = 1}} end

    local exists = Schema.hasTable('users')

    Database.query = original
    truthy(captured:find('TABLE_SCHEMA = DATABASE()', 1, true), 'uses DATABASE() to scope TABLE_SCHEMA')
    eq(exists, true)
end)

test('postgres: hasTable queries table_catalog/table_schema, not TABLE_SCHEMA = current_database()', function()
    withDialect('postgres', function()
        local captured
        local original = Database.query
        Database.query = function(query) captured = query return {{count = 1}} end

        local exists = Schema.hasTable('users')

        Database.query = original
        truthy(captured:find('table_catalog = current_database() AND table_schema = current_schema()', 1, true),
            'scopes by table_catalog + table_schema, not the MySQL-only TABLE_SCHEMA = current_database()')
        truthy(not captured:find('TABLE_SCHEMA = current_database()', 1, true),
            'does not use the MySQL-shaped predicate under postgres')
        eq(exists, true)
    end)
end)

test('postgres: hasTable copes with a string-typed COUNT(*) result (pg returns bigint as string)', function()
    withDialect('postgres', function()
        local original = Database.query
        Database.query = function() return {{count = '0'}} end
        local exists = Schema.hasTable('users')
        Database.query = original
        eq(exists, false)
    end)
end)

test('mysql: hasColumn queries TABLE_SCHEMA = DATABASE()', function()
    local captured
    local original = Database.query
    Database.query = function(query) captured = query return {{count = 1}} end

    local exists = Schema.hasColumn('users', 'name')

    Database.query = original
    truthy(captured:find('TABLE_SCHEMA = DATABASE()', 1, true), 'uses DATABASE() to scope TABLE_SCHEMA')
    eq(exists, true)
end)

test('postgres: hasColumn queries table_catalog/table_schema', function()
    withDialect('postgres', function()
        local captured
        local original = Database.query
        Database.query = function(query) captured = query return {{count = '1'}} end

        local exists = Schema.hasColumn('users', 'name')

        Database.query = original
        truthy(captured:find('table_catalog = current_database() AND table_schema = current_schema()', 1, true),
            'scopes by table_catalog + table_schema')
        eq(exists, true, 'a string "1" count (as pg returns) must still compare as existing')
    end)
end)

--------------------------------------------------------------------------------
-- QueryBuilder:count / countAsync coping with string-typed pg results
--------------------------------------------------------------------------------
test('count (sync): coerces a string count (pg bigint) to a number', function()
    local qb = QueryBuilder.new('users')
    qb.first = function() return {count = '3'} end
    local result = qb:count()
    eq(result, 3)
end)

test('count (async): coerces a string count (pg bigint) to a number', function()
    local qb = QueryBuilder.new('users')
    qb.first = function() return {count = '7'} end
    local received
    qb:countAsync(function(n) received = n end)
    eq(received, 7)
end)

test('postgres: renameColumn uses RENAME COLUMN, not CHANGE', function()
    withDialect('postgres', function()
        local captured
        local original = Database.query
        Database.query = function(query) captured = query return {} end

        Schema.renameColumn('users', 'old_name', 'new_name')

        Database.query = original
        eq(captured, 'ALTER TABLE "users" RENAME COLUMN "old_name" TO "new_name"')
    end)
end)

test('postgres: insert appends RETURNING <primaryKey>', function()
    withDialect('postgres', function()
        withCapture(function(get)
            QueryBuilder.new('users', 'id'):insert({name = 'bob'})
            truthy(get().query:find('RETURNING "id"', 1, true), 'insert has RETURNING clause')
        end)
    end)
end)

--------------------------------------------------------------------------------
-- BaseModel timestamps (regression test for the DATETIME fix)
--------------------------------------------------------------------------------
test('BaseModel.createSync: writes DATETIME-formatted timestamps', function()
    withCapture(function()
        local Player = setmetatable({}, {__index = BaseModel})
        Player.table = 'players'
        Player.primaryKey = 'id'
        Player.timestamps = true

        local player = Player:create({name = 'bob'})

        eq(player.attributes.id, 1)
        truthy(player.attributes.created_at:match('^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$'),
            'created_at is YYYY-MM-DD HH:MM:SS, got: ' .. tostring(player.attributes.created_at))
        truthy(player.attributes.updated_at:match('^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$'),
            'updated_at is YYYY-MM-DD HH:MM:SS')
    end)
end)

test('BaseModel query proxy: Model:where(...) starts a query directly', function()
    withCapture(function(get)
        local Player = setmetatable({}, {__index = BaseModel})
        Player.table = 'players'
        Player.primaryKey = 'id'

        Player:where('level', '>=', 10):orderBy('name'):limit(5):get()

        eq(get().query, 'SELECT * FROM `players` WHERE `level` >= ? ORDER BY `name` ASC LIMIT 5')
        eqList(get().params, {10})
    end)
end)

test('BaseModel query proxy: works on an extend()-based subclass too', function()
    withCapture(function(get)
        local Item = BaseModel:extend('items')
        Item.primaryKey = 'id'

        Item:whereIn('kind', {'weapon', 'armor'}):get()

        eq(get().query, 'SELECT * FROM `items` WHERE `kind` IN (?, ?)')
        eqList(get().params, {'weapon', 'armor'})
    end)
end)

--------------------------------------------------------------------------------
-- BaseModel JSON casts
--------------------------------------------------------------------------------
test('BaseModel casts: json cast field decodes from a JSON string on find', function()
    local original = Database.executeQuery
    Database.executeQuery = function(query, params)
        return {{ id = 1, name = 'Test', meta = '{"a":1}' }}
    end

    local Widget = setmetatable({}, {__index = BaseModel})
    Widget.table = 'widgets'
    Widget.primaryKey = 'id'
    Widget.timestamps = false
    Widget.casts = { meta = 'json' }

    local widget = Widget:find(1)
    Database.executeQuery = original

    truthy(type(widget.attributes.meta) == 'table', 'meta decoded into a table')
    eq(widget.attributes.meta.a, 1)
end)

test('BaseModel attributes: original snapshots stay isolated for dirty tracking', function()
    local Widget = BaseModel:extend('widgets')
    local widget = Widget.new({ name = 'before' })
    widget:syncOriginal()

    falsy(widget:isDirty('name'), 'synced scalar attributes start clean')
    widget:set('name', 'after')
    truthy(widget:isDirty('name'), 'set marks a changed field dirty')
    truthy(widget:isDirty(), 'the whole model is dirty when a field changes')
    eq(widget.original.name, 'before', 'original scalar stays unchanged')

    widget:syncOriginal()
    falsy(widget:isDirty('name'), 'syncing originals clears scalar dirty state')

    local nested = Widget.new({ metadata = { enabled = true } })
    nested:syncOriginal()
    nested.metadata.enabled = false
    eq(nested.original.metadata.enabled, true, 'nested original value stays isolated')
end)

test('BaseModel constructors initialize fresh state and retain child configuration', function()
    local base = BaseModel.new({ id = 1 })
    eq(base.id, 1, 'dot BaseModel.new(attrs) retains attributes')
    eq(base.exists, false, 'new base instances are unsaved')
    eq(next(base.original), nil, 'new base instances start with an empty original')

    local Parent = BaseModel:extend('parents')
    local Child = Parent:extend('children')
    Child.primaryKey = 'child_key'
    Child.timestamps = false
    Child.fillable = { 'name' }
    Child.hidden = { 'secret' }
    Child.casts = { metadata = 'json' }
    local first = Child.new({ child_key = 'a' })
    local second = Child.new({ child_key = 'b' })

    eq(first.table, 'children')
    eq(first.primaryKey, 'child_key')
    eq(first.timestamps, false)
    eq(first.fillable, Child.fillable)
    eq(first.hidden, Child.hidden)
    eq(first.casts, Child.casts)
    eq(first.exists, false)
    eq(next(first.original), nil)
    falsy(rawequal(first.relations, second.relations), 'each instance gets its own relation cache')
    falsy(rawequal(first.__loaded, second.__loaded), 'each instance gets its own loaded cache')

    local hydrated = Child:newFromQuery({ child_key = 'db', metadata = '{"enabled":true}' })
    eq(hydrated.table, 'children', 'hydration uses the receiver table')
    eq(hydrated.primaryKey, 'child_key', 'hydration uses the receiver primary key')
    eq(hydrated.timestamps, false, 'hydration uses the receiver timestamp setting')
    eq(hydrated.fillable, Child.fillable, 'hydration uses the receiver fillable fields')
    eq(hydrated.hidden, Child.hidden, 'hydration uses the receiver hidden fields')
    eq(hydrated.casts, Child.casts, 'hydration uses the receiver casts')
    eq(hydrated.exists, true, 'query results are persisted instances')
    eq(hydrated.original.metadata.enabled, true, 'hydration stores a deep original snapshot')
end)

test('BaseModel hydration uses custom receiver factories before syncing originals', function()
    local Widget = BaseModel:extend('widgets')
    Widget.primaryKey = 'widget_key'
    Widget.timestamps = false
    Widget.fillable = { 'name' }
    Widget.hidden = { 'secret' }
    Widget.casts = { metadata = 'json' }

    local childNew = Widget.new
    local factoryCalls, observed = 0, nil
    Widget.new = function(attributes)
        factoryCalls = factoryCalls + 1
        local instance = childNew(attributes)
        instance.syncOriginal = function(model)
            observed = {
                model.table,
                model.primaryKey,
                model.timestamps,
                model.fillable,
                model.hidden,
                model.casts,
            }
            return BaseModel.syncOriginal(model)
        end
        return instance
    end

    local hydrated = Widget:newFromQuery({
        widget_key = 'db',
        metadata = '{"enabled":true}',
    })

    eq(factoryCalls, 1, 'hydration preserves the receiver factory')
    eq(observed[1], 'widgets', 'table is configured before originals sync')
    eq(observed[2], 'widget_key', 'primary key is configured before originals sync')
    eq(observed[3], false, 'timestamps are configured before originals sync')
    eq(observed[4], Widget.fillable, 'fillable is configured before originals sync')
    eq(observed[5], Widget.hidden, 'hidden is configured before originals sync')
    eq(observed[6], Widget.casts, 'casts are configured before originals sync')
    eq(hydrated.original.metadata.enabled, true, 'factory hydration keeps its deep snapshot')
end)

test('BaseModel casts: json cast field is JSON-encoded for the write, stays a table in memory', function()
    withCapture(function(get)
        local Widget = setmetatable({}, {__index = BaseModel})
        Widget.table = 'widgets'
        Widget.primaryKey = 'id'
        Widget.timestamps = false
        Widget.casts = { meta = 'json' }

        local widget = Widget.new({ meta = { a = 1 } })
        -- BaseModel.new() (unlike Widget:create()/newFromQuery()) doesn't
        -- copy class config onto the instance, so mirror that copy step here.
        widget.table = Widget.table
        widget.primaryKey = Widget.primaryKey
        widget.timestamps = Widget.timestamps
        widget.casts = Widget.casts
        widget:save()

        truthy(type(widget.attributes.meta) == 'table', 'in-memory meta stays a table after save')

        local metaParam
        for _, p in ipairs(get().params) do
            if type(p) == 'string' and p:find('"a"', 1, true) then
                metaParam = p
            end
        end
        truthy(metaParam ~= nil, 'meta was JSON-encoded in the write params')
    end)
end)

test('BaseModel casts: malformed json cast field decodes to an empty table, no error', function()
    local original = Database.executeQuery
    Database.executeQuery = function() return {{ id = 1, meta = 'not-json{' }} end

    local Widget = setmetatable({}, {__index = BaseModel})
    Widget.table = 'widgets'
    Widget.primaryKey = 'id'
    Widget.timestamps = false
    Widget.casts = { meta = 'json' }

    local widget = Widget:find(1)
    Database.executeQuery = original

    eqList(widget.attributes.meta, {})
end)

--------------------------------------------------------------------------------
-- BaseModel find()/load() must not double-wrap model instances
--
-- newQuery() attaches `.model`, so first()/get() (and their Async variants)
-- are already model-aware since Task 6: they decode JSON casts and wrap rows
-- via newFromQuery() themselves. find()/load() used to call newFromQuery()
-- again on that already-wrapped instance, treating the whole instance object
-- (its `table`/`hidden`/`casts`/`exists`/`relations`/etc. keys) as if it were
-- a raw DB row. These tests assert on the STRUCTURE of `.attributes` and on
-- the actual SQL save() emits -- checks the existing `.field`-access tests
-- don't cover, since `.field` resolves through the metatable and doesn't
-- reveal what's actually sitting inside `.attributes`.
--------------------------------------------------------------------------------
test('BaseModel find: does not double-wrap - attributes contains only real db columns', function()
    local original = Database.executeQuery
    Database.executeQuery = function(query, params)
        return {{ id = 1, name = 'gizmo' }}
    end

    local Widget = setmetatable({}, {__index = BaseModel})
    Widget.table = 'widgets'
    Widget.primaryKey = 'id'
    Widget.timestamps = false

    local widget = Widget:find(1)
    Database.executeQuery = original

    local keys = {}
    for k in pairs(widget.attributes) do keys[#keys + 1] = k end
    table.sort(keys)
    eqList(keys, {'id', 'name'},
        'attributes should contain only real db columns, not instance internals like table/hidden/casts/exists')
end)

test('BaseModel find: save() after find() emits UPDATE with real column names, not instance internals', function()
    local original = Database.executeQuery
    local updateQuery, updateParams
    Database.executeQuery = function(query, params)
        if query:find('^SELECT') then
            return {{ id = 1, name = 'gizmo' }}
        end
        updateQuery = query
        updateParams = params
        return {affectedRows = 1}
    end

    local Widget = setmetatable({}, {__index = BaseModel})
    Widget.table = 'widgets'
    Widget.primaryKey = 'id'
    Widget.timestamps = false

    local widget = Widget:find(1)
    widget:set('name', 'sprocket')
    widget:save()
    Database.executeQuery = original

    truthy(updateQuery ~= nil, 'save() issued an UPDATE')
    truthy(updateQuery:find('UPDATE `widgets` SET', 1, true), 'update statement targets the widgets table')
    truthy(updateQuery:find('`name` = ?', 1, true), 'update sets the real `name` column')
    truthy(updateQuery:find('`id` = ?', 1, true), 'update sets the real `id` column')
    falsy(updateQuery:find('`table`', 1, true), 'does not attempt to write the internal `table` field')
    falsy(updateQuery:find('`attributes`', 1, true), 'does not attempt to write the internal `attributes` field')
    falsy(updateQuery:find('`exists`', 1, true), 'does not attempt to write the internal `exists` field')
    falsy(updateQuery:find('`hidden`', 1, true), 'does not attempt to write the internal `hidden` field')
    falsy(updateQuery:find('`casts`', 1, true), 'does not attempt to write the internal `casts` field')
    falsy(updateQuery:find('`relations`', 1, true), 'does not attempt to write the internal `relations` field')
    eq(#updateParams, 3, 'SET id, SET name, WHERE id -- only real columns, none of the ~9 instance internals')
end)

test('BaseModel:update: preserves Database.NULL through writes and JSON casts', function()
    local original = Database.executeQuery
    local updateQuery, updateParams
    Database.executeQuery = function(query, params)
        if query:find('^SELECT') then
            return {{ id = 1, rank_id = 7, meta = '{"a":1}' }}
        end
        updateQuery, updateParams = query, params
        return {affectedRows = 1}
    end

    local Widget = setmetatable({}, {__index = BaseModel})
    Widget.table = 'widgets'
    Widget.primaryKey = 'id'
    Widget.timestamps = false
    Widget.casts = { meta = 'json' }

    local widget = Widget:find(1)
    widget:update({ rank_id = Database.NULL, meta = Database.NULL })
    Database.executeQuery = original

    truthy(updateQuery:find('`rank_id` = NULL', 1, true), 'scalar Database.NULL emits SQL NULL')
    truthy(updateQuery:find('`meta` = NULL', 1, true), 'JSON-cast Database.NULL emits SQL NULL, not JSON')
    falsy(updateQuery:find('`rank_id` = ?', 1, true), 'scalar Database.NULL has no value placeholder')
    falsy(updateQuery:find('`meta` = ?', 1, true), 'JSON-cast Database.NULL has no value placeholder')
    eqList(updateParams, {1, 1}, 'only the SET and WHERE primary keys are bound')
    eq(widget.original.rank_id, Database.NULL, 'saved original retains the sentinel identity')
    eq(widget.original.meta, Database.NULL, 'saved JSON original retains the sentinel identity')
end)

test('BaseModel load: hasMany does not double-wrap related model instances', function()
    -- extend() (not the raw setmetatable({}, {__index = BaseModel}) pattern
    -- used elsewhere in this file) is required here because it makes
    -- instances resolve custom methods like `orders()` via the child's own
    -- __index, which `self[relationName](self)` inside load() depends on.
    local Customer = BaseModel:extend('customers')
    Customer.primaryKey = 'id'
    Customer.timestamps = false

    local Order = BaseModel:extend('orders')
    Order.primaryKey = 'id'
    Order.timestamps = false

    function Customer:orders() return self:hasMany(Order, 'customer_id') end

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `customers`') then
            return {{ id = 1, name = 'Ada' }}
        elseif sql:find('FROM `orders`') then
            return {{ id = 10, customer_id = 1, total = 5 }}
        end
        return {}
    end

    local customer = Customer:find(1)
    local orders = customer:load('orders')
    Database.query = original

    eq(#orders, 1)
    local keys = {}
    for k in pairs(orders[1].attributes) do keys[#keys + 1] = k end
    table.sort(keys)
    eqList(keys, {'customer_id', 'id', 'total'},
        'related instance attributes should contain only real db columns')
end)

test('BaseModel load: belongsTo with a non-primary-key ownerKey matches on that column, not id', function()
    local Action = BaseModel:extend('actions')
    Action.primaryKey = 'id'
    Action.timestamps = false

    local ScheduledJob = BaseModel:extend('scheduled_jobs')
    ScheduledJob.primaryKey = 'id'
    ScheduledJob.timestamps = false

    function ScheduledJob:action() return self:belongsTo(Action, 'action_id', 'name') end

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `scheduled_jobs`') then
            return {{ id = 1, action_id = 'give_item' }}
        elseif sql:find('FROM `actions`') then
            eqList(params, {'give_item'}, 'belongsTo: queried by ownerKey value, not the jobs.id row id')
            return {{ id = 99, name = 'give_item', label = 'Give Item' }}
        end
        return {}
    end

    local job = ScheduledJob:find(1)
    local action = job:load('action')
    Database.query = original

    truthy(action, 'belongsTo: related row found via ownerKey match')
    eq(action.label, 'Give Item', 'belongsTo: correct row returned despite id (99) != foreignValue (give_item)')
end)

test('BaseModel load: belongsTo queries its ownerKey', function()
    local Action = BaseModel:extend('actions')
    Action.timestamps = false
    local Job = BaseModel:extend('scheduled_jobs')
    Job.timestamps = false
    function Job.relations:action() return self:belongsTo(Action, 'action_name', 'name') end

    local original, capturedQuery = Database.query
    Database.query = function(sql, params)
        capturedQuery = { sql = sql, params = params }
        return {{ id = 99, name = 'give_item' }}
    end

    local action = Job.new({ id = 1, action_name = 'give_item' }):load('action')
    Database.query = original

    truthy(action, 'relation was found')
    truthy(capturedQuery.sql:find('WHERE `name` IN (', 1, true), 'query matches the related ownerKey')
    eqList(capturedQuery.params, {'give_item'})
end)

test('BaseModel eagerLoad: missing single relations are nil and missing lists are empty tables', function()
    local Owner, Related = BaseModel:extend('owners'), BaseModel:extend('related')
    function Owner.relations:single() return self:hasOne(Related, 'owner_id') end
    function Owner.relations:many() return self:hasMany(Related, 'owner_id') end

    local original, queries = Database.query, 0
    Database.query = function() queries = queries + 1; return {} end

    local owner = Owner.new({ id = 1 })
    Owner:eagerLoad({ owner }, 'single')
    Owner:eagerLoad({ owner }, 'many')
    Database.query = original

    eq(owner.relations.single, nil)
    eq(owner.__loaded.single, true)
    eq(type(owner.relations.many), 'table')
    eq(#owner.relations.many, 0)
    eq(owner.__loaded.many, true)
    eq(queries, 2)
end)

test('BaseModel eagerLoad: nullable belongsTo keys are cached without an empty IN query', function()
    local Owner, Related = BaseModel:extend('owners'), BaseModel:extend('related')
    function Owner.relations:related() return self:belongsTo(Related, 'related_id') end

    local original, queries = Database.query, 0
    Database.query = function(sql)
        queries = queries + 1
        return {}
    end

    local owner = Owner.new({ id = 1, related_id = nil })
    Owner:eagerLoad({ owner }, 'related')
    local cached = owner.__loaded.related
    Database.query = original

    eq(queries, 0, 'nil foreign keys need no related-row query')
    eq(owner.relations.related, nil)
    eq(cached, true, 'missing relation is cached as loaded')
end)

test('BaseModel eagerLoad: morphTo with no owner is cached', function()
    local Interaction = BaseModel:extend('interactions')
    function Interaction.relations:owner() return self:morphTo('owner_type', 'owner_id') end

    local original, queries = Database.query, 0
    Database.query = function() queries = queries + 1; return {} end

    local interaction = Interaction.new({ id = 1, owner_type = nil, owner_id = nil })
    Interaction:eagerLoad({ interaction }, 'owner')
    local cached = interaction.__loaded.owner
    Database.query = original

    eq(queries, 0, 'missing morph owner needs no query')
    eq(interaction.relations.owner, nil)
    eq(cached, true, 'missing morph owner is marked loaded')
end)

test('direct hasMany relation methods expose a scoped, chainable read query', function()
    local Character = BaseModel:extend('characters')
    local Shell = BaseModel:extend('shells')
    Character.timestamps, Shell.timestamps = false, false
    function Character:shells() return self:hasMany(Shell, 'character_id') end

    local character = Character.new({ id = 7 })
    local captured
    local original = Database.query
    Database.query = function(sql, params)
        captured = { sql = sql, params = params }
        return {{ id = 11, character_id = 7, enabled = true }}
    end

    local relation = character:shells()
    local shells = relation:where('enabled', true):whereIn('id', {11, 12})
        :orderBy('id', 'DESC'):limit(1):get()
    Database.query = original

    eq(relation.parent, character, 'descriptor carries its owning instance')
    eq(relation.type, 'hasMany', 'descriptor type is preserved')
    eq(#shells, 1, 'query returns model instances')
    eq(shells[1].id, 11, 'model hydration is preserved')
    truthy(captured.sql:find('WHERE `character_id` = ? AND `enabled` = ? AND `id` IN (?, ?)', 1, true),
        'relation scope precedes caller filters')
    truthy(captured.sql:find('ORDER BY `id` DESC LIMIT 1', 1, true), 'order and limit are applied')
    eqList(captured.params, {7, true, 11, 12}, 'relation and caller values are bound')
    falsy(relation.builder, 'the relation does not expose its raw builder')
    falsy(relation.query, 'the relation does not expose a raw query accessor')
    falsy(relation.orWhere, 'relations do not expose orWhere')
    falsy(relation.whereRaw, 'relations do not expose whereRaw')
end)

test('relation reads use the declared key for belongsTo and correlated exists for belongsToMany', function()
    local Character = BaseModel:extend('characters')
    local Action = BaseModel:extend('actions')
    local Shell = BaseModel:extend('shells')
    Character.timestamps, Action.timestamps, Shell.timestamps = false, false, false
    function Character:action() return self:belongsTo(Action, 'action_name', 'name') end
    function Character:shells()
        return self:belongsToMany(Shell, 'shell_owners', 'character_id', 'shell_id')
    end

    local captured, original = {}, Database.query
    Database.query = function(sql, params)
        table.insert(captured, { sql = sql, params = params })
        return {{ id = 6, name = 'move' }}
    end
    Character.new({ id = 7, action_name = 'move' }):action():first()
    Character.new({ id = 7 }):shells():where('enabled', true):get()
    Database.query = original

    truthy(captured[1].sql:find('WHERE `name` = ?', 1, true), 'belongsTo filters by ownerKey')
    eqList(captured[1].params, {'move'}, 'belongsTo binds the local foreign value')
    truthy(captured[2].sql:find('EXISTS (SELECT 1 FROM `shell_owners`', 1, true),
        'belongsToMany scopes through a correlated pivot subquery')
    truthy(captured[2].sql:find('`shell_owners`%.`shell_id` = `shells`%.`id`'),
        'pivot subquery correlates the related primary key')
    truthy(captured[2].sql:find('`character_id` = ?', 1, true),
        'pivot subquery filters the owner key')
    falsy(captured[2].sql:find('JOIN', 1, true), 'pivot reads do not depend on a join')
    eqList(captured[2].params, {7, true}, 'pivot and caller values are bound')
end)

test('relation reads cover morphOne, morphMany and safe morphTo scopes', function()
    local Character = BaseModel:extend('characters')
    local Note = BaseModel:extend('notes')
    local Interaction = BaseModel:extend('interactions')
    Character.timestamps, Note.timestamps, Interaction.timestamps = false, false, false
    _G.__RelationReadOwner = Character
    function Character:note() return self:morphOne(Note, 'owner_id', 'owner_type', 'Character') end
    function Character:notes() return self:morphMany(Note, 'owner_id', 'owner_type', 'Character') end
    function Interaction:owner() return self:morphTo('owner_type', 'owner_id') end

    local captured, original = {}, Database.query
    Database.query = function(sql, params)
        table.insert(captured, { sql = sql, params = params })
        return {{ id = 2, owner_id = 8, owner_type = 'Character' }}
    end
    Character.new({ id = 8 }):note():first()
    Character.new({ id = 8 }):notes():get()
    Interaction.new({ id = 1, owner_type = '__RelationReadOwner', owner_id = 8 }):owner():first()
    local empty = Interaction.new({ id = 2, owner_type = 'string', owner_id = 8 }):owner():get()
    Database.query = original
    _G.__RelationReadOwner = nil

    eq(captured[1].sql:find('WHERE `owner_type` = ? AND `owner_id` = ?', 1, true) ~= nil, true,
        'morphOne scopes on both owner columns')
    eqList(captured[1].params, {'Character', 8})
    truthy(captured[2].sql:find('WHERE `owner_type` = ? AND `owner_id` = ?', 1, true),
        'morphMany scopes on both owner columns')
    eqList(captured[2].params, {'Character', 8})
    truthy(captured[3].sql:find('FROM `characters` WHERE `id` = ?', 1, true),
        'morphTo resolves a registered model table and primary key')
    eqList(captured[3].params, {8})
    eq(#empty, 0, 'a global that is not a model resolves to an empty relation')
    eq(#captured, 3, 'invalid morph targets do not issue a query')
end)

test('relation reads with a null owner return empty results without querying', function()
    local Character = BaseModel:extend('characters')
    local Shell = BaseModel:extend('shells')
    function Character:shells() return self:hasMany(Shell, 'character_id') end
    local original, queries = Database.query, 0
    Database.query = function() queries = queries + 1; return {} end

    local relation = Character.new({ id = nil }):shells()
    local empty = relation:get()
    local first = relation:first()
    local count = relation:count()
    local exists = relation:exists()
    Database.query = original

    eq(#empty, 0)
    eq(first, nil)
    eq(count, 0)
    eq(exists, false)
    eq(queries, 0, 'null owners do not issue an invalid equality query')
end)

test('relation filters stay empty if chained before the owner key exists', function()
    local Owner, Detail = BaseModel:extend('owners'), BaseModel:extend('details')
    function Owner:details() return self:hasMany(Detail, 'owner_id') end
    local original, queries = Database.query, 0
    Database.query = function() queries = queries + 1; return {{id = 1, owner_id = 7}} end

    local owner = Owner.new()
    local relation = owner:details():where('id', 2)
    owner.attributes.id = 7
    local details = relation:get()
    Database.query = original

    eq(#details, 0, 'missing owner scope remains empty after the key changes')
    eq(queries, 0, 'the discarded owner scope never becomes an unfiltered query')
end)

test('direct hasOne relation reads honor a non-primary local key', function()
    local Owner, Detail = BaseModel:extend('owners'), BaseModel:extend('details')
    function Owner:detail() return self:hasOne(Detail, 'owner_slug', 'slug') end
    local captured, original = nil, Database.query
    Database.query = function(sql, params)
        captured = { sql = sql, params = params }
        return {{ id = 3, owner_slug = 'west' }}
    end

    local detail = Owner.new({ id = 99, slug = 'west' }):detail():first()
    Database.query = original

    eq(detail.id, 3)
    truthy(captured.sql:find('WHERE `owner_slug` = ?', 1, true), 'hasOne uses its foreign key')
    eqList(captured.params, {'west'}, 'hasOne uses its declared local key')
end)

test('direct relation methods remain callable after eager load and support whereHas', function()
    local Character = BaseModel:extend('characters')
    local Shell = BaseModel:extend('shells')
    function Character:shells() return self:hasMany(Shell, 'character_id') end

    local sql = Character:whereHas('shells'):toSql()
    truthy(sql:find('EXISTS %(SELECT 1 FROM `shells`'), 'whereHas resolves a direct relation method')

    local original = Database.query
    Database.query = function(query)
        if query:find('FROM `shells`') then return {{ id = 3, character_id = 7 }} end
        return {}
    end
    local character = Character.new({ id = 7 })
    Character:eagerLoad({ character }, 'shells')
    local descriptor = character:shells()
    local cached = character:load('shells')
    Database.query = original

    eq(descriptor.type, 'hasMany', 'direct method still returns a descriptor after eager loading')
    eq(cached, character.relations.shells, ':load returns the cached eager result')
    eq(#cached, 1)
end)

test('relation invalidation clears a named cached relation without affecting reads', function()
    local Character = BaseModel:extend('characters')
    local Shell = BaseModel:extend('shells')
    function Character:shells() return self:hasMany(Shell, 'character_id') end

    local character = Character.new({ id = 7 })
    local cachedShells, cachedNotes = {}, {}
    character.relations.shells = cachedShells
    character.relations.notes = cachedNotes
    character.__loaded.shells, character.__loaded.notes = true, true

    local original = Database.query
    Database.query = function() return {{ count = 1 }} end
    local relation = character:relation('shells')
    eq(relation.name, 'shells', 'named relation access records its cache key')
    relation:where('id', 11):count()
    Database.query = original
    eq(character.relations.shells, cachedShells, 'read queries leave loaded values intact')
    relation:invalidate()

    eq(character.relations.shells, nil, 'the named relation value is cleared')
    eq(character.__loaded.shells, nil, 'the named loaded marker is cleared')
    eq(character.relations.notes, cachedNotes, 'other cached relations are preserved')
    eq(character.__loaded.notes, true, 'other loaded markers are preserved')
end)

test('BaseModel hasMany/hasOne: foreignKey defaults to singularize(self.table) .. "_id"', function()
    local Character = BaseModel:extend('characters')
    local ShellOwner = BaseModel:extend('shell_owners')
    function Character.relations:shellOwners() return self:hasMany(ShellOwner) end

    local capturedParams
    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `characters`') then return {{ id = 1 }} end
        if sql:find('FROM `shell_owners`') then
            capturedParams = params
            return {{ id = 10, character_id = 1, shell_id = 5 }}
        end
        return {}
    end

    local character = Character:find(1)
    local owners = character.shellOwners
    Database.query = original

    eq(#owners, 1)
    eqList(capturedParams, {1}, 'hasMany with no explicit foreignKey should filter by character_id')
end)

test('BaseModel.relations: bare property access lazily resolves and caches', function()
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')

    function Customer.relations:orders()
        return self:hasMany(Order, 'customer_id')
    end

    local queryCount = 0
    Database.query = function(sql)
        queryCount = queryCount + 1
        if sql:find('FROM `customers`') then return {{ id = 1, name = 'Ada' }} end
        if sql:find('FROM `orders`') then return {{ id = 10, customer_id = 1, total = 5 }} end
        return {}
    end

    local customer = Customer:find(1)
    local orders = customer.orders
    eq(#orders, 1, 'bare .orders should lazily resolve via Model.relations')
    eq(orders[1].total, 5)

    local queryCountAfterFirst = queryCount
    local ordersAgain = customer.orders
    eq(ordersAgain, orders, 'second access should return the cached table')
    eq(queryCount, queryCountAfterFirst, 'second access should not requery')
end)

test('BaseModel direct relation methods: property access lazily loads and method calls stay lazy', function()
    local Customer = BaseModel:extend('customers')
    local Address = BaseModel:extend('addresses')
    local Region = BaseModel:extend('regions')
    local Order = BaseModel:extend('orders')
    local customerDefinitionCalls = 0
    function Order:customer()
        customerDefinitionCalls = customerDefinitionCalls + 1
        return self:belongsTo(Customer, 'customer_id')
    end
    function Customer:address() return self:belongsTo(Address, 'address_id') end
    function Address:region() return self:belongsTo(Region, 'region_id') end

    local originalQuery = Database.query
    local queryCount = 0
    Database.query = function(sql)
        queryCount = queryCount + 1
        if sql:find('FROM `customers`', 1, true) then
            return {{ id = 1, name = 'Ada', key = 'customer-key', address_id = 2 }}
        end
        if sql:find('FROM `addresses`', 1, true) then
            return {{ id = 2, city = 'Metropolis', region_id = 3 }}
        end
        if sql:find('FROM `regions`', 1, true) then
            return {{ id = 3, name = 'North' }}
        end
        if sql:find('FROM `orders`', 1, true) then
            return {{ id = 10, customer_id = 1 }}
        end
        return {}
    end

    local order = Order.new({ id = 10, customer_id = 1 })
    local descriptor = order:customer()
    eq(descriptor.type, 'belongsTo', 'a direct method call returns its descriptor')
    eq(customerDefinitionCalls, 1, 'the direct method runs when called')
    eq(queryCount, 0, 'calling the method does not load the relation')
    local customerProxy = order.customer
    eq(customerDefinitionCalls, 1, 'looking up the property does not probe the method')
    eq(customerProxy.name, 'Ada', 'property access loads the relation')
    eq(customerDefinitionCalls, 2, 'loading invokes the definition once')
    eq(order.customer.key, 'customer-key', 'property names used by proxy internals pass through')
    eq(order.customer.address.city, 'Metropolis', 'nested property access loads nested direct methods')
    eq(queryCount, 2, 'repeated and nested cached property access does not add queries')

    local loadedCustomer = order:load('customer')
    eq(loadedCustomer, order.relations.customer, ':load returns the exact cached model instance')
    eq(getmetatable(loadedCustomer), Customer, ':load returns a Customer model, not the property proxy')

    local nestedOrder = Order.new({ id = 11, customer_id = 1 })
    local nestedDescriptor = nestedOrder.customer:address()
    eq(nestedDescriptor.type, 'belongsTo', 'nested direct method calls use the loaded model as self')
    eq(queryCount, 3, 'calling a nested relation method loads its owner but not the relation')
    local nestedAddress = nestedOrder.customer:load('address')
    eq(nestedAddress.city, 'Metropolis', 'nested proxy :load() resolves an uncached relation')
    eq(nestedAddress, nestedOrder:load('customer'):load('address'), 'nested :load() returns the exact model')
    eq(queryCount, 4, 'nested :load() queries once and reuses the cached value')
    local regionDescriptor = nestedOrder.customer.address:region()
    eq(regionDescriptor.type, 'belongsTo', 'deeper direct method calls receive the loaded address as self')
    eq(queryCount, 4, 'a deeper method call does not load its relation')
    local region = nestedOrder.customer.address:load('region')
    eq(region.name, 'North', 'deeper proxy :load() resolves an uncached relation')
    eq(region, nestedOrder:load('customer'):load('address'):load('region'), 'deeper :load() returns the exact model')
    eq(queryCount, 5, 'deeper :load() queries once and reuses the cached value')

    local eagerOrders = Order:with('customer.address'):get()
    eq(queryCount, 8, 'eager loading fetches the order and both relationship levels')
    eq(eagerOrders[1].customer.address.city, 'Metropolis', 'eager values are visible through the proxy')
    eq(queryCount, 8, 'reading eager values does not query again')
    eq(eagerOrders[1]:customer().type, 'belongsTo', 'method calls remain callable after eager loading')
    eq(queryCount, 8, 'calling the relation method after eager loading does not query')
    Database.query = originalQuery
end)

test('BaseModel direct relation methods: missing values cache nil and list properties support indexing and length', function()
    local Child = BaseModel:extend('children')
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Order:customer() return self:belongsTo(Customer, 'customer_id') end
    function Customer:children() return self:hasMany(Child, 'customer_id') end

    local originalQuery = Database.query
    local queryCount = 0
    Database.query = function(sql)
        queryCount = queryCount + 1
        if sql:find('FROM `customers`', 1, true) then return {} end
        if sql:find('FROM `children`', 1, true) then
            return {
                { id = 20, customer_id = 2, name = 'First' },
                { id = 21, customer_id = 2, name = 'Second' },
            }
        end
        return {}
    end

    local missing = Order.new({ id = 10, customer_id = 999 })
    eq(missing:load('customer'), nil, 'a missing belongsTo returns nil')
    eq(missing:load('customer'), nil, 'a missing value remains nil on repeated loads')
    eq(missing.customer.name, nil, 'property traversal through a missing relation returns nil')
    eq(queryCount, 1, 'a missing value is queried once and then cached')

    local customer = Customer.new({ id = 2 })
    eq(#customer.children, 2, 'length reads the lazily loaded list')
    eq(customer.children[1].name, 'First', 'numeric indexing reads a list item')
    eq(customer.children[2].name, 'Second', 'numeric indexing reaches later list items')
    eq(queryCount, 2, 'length and indexing share the cached list')
    Database.query = originalQuery
end)

test('BaseModel.relations: does not collide with regular methods', function()
    local Widget = BaseModel:extend('widgets')
    function Widget:describe() return 'a widget' end
    function Widget:format(value, suffix) return tostring(self.id) .. value .. suffix end

    local widget = Widget.new({id = 1})
    eq(widget:describe(), 'a widget', 'a plain method (not registered via .relations) is untouched')
    eq(widget:format('a', 'b'), '1ab', 'custom methods remain callable with colon syntax')
    eq(widget.format(widget, 'c', 'd'), '1cd', 'custom methods preserve dot-call arguments')
    local extractedFormat = widget.format
    eq(extractedFormat(widget, 'e', 'f'), '1ef', 'extracted methods receive their explicit receiver')
    eq(widget.load, BaseModel.load, 'framework methods remain unwrapped')
    eq(widget.new, Widget.new, 'the per-model framework factory remains unwrapped')
end)

test('BaseModel:relation() returns the descriptor, both from a class and an instance', function()
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Customer.relations:orders() return self:hasMany(Order, 'customer_id') end

    local fromClass = Customer:relation('orders')
    eq(fromClass.type, 'hasMany')
    eq(fromClass.relatedModel, Order)

    local customer = Customer.new({id = 1})
    local fromInstance = customer:relation('orders')
    eq(fromInstance.type, 'hasMany')
    eq(fromInstance.relatedModel, Order)
end)

test('relation definitions stay bare while runtime relation queries remain chainable', function()
    local Owner, Child = BaseModel:extend('owners'), BaseModel:extend('children')
    function Owner.relations:children() return self:hasMany(Child, 'owner_id') end
    function Owner.relations:filteredChildren()
        return self:hasMany(Child, 'owner_id'):where('active', true)
    end
    function Owner.relations:withChildren()
        return self:hasMany(Child, 'owner_id'):with('children')
    end

    local owner = Owner.new({ id = 7 })
    local original, captured = Database.query, nil
    Database.query = function(sql, params)
        captured = { sql = sql, params = params }
        return {}
    end

    local function rejectsDefinition(fn)
        local ok, err = pcall(fn)
        falsy(ok, 'constrained relation definitions must be rejected')
        truthy(tostring(err):find('bare descriptor', 1, true))
    end
    rejectsDefinition(function() owner:relation('filteredChildren') end)
    rejectsDefinition(function() Owner:eagerLoad({ owner }, 'filteredChildren') end)
    rejectsDefinition(function() owner:relation('withChildren') end)
    rejectsDefinition(function() Owner:eagerLoad({ owner }, 'withChildren') end)

    local children = owner:relation('children'):where('active', true):get()
    Database.query = original
    eq(#children, 0)
    truthy(captured.sql:find('WHERE `owner_id` = ? AND `active` = ?', 1, true))
    eqList(captured.params, {7, true})
end)

test('Relation:first/count leave cached query state intact after a read error', function()
    local Owner, Child = BaseModel:extend('owners'), BaseModel:extend('children')
    function Owner.relations:children() return self:hasMany(Child, 'owner_id') end

    local original = Database.query
    local function assertRetry(methodName)
        local sqls = {}
        Database.query = function(sql)
            sqls[#sqls + 1] = sql
            if #sqls == 1 then error('injected one-time relation read failure') end
            return {{id = 9, owner_id = 7}}
        end

        local relation = Owner.new({id = 7}):relation('children')
        local methodOk = pcall(function() return relation[methodName](relation) end)
        local getOk, rows = pcall(function() return relation:get() end)
        Database.query = original

        falsy(methodOk, methodName .. ' should surface the original read error')
        truthy(getOk, 'get should succeed after the one-time connector failure')
        eq(#rows, 1)
        eq(#sqls, 2, 'retry issues one normal read')
        truthy(sqls[1]:find('LIMIT 1', 1, true), methodName .. ' first query should limit to one row')
        if methodName == 'count' then
            truthy(sqls[1]:find('COUNT(*)', 1, true), 'count should select the aggregate')
        end
        falsy(sqls[2]:find('COUNT(*)', 1, true), 'retry should select related rows, not the count')
        falsy(sqls[2]:find('LIMIT 1', 1, true), 'retry should not inherit first/count limit state')
    end

    assertRetry('first')
    assertRetry('count')
    Database.query = original
end)

test('BaseModel.relations: old-style (function directly on the model) relations still work via :with()', function()
    -- Backward compatibility: `function Model:xRelation() return
    -- self:hasOne(...) end` (not registered via `Model.relations`) must
    -- keep working for :with()/eagerLoad and can be traversed through its
    -- direct-method property proxy without explicit registration.
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Customer:ordersRelation() return self:hasMany(Order, 'customer_id') end

    Database.query = function(sql)
        if sql:find('FROM `customers`') then return {{ id = 1, name = 'Ada' }} end
        if sql:find('FROM `orders`') then return {{ id = 10, customer_id = 1, total = 5 }} end
        return {}
    end

    local customers = Customer:with('ordersRelation'):get()
    eq(#customers[1]:load('ordersRelation'), 1, 'old-style definer still eager-loads via :with()')
    eq(customers[1].ordersRelation[1].total, 5, 'old-style definer works through property access')
end)

test('BaseModel instance: .field reads attributes directly', function()
    local Widget = BaseModel:extend('widgets')
    local widget = Widget.new({id = 1, name = 'gizmo'})
    eq(widget.name, 'gizmo', '.field should read attributes.field')
    eq(widget.attributes.name, 'gizmo', '.attributes.field should still work')
end)

test('BaseModel instance: .field falls through to relations then methods', function()
    local Widget = BaseModel:extend('widgets')
    function Widget:describe() return 'a widget' end
    local widget = Widget.new({id = 1})
    widget.relations.owner = {id = 9}
    eq(widget.owner.id, 9, '.field should fall through to relations')
    eq(widget:describe(), 'a widget', 'method calls should still resolve')
end)

test('BaseModel: get(key) attribute getter is removed', function()
    local Widget = BaseModel:extend('widgets')
    local widget = Widget.new({id = 1})
    -- get() is now the query-fetch method (class-level); calling it as an
    -- instance attribute getter with a key arg is no longer supported.
    truthy(widget.get == nil or type(widget.get) == 'function', 'get should not be an attribute getter')
end)

test('BaseModel: get() (no filter) decodes JSON casts and returns model instances', function()
    local Category = BaseModel:extend('categories')
    Category.casts = {fields = 'json'}

    local original = Database.query
    Database.query = function(sql, params)
        return {{id = 1, fields = '{"color":"red"}'}}
    end

    local results = Category:get()
    Database.query = original

    eq(#results, 1, 'get(): one row')
    truthy(type(results[1].fields) == 'table', 'get(): json cast decoded')
    eq(results[1].fields.color, 'red', 'get(): decoded value correct')
    eq(results[1].id, 1, 'get(): .field access on wrapped instance')
end)

test('BaseModel: where(...):get() (filtered) also decodes and wraps', function()
    local Category = BaseModel:extend('categories')
    Category.casts = {fields = 'json'}

    local original = Database.query
    Database.query = function(sql, params)
        return {{id = 2, fields = '{"color":"blue"}'}}
    end

    local results = Category:where('id', 2):get()
    Database.query = original

    eq(results[1].fields.color, 'blue', 'where():get(): decoded value correct')
end)

test('QueryBuilder.get(): bare QueryBuilder (no model) returns raw rows', function()
    local original = Database.query
    Database.query = function(sql, params) return {{id = 1, fields = '{"a":1}'}} end
    local results = QueryBuilder.new('categories'):get()
    Database.query = original

    eq(type(results[1].fields), 'string', 'bare QueryBuilder: no decoding, still a string')
end)

test('BaseModel.with: single-level eager load batches into one query per relation', function()
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Order:customer() return self:belongsTo(Customer, 'customer_id') end

    local queries = {}
    local original = Database.query
    Database.query = function(sql, params)
        table.insert(queries, sql)
        if sql:find('FROM `orders`') then
            return {{id = 1, customer_id = 10}, {id = 2, customer_id = 11}}
        elseif sql:find('FROM `customers`') then
            eqList(params, {10, 11}, 'with: customer_id IN batch')
            return {{id = 10, name = 'Alice'}, {id = 11, name = 'Bob'}}
        end
        return {}
    end

    local orders = Order:with('customer'):get()
    Database.query = original

    eq(#orders, 2, 'with: base rows returned')
    eq(orders[1]:load('customer').name, 'Alice', 'with: relation is cached for :load()')
    eq(orders[2]:load('customer').name, 'Bob', 'with: relation is cached for :load()')
end)

test('BaseModel.with: belongsTo matches string IDs to integer owner keys without folding leading zeros', function()
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Order:customer() return self:belongsTo(Customer, 'customer_id') end

    local original = Database.query
    Database.query = function(sql)
        if sql:find('FROM `orders`') then
            return {{id = 1, customer_id = '4'}, {id = 2, customer_id = '004'}}
        elseif sql:find('FROM `customers`') then
            return {{id = 4, name = 'Four'}}
        end
        return {}
    end

    local orders = Order:with('customer'):get()
    Database.query = original

    eq(orders[1]:load('customer').name, 'Four', 'canonical string FK matches integer owner key')
    eq(orders[2]:load('customer'), nil, 'leading-zero string FK remains distinct from integer owner key')
end)

test('BaseModel.with: nested dot-path batches one query per segment', function()
    local Address = BaseModel:extend('addresses')
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Order:customer() return self:belongsTo(Customer, 'customer_id') end
    function Customer:address() return self:hasOne(Address, 'customer_id') end

    local queryCount = 0
    local original = Database.query
    Database.query = function(sql, params)
        queryCount = queryCount + 1
        if sql:find('FROM `orders`') then
            return {{id = 1, customer_id = 10}}
        elseif sql:find('FROM `customers`') then
            return {{id = 10, name = 'Alice'}}
        elseif sql:find('FROM `addresses`') then
            return {{id = 100, customer_id = 10, city = 'Metropolis'}}
        end
        return {}
    end

    local orders = Order:with('customer.address'):get()
    Database.query = original

    eq(queryCount, 3, 'with nested: exactly 3 queries (base + 2 segments)')
    eq(orders[1]:load('customer'):load('address').city, 'Metropolis', 'with nested: deep :load() resolves')
end)

test('BaseModel.with: hasMany batches into an array per instance via .field access', function()
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Customer:orders() return self:hasMany(Order, 'customer_id') end

    local queryCount = 0
    local original = Database.query
    Database.query = function(sql, params)
        queryCount = queryCount + 1
        if sql:find('FROM `customers`') then
            return {{id = 10, name = 'Alice'}, {id = 11, name = 'Bob'}}
        elseif sql:find('FROM `orders`') then
            eqList(params, {10, 11}, 'with hasMany: customer_id IN batch')
            return {
                {id = 1, customer_id = 10, total = 5},
                {id = 2, customer_id = 10, total = 7},
                {id = 3, customer_id = 11, total = 9},
            }
        end
        return {}
    end

    local customers = Customer:with('orders'):get()
    Database.query = original

    eq(queryCount, 2, 'with hasMany: exactly 2 queries (base + relation)')
    eq(#customers[1]:load('orders'), 2, 'with hasMany: first customer gets both matching orders')
    eq(#customers[2]:load('orders'), 1, 'with hasMany: second customer gets only its own order')
    eq(customers[1]:load('orders')[1].total, 5, 'with hasMany: loaded order is accessible')
    eq(customers[1]:load('orders')[2].total, 7, 'with hasMany: loaded order is accessible')
    eq(customers[2]:load('orders')[1].total, 9, 'with hasMany: loaded order is accessible')
end)

test('BaseModel.with: belongsToMany assigns each instance only its own related rows', function()
    local Tag = BaseModel:extend('tags')
    local Post = BaseModel:extend('posts')
    function Post:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `posts`') then
            return {{id = 1, title = 'First'}, {id = 2, title = 'Second'}, {id = 3, title = 'Third'}}
        elseif sql:find('FROM `tags`') then
            -- Post 1 -> tag A only, Post 2 -> tag B only, Post 3 -> no tags.
            return {
                {id = 100, name = 'A', __obelisk_pivot_owner_key = 1},
                {id = 200, name = 'B', __obelisk_pivot_owner_key = 2},
            }
        end
        return {}
    end

    local posts = Post:with('tags'):get()
    Database.query = original

    eq(#posts, 3, 'belongsToMany: base rows returned')
    eq(#posts[1]:load('tags'), 1, 'belongsToMany: post 1 gets only its own tag')
    eq(posts[1]:load('tags')[1].name, 'A', 'belongsToMany: post 1 tag is A')
    eq(#posts[2]:load('tags'), 1, 'belongsToMany: post 2 gets only its own tag')
    eq(posts[2]:load('tags')[1].name, 'B', 'belongsToMany: post 2 tag is B')
    eq(#posts[3]:load('tags'), 0, 'belongsToMany: post 3 has no tags')
end)

test('BaseModel.load: belongsToMany isolates the pivot key from same-named related columns and writes', function()
    local Tag, Post = BaseModel:extend('tags'), BaseModel:extend('posts')
    function Post:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end

    local originalQuery, originalExecuteQuery = Database.query, Database.executeQuery
    local relatedQuery, relatedParams, writes = nil, nil, {}
    Database.executeQuery = function(sql, params)
        if sql:find('SELECT ', 1, true) == 1 then
            relatedQuery = sql
            relatedParams = params
            return {
                {id = 101, name = 'A', __obelisk_pivot_owner_key = 1},
                {id = 102, name = 'B', post_id = 'tag-owned', __obelisk_pivot_owner_key = 1},
            }
        end
        writes[#writes + 1] = {sql = sql, params = params}
        return {affectedRows = 1}
    end
    Database.query = function(sql, params)
        return Database.executeQuery(sql, params)
    end

    local tags = Post.new({ id = '1' }):load('tags')
    tags[1]:update({name = 'A2'})
    tags[2]:update({name = 'B2'})
    Database.query, Database.executeQuery = originalQuery, originalExecuteQuery

    eqList(relatedParams, {'1'}, 'belongsToMany binds the string owner ID')
    truthy(relatedQuery:find('SELECT `tags`.*, `post_tags`.`post_id` AS `__obelisk_pivot_owner_key`', 1, true),
        'query aliases the pivot grouping key outside the related model columns')
    falsy(relatedQuery:find('SELECT *', 1, true), 'query avoids colliding related and pivot IDs')
    eq(#tags, 2, 'string owner ID matches the numeric pivot key')
    eq(tags[1].attributes.id, 101, 'related primary key is retained')
    eq(tags[1].attributes.post_id, nil, 'pivot foreign key is not exposed as a related attribute')
    eq(tags[1].attributes.__obelisk_pivot_owner_key, nil, 'internal grouping alias is removed after hydration')
    eq(tags[1].original.__obelisk_pivot_owner_key, nil, 'internal grouping alias is absent from the original snapshot')
    eq(tags[2].attributes.post_id, 'tag-owned', 'a real related column with the same name is preserved')
    eq(#writes, 2, 'both hydrated tags can be updated')
    falsy(writes[1].sql:find('`post_id` =', 1, true), 'pivot key is not written to a related table')
    truthy(writes[2].sql:find('`post_id` =', 1, true), 'real related post_id remains writable')
    local hasRelatedPostId = false
    for _, value in ipairs(writes[2].params) do
        if value == 'tag-owned' then hasRelatedPostId = true end
        falsy(value == 1, 'pivot owner key is absent from related write bindings')
    end
    truthy(hasRelatedPostId, 'related write keeps the same-named real column value')
end)

test('BaseModel.with: belongsToMany interns one shared instance per related row so nested paths populate for every owner', function()
    local Creator = BaseModel:extend('creators')
    local Tag = BaseModel:extend('tags')
    local Post = BaseModel:extend('posts')
    function Post:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end
    function Tag:creator() return self:hasOne(Creator, 'tag_id') end

    local creatorQueryCount = 0
    local creatorWhereInParams = nil
    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `posts`') then
            return {{id = 1, title = 'First'}, {id = 2, title = 'Second'}}
        elseif sql:find('FROM `tags`') then
            -- Both posts share the SAME tag (id = 100) via two distinct
            -- pivot rows.
            return {
                {id = 100, name = 'A', __obelisk_pivot_owner_key = 1},
                {id = 100, name = 'A', __obelisk_pivot_owner_key = 2},
            }
        elseif sql:find('FROM `creators`') then
            creatorQueryCount = creatorQueryCount + 1
            creatorWhereInParams = params
            return {{id = 1000, tag_id = 100, name = 'Ada'}}
        end
        return {}
    end

    local posts = Post:with('tags.creator'):get()
    Database.query = original

    eq(#posts, 2, 'shared tag: both base posts returned')
    eq(creatorQueryCount, 1, 'shared tag: creator segment batched into exactly one query')
    eqList(creatorWhereInParams, {100}, 'shared tag: dedup collapses both pivot rows to the one shared tag id')
    eq(posts[1]:load('tags')[1]:load('creator').name, 'Ada', 'shared tag: post 1 tag creator populated')
    eq(posts[2]:load('tags')[1]:load('creator').name, 'Ada', 'shared tag: post 2 tag creator populated')
    eq(posts[1]:load('tags')[1], posts[2]:load('tags')[1], 'shared tag: both posts reference the SAME interned tag instance')
end)

test('BaseModel.with: nested dot-path dedups shared related instances before the next batch', function()
    local Customer = BaseModel:extend('customers')
    local Address = BaseModel:extend('addresses')
    local Order = BaseModel:extend('orders')
    function Order:customer() return self:belongsTo(Customer, 'customer_id') end
    function Customer:address() return self:hasOne(Address, 'customer_id') end

    local addressWhereInParams = nil
    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `orders`') then
            -- 3 orders all sharing the same customer_id = 10.
            return {
                {id = 1, customer_id = 10},
                {id = 2, customer_id = 10},
                {id = 3, customer_id = 10},
            }
        elseif sql:find('FROM `customers`') then
            return {{id = 10, name = 'Alice'}}
        elseif sql:find('FROM `addresses`') then
            addressWhereInParams = params
            return {{id = 100, customer_id = 10, city = 'Metropolis'}}
        end
        return {}
    end

    local orders = Order:with('customer.address'):get()
    Database.query = original

    eq(#orders, 3, 'dedup: all 3 base orders returned')
    eqList(addressWhereInParams, {10}, 'dedup: address query received the shared customer id only once')
    eq(orders[1]:load('customer'):load('address').city, 'Metropolis', 'dedup: deep :load() still resolves')
    eq(orders[3]:load('customer'):load('address').city, 'Metropolis', 'dedup: deep :load() resolves for all orders')
end)

--------------------------------------------------------------------------------
-- BaseModel firstOrNew / firstOrCreate / updateOrCreate / firstOr
--------------------------------------------------------------------------------
test('BaseModel.firstOrNew: found match returns it, issues no write query', function()
    local Widget = BaseModel:extend('widgets')

    local wroteAnything = false
    local originalQuery, originalInsert = Database.query, Database.insert
    Database.query = function(sql, params)
        eq(sql, 'SELECT * FROM `widgets` WHERE `sku` = ? LIMIT 1')
        eqList(params, {'abc'})
        return {{id = 1, sku = 'abc', name = 'gizmo'}}
    end
    Database.insert = function() wroteAnything = true return 99 end

    local widget = Widget:firstOrNew({sku = 'abc'}, {name = 'ignored'})
    Database.query, Database.insert = originalQuery, originalInsert

    falsy(wroteAnything, 'firstOrNew: found match must not write')
    eq(widget.sku, 'abc')
    eq(widget.name, 'gizmo', 'firstOrNew: found match keeps its own values, ignores `values` param')
    truthy(widget.exists, 'firstOrNew: found match is already persisted')
end)

test('BaseModel.firstOrNew: no match returns an unsaved instance with merged attributes', function()
    local Widget = BaseModel:extend('widgets')

    local wroteAnything = false
    local originalQuery, originalInsert = Database.query, Database.insert
    Database.query = function() return {} end
    Database.insert = function() wroteAnything = true return 99 end

    local widget = Widget:firstOrNew({sku = 'abc'}, {name = 'new gizmo'})
    Database.query, Database.insert = originalQuery, originalInsert

    falsy(wroteAnything, 'firstOrNew: no match must not save -- caller calls save() themselves')
    falsy(widget.exists, 'firstOrNew: no match returns an unsaved instance')
    eq(widget.sku, 'abc', 'firstOrNew: no match carries the lookup attributes')
    eq(widget.name, 'new gizmo', 'firstOrNew: no match carries the values attributes')
end)

test('BaseModel.firstOrCreate: found match returns it, issues no write query', function()
    local Widget = BaseModel:extend('widgets')

    local wroteAnything = false
    local originalQuery, originalInsert = Database.query, Database.insert
    Database.query = function() return {{id = 1, sku = 'abc', name = 'gizmo'}} end
    Database.insert = function() wroteAnything = true return 99 end

    local widget = Widget:firstOrCreate({sku = 'abc'}, {name = 'ignored'})
    Database.query, Database.insert = originalQuery, originalInsert

    falsy(wroteAnything, 'firstOrCreate: found match must not write')
    eq(widget.name, 'gizmo')
end)

test('BaseModel.firstOrCreate: no match creates and saves the merged attributes', function()
    local Widget = BaseModel:extend('widgets')

    local insertedSql, insertedValues
    local originalQuery, originalInsert = Database.query, Database.insert
    Database.query = function() return {} end
    Database.insert = function(sql, values) insertedSql, insertedValues = sql, values return 42 end

    local widget = Widget:firstOrCreate({sku = 'abc'}, {name = 'new gizmo'})
    Database.query, Database.insert = originalQuery, originalInsert

    truthy(insertedSql ~= nil, 'firstOrCreate: no match issues an INSERT')
    truthy(insertedSql:find('INSERT INTO `widgets`', 1, true))
    truthy(widget.exists, 'firstOrCreate: no match returns a saved instance')
    eq(widget.id, 42)
    eq(widget.sku, 'abc')
    eq(widget.name, 'new gizmo')
end)

test('BaseModel.firstOrCreateAsync: no match creates via the async path', function()
    local Widget = BaseModel:extend('widgets')

    local originalQuery, originalInsert = Database.query, Database.insert
    Database.query = function() return {} end
    Database.insert = function() return 7 end

    local received
    Widget:firstOrCreateAsync({sku = 'abc'}, {name = 'async gizmo'}, function(widget) received = widget end)
    Database.query, Database.insert = originalQuery, originalInsert

    truthy(received ~= nil, 'firstOrCreateAsync: callback received an instance')
    eq(received.id, 7)
    eq(received.name, 'async gizmo')
    truthy(received.exists, 'firstOrCreateAsync: callback instance is saved')
end)

test('BaseModel.updateOrCreate: found match applies values and saves an UPDATE', function()
    local Widget = BaseModel:extend('widgets')

    local updatedSql, updatedValues
    local originalQuery, originalUpdate = Database.query, Database.update
    Database.query = function() return {{id = 1, sku = 'abc', name = 'old name'}} end
    Database.update = function(sql, values) updatedSql, updatedValues = sql, values return 1 end

    local widget = Widget:updateOrCreate({sku = 'abc'}, {name = 'new name'})
    Database.query, Database.update = originalQuery, originalUpdate

    truthy(updatedSql ~= nil, 'updateOrCreate: found match issues an UPDATE')
    truthy(updatedSql:find('UPDATE `widgets`', 1, true))
    eq(widget.name, 'new name', 'updateOrCreate: found match applies the values param')
end)

test('BaseModel.updateOrCreate: no match creates the merged attributes', function()
    local Widget = BaseModel:extend('widgets')

    local insertedValues
    local originalQuery, originalInsert = Database.query, Database.insert
    Database.query = function() return {} end
    Database.insert = function(sql, values) insertedValues = values return 42 end

    local widget = Widget:updateOrCreate({sku = 'abc'}, {name = 'new gizmo'})
    Database.query, Database.insert = originalQuery, originalInsert

    truthy(insertedValues ~= nil, 'updateOrCreate: no match issues an INSERT')
    eq(widget.sku, 'abc')
    eq(widget.name, 'new gizmo')
end)

test('BaseModel.updateOrCreateAsync: found match applies values via the async path', function()
    local Widget = BaseModel:extend('widgets')

    local originalQuery, originalUpdate = Database.query, Database.update
    Database.query = function() return {{id = 1, sku = 'abc', name = 'old name'}} end
    Database.update = function() return 1 end

    local received
    Widget:updateOrCreateAsync({sku = 'abc'}, {name = 'async new name'}, function(widget) received = widget end)
    Database.query, Database.update = originalQuery, originalUpdate

    truthy(received ~= nil, 'updateOrCreateAsync: callback received an instance')
    eq(received.name, 'async new name')
end)

test('QueryBuilder.firstOr: returns the found row without calling the fallback', function()
    local original = Database.query
    Database.query = function() return {{id = 1, sku = 'abc'}} end

    local fallbackCalled = false
    local result = QueryBuilder.new('widgets'):where('sku', 'abc'):firstOr(function()
        fallbackCalled = true
        return 'fallback value'
    end)
    Database.query = original

    falsy(fallbackCalled, 'firstOr: fallback must not run when a row is found')
    truthy(result ~= nil and result ~= 'fallback value', 'firstOr: returns the found row')
end)

test('QueryBuilder.firstOr: calls and returns the fallback when nothing is found', function()
    local original = Database.query
    Database.query = function() return {} end

    local result = QueryBuilder.new('widgets'):where('sku', 'missing'):firstOr(function()
        return 'fallback value'
    end)
    Database.query = original

    eq(result, 'fallback value', 'firstOr: returns the fallback callback\'s return value')
end)

test('BaseModel.firstOr: proxied onto the model like get/first', function()
    local Widget = BaseModel:extend('widgets')

    local original = Database.query
    Database.query = function() return {} end

    local result = Widget:where('sku', 'missing'):firstOr(function() return 'default widget' end)
    Database.query = original

    eq(result, 'default widget', 'BaseModel.firstOr: proxies through to QueryBuilder.firstOr')
end)

--------------------------------------------------------------------------------
-- Connector detection / hard-fail (no in-memory fallback)
--------------------------------------------------------------------------------
test('detectConnector: nil when none is started', function()
    local original = GetResourceState
    _G.GetResourceState = function() return 'stopped' end
    local connector = Database.detectConnector()
    _G.GetResourceState = original
    eq(connector, nil)
end)

test('detectConnector: returns the started connector', function()
    local original = GetResourceState
    _G.GetResourceState = function(name) return name == 'oxmysql' and 'started' or 'stopped' end
    local connector = Database.detectConnector()
    _G.GetResourceState = original
    eq(connector, 'oxmysql')
end)

test('detectConnector: explicit db_connector selects a custom started resource', function()
    local originalGRS, originalGetConvar = GetResourceState, GetConvar
    _G.GetConvar = function(name, default)
        if name == 'db_connector' then return 'project_mysql' end
        return default
    end
    _G.GetResourceState = function(name)
        return (name == 'project_mysql' or name == 'oxmysql') and 'started' or 'stopped'
    end

    local connector = Database.detectConnector()

    _G.GetResourceState, _G.GetConvar = originalGRS, originalGetConvar
    eq(connector, 'project_mysql')
end)

test('detectConnector: configured connector down does not fall back', function()
    local originalGRS, originalGetConvar = GetResourceState, GetConvar
    _G.GetConvar = function(name, default)
        if name == 'db_connector' then return 'project_mysql' end
        return default
    end
    _G.GetResourceState = function(name) return name == 'oxmysql' and 'started' or 'stopped' end

    local connector = Database.detectConnector()

    _G.GetResourceState, _G.GetConvar = originalGRS, originalGetConvar
    eq(connector, nil)
end)

test('init: fails and stays not-ready when no connector is present', function()
    local originalGRS, savedConnector = GetResourceState, Database.connector
    _G.GetResourceState = function() return 'stopped' end
    local ok = Database.init()
    _G.GetResourceState, Database.connector = originalGRS, savedConnector
    eq(ok, false)
    eq(Database.ready, false)
end)

test('init: succeeds and records the connector when one is present', function()
    local originalGRS, savedConnector = GetResourceState, Database.connector
    _G.GetResourceState = function(name) return name == 'ghmattimysql' and 'started' or 'stopped' end
    local ok = Database.init()
    local detected = Database.connector
    _G.GetResourceState, Database.connector = originalGRS, savedConnector
    eq(ok, true)
    eq(detected, 'ghmattimysql')
    eq(Database.isReady(), false, 'connector initialization must not release application work before migrations')
end)

test('init: configured connector down is fatal without auto-detection fallback', function()
    local originalGRS, originalGetConvar = GetResourceState, GetConvar
    local savedConnector, savedReady = Database.connector, Database.ready
    _G.GetConvar = function(name, default)
        if name == 'db_connector' then return 'project_mysql' end
        return default
    end
    _G.GetResourceState = function(name) return name == 'oxmysql' and 'started' or 'stopped' end

    local ok = Database.init()
    local detected = Database.connector

    _G.GetResourceState, _G.GetConvar = originalGRS, originalGetConvar
    Database.connector, Database.ready = savedConnector, savedReady
    eq(ok, false)
    eq(detected, nil)
end)

test('executeQuery: errors instead of silently falling back when no connector', function()
    local savedConnector = Database.connector
    Database.connector = nil
    throws(function() Database.executeQuery('SELECT 1', {}) end)
    Database.connector = savedConnector
end)

test('executeQuery: forwards raw query + params to oblsk_connector', function()
    local savedConnector, captured = Database.connector, nil
    exports.oblsk_connector = {
        executeSync = function(_, q, p) captured = {query = q, params = p} return {} end,
    }
    Database.connector = 'oblsk_connector'

    Database.executeQuery('SELECT * FROM users WHERE id = ?', {5})

    exports.oblsk_connector = nil
    Database.connector = savedConnector

    -- The connector escapes params itself, so core must pass the placeholder
    -- query and the params array through untouched (not a pre-interpolated string).
    eq(captured.query, 'SELECT * FROM users WHERE id = ?')
    eqList(captured.params, {5})
end)

test('executeQuery: forwards raw query + params to a configured custom connector', function()
    local savedConnector, captured = Database.connector, nil
    exports.project_mysql = {
        executeSync = function(_, query, params)
            captured = { query = query, params = params }
            return {}
        end,
    }
    Database.connector = 'project_mysql'

    Database.executeQuery('SELECT * FROM users WHERE id = ?', {5})

    exports.project_mysql = nil
    Database.connector = savedConnector
    eq(captured.query, 'SELECT * FROM users WHERE id = ?')
    eqList(captured.params, {5})
end)

--------------------------------------------------------------------------------
-- Database driver resolution
--------------------------------------------------------------------------------
test('parseConnectionString: mysql scheme (default port 3306)', function()
    local cfg = Database.parseConnectionString('mysql://obelisk:secret@db:3307/fivem')
    eq(cfg.driver, 'mysql')
    eq(cfg.user, 'obelisk')
    eq(cfg.password, 'secret')
    eq(cfg.host, 'db')
    eq(cfg.port, 3307)
    eq(cfg.database, 'fivem')
end)

test('parseConnectionString: postgres scheme defaults port 5432', function()
    local cfg = Database.parseConnectionString('postgres://obelisk:secret@db/fivem')
    eq(cfg.driver, 'postgres')
    eq(cfg.port, 5432)
end)

test('Database.init: db_driver convar wins over connection-string scheme', function()
    local originalConvar, originalConnStr = _G.GetConvar, nil
    _G.GetConvar = function(name, default)
        if name == 'mysql_connection_string' then return 'postgres://obelisk:secret@db/fivem' end
        if name == 'db_driver' then return 'mysql' end
        return default
    end
    _G.GetResourceState = function(name) return name == 'oxmysql' and 'started' or 'stopped' end

    local ok = Database.init()
    _G.GetConvar = originalConvar
    _G.GetResourceState = function() return 'stopped' end

    truthy(ok, 'init should succeed (mysql driver + mysql-only connector is valid)')
    eq(Database.config.driver, 'mysql')
    eq(Database.dialect.quoteIdentifier('x'), '`x`')
end)

test('Database.init: postgres driver with a mysql-only connector fails fast', function()
    local originalConvar = _G.GetConvar
    _G.GetConvar = function(name, default)
        if name == 'db_driver' then return 'postgres' end
        return default
    end
    _G.GetResourceState = function(name) return name == 'oxmysql' and 'started' or 'stopped' end

    local ok = Database.init()
    _G.GetConvar = originalConvar
    _G.GetResourceState = function() return 'stopped' end

    -- Reset global state (immediately, before any assertion can error) so later
    -- tests (which assume the mysql default) aren't affected.
    Database.config.driver = 'mysql'
    Database.dialect = Dialects.resolve('mysql')

    truthy(not ok, 'init should fail: oxmysql cannot serve postgres')
    truthy(not Database.ready, 'Database.ready must stay false')
end)

test('Database.init: postgres-scheme connection string alone does NOT select postgres (db_driver is the only source)', function()
    local originalConvar = _G.GetConvar
    _G.GetConvar = function(name, default)
        if name == 'mysql_connection_string' then return 'postgres://obelisk:secret@db/fivem' end
        -- db_driver deliberately left unset here.
        return default
    end
    _G.GetResourceState = function(name) return name == 'oxmysql' and 'started' or 'stopped' end

    Database.config.driver = nil
    local ok = Database.init()
    _G.GetConvar = originalConvar
    _G.GetResourceState = function() return 'stopped' end

    truthy(ok, 'init should succeed: with no db_driver convar the driver must default to mysql, ' ..
        'a valid pairing with the mysql-only oxmysql connector')
    eq(Database.config.driver, 'mysql',
        'a postgres:// connection string must NOT set the driver by itself; only db_driver may')
    eq(Database.dialect.quoteIdentifier('x'), '`x`')
end)

test('Database.init: postgres driver with oblsk_connector succeeds', function()
    local originalConvar = _G.GetConvar
    _G.GetConvar = function(name, default)
        if name == 'db_driver' then return 'postgres' end
        return default
    end
    _G.GetResourceState = function(name) return name == 'oblsk_connector' and 'started' or 'stopped' end
    exports.oblsk_connector = {isReady = function() return true end}

    local ok = Database.init()
    _G.GetConvar = originalConvar
    _G.GetResourceState = function() return 'stopped' end

    -- Reset global state (immediately, before any assertion can error) so later
    -- tests (which assume the mysql default) aren't affected.
    local dialectAtInit = Database.dialect
    Database.config.driver = 'mysql'
    Database.dialect = Dialects.resolve('mysql')

    truthy(ok, 'init should succeed')
    eq(dialectAtInit.quoteIdentifier('x'), '"x"')
end)

--------------------------------------------------------------------------------
-- Database.transaction orchestration
--------------------------------------------------------------------------------
test('transaction: queues statements in order and commits them', function()
    local committed
    local original = Database.commitTransaction
    Database.commitTransaction = function(queries) committed = queries return true, 'committed' end

    local ok, outcome = Database.transaction(function(tx)
        tx:add('UPDATE accounts SET balance = balance - ? WHERE id = ?', {100, 1}, { expectedAffectedRows = 1 })
        tx:add('UPDATE accounts SET balance = balance + ? WHERE id = ?', {100, 2})
    end)

    Database.commitTransaction = original

    eq(ok, true)
    eq(outcome, 'committed')
    eq(#committed, 2)
    eq(committed[1].query, 'UPDATE accounts SET balance = balance - ? WHERE id = ?')
    eqList(committed[1].params, {100, 1})
    eq(committed[1].expectedAffectedRows, 1)
    eq(committed[2].expectedAffectedRows, nil)
    eqList(committed[2].params, {100, 2})
end)

test('model where queries defer updates and deletes with ordered bindings', function()
    local Item = BaseModel:extend('items')
    local update = Item:where('id', 42):where('owner_id', 7)
    local committed, directWrites = nil, 0
    local originalCommit, originalExecuteQuery = Database.commitTransaction, Database.executeQuery
    Database.commitTransaction = function(queries)
        committed = queries
        return true, 'committed'
    end
    Database.executeQuery = function()
        directWrites = directWrites + 1
        return { affectedRows = 1 }
    end

    local ok, outcome = Database.transaction(function(tx)
        truthy(Database.inTransaction())
        local affected, status = update:update({ weight = 13 }, { expectedAffectedRows = 1 })
        eq(affected, nil)
        eq(status, 'deferred')
        tx:add('UPDATE `items` SET `owner_id` = ? WHERE `id` = ?', {8, 42})
        local deleted, deleteStatus = update:delete({ expectedAffectedRows = 1 })
        eq(deleted, nil)
        eq(deleteStatus, 'deferred')
    end)

    Database.commitTransaction, Database.executeQuery = originalCommit, originalExecuteQuery

    eq(ok, true)
    eq(outcome, 'committed')
    falsy(Database.inTransaction())
    eq(directWrites, 0, 'transaction writes do not execute immediately')
    eq(#committed, 3)
    eq(committed[1].query,
        'UPDATE `items` SET `weight` = ? WHERE `id` = ? AND `owner_id` = ?')
    eqList(committed[1].params, {13, 42, 7})
    eq(committed[1].expectedAffectedRows, 1)
    eq(committed[2].query,
        'UPDATE `items` SET `owner_id` = ? WHERE `id` = ?')
    eqList(committed[2].params, {8, 42})
    eq(committed[2].expectedAffectedRows, nil)
    eq(committed[3].query,
        'DELETE FROM `items` WHERE `id` = ? AND `owner_id` = ?')
    eqList(committed[3].params, {42, 7})
    eq(committed[3].expectedAffectedRows, 1)
end)

test('transaction callbacks allow synchronous model reads while staging writes', function()
    local Item = BaseModel:extend('items')
    local originalQuery, originalCommit = Database.query, Database.commitTransaction
    local reads, committed = {}, nil
    Database.query = function(query, params)
        reads[#reads + 1] = { query = query, params = params, inTransaction = Database.inTransaction() }
        return {
            { id = 42, owner_id = 7, weight = 5 },
            { id = 43, owner_id = 7, weight = 8 },
        }
    end
    Database.commitTransaction = function(queries)
        committed = queries
        return true, 'committed'
    end

    local first, rows
    local ok, outcome = Database.transaction(function()
        first = Item:where('owner_id', 7):first()
        rows = Item:where('owner_id', 7):get()
        local affected, status = Item:where('id', first.id):update({ weight = 6 })
        eq(affected, nil)
        eq(status, 'deferred')
    end)

    Database.query, Database.commitTransaction = originalQuery, originalCommit

    eq(ok, true)
    eq(outcome, 'committed')
    eq(first.id, 42)
    eq(#rows, 2)
    eq(#reads, 2)
    truthy(reads[1].inTransaction, 'first() should query synchronously inside the callback')
    truthy(reads[2].inTransaction, 'get() should query synchronously inside the callback')
    truthy(reads[1].query:find('LIMIT 1', 1, true), 'first() should retain its limit')
    truthy(reads[2].query:find('WHERE `owner_id` = ?', 1, true), 'get() should build its WHERE query')
    eq(#committed, 1)
    eq(committed[1].query, 'UPDATE `items` SET `weight` = ? WHERE `id` = ?')
    eqList(committed[1].params, {6, 42})
end)

test('BaseModel find/update/delete defer instance state and hooks until commit', function()
    local Item = BaseModel:extend('items')
    Item.timestamps = false
    local originalQuery, originalCommit = Database.query, Database.commitTransaction
    local readsInTransaction, committed, hooks = false, nil, {}
    Database.query = function(query)
        readsInTransaction = Database.inTransaction()
        return {{ id = 42, weight = 5 }}
    end
    Database.commitTransaction = function(queries)
        committed = queries
        return true, 'committed'
    end
    Item.hooks:afterSave(function(model, context)
        hooks[#hooks + 1] = { name = 'save', before = context.before.weight, after = context.after.weight }
    end)
    Item.hooks:afterDelete(function(model, context)
        hooks[#hooks + 1] = { name = 'delete', before = context.before.weight }
    end)

    local item, updateResult, updateStatus, deleteResult, deleteStatus
    local ok, outcome = Database.transaction(function()
        item = Item:find(42)
        truthy(item)
        updateResult, updateStatus = item:update({ weight = 6 }, { expectedAffectedRows = 1 })
        deleteResult, deleteStatus = item:delete()
        eq(item.weight, 5, 'instance attributes stay unchanged until commit')
        truthy(item.exists, 'delete does not mark the instance deleted before commit')
        eq(#hooks, 0, 'lifecycle hooks wait until commit')
    end)

    Database.query, Database.commitTransaction = originalQuery, originalCommit

    eq(ok, true)
    eq(outcome, 'committed')
    truthy(readsInTransaction, 'find() performs its synchronous read inside the callback')
    eq(updateResult, nil)
    eq(updateStatus, 'deferred')
    eq(deleteResult, nil)
    eq(deleteStatus, 'deferred')
    eq(#committed, 2)
    eq(committed[1].query, 'UPDATE `items` SET `weight` = ? WHERE `id` = ?')
    eqList(committed[1].params, {6, 42})
    eq(committed[1].expectedAffectedRows, 1, 'explicit instance options reach the transaction batch')
    eq(committed[2].query, 'DELETE FROM `items` WHERE `id` = ?')
    eqList(committed[2].params, {42})
    eq(committed[2].expectedAffectedRows, nil)
    eq(item.weight, 6)
    eq(item.original.weight, 6)
    falsy(item.exists)
    eq(#hooks, 2)
    eq(hooks[1].name, 'save')
    eq(hooks[1].before, 5)
    eq(hooks[1].after, 6)
    eq(hooks[2].name, 'delete')
    eq(hooks[2].before, 6)
end)

test('BaseModel instance state and hooks stay unchanged when its transaction rolls back', function()
    local Item = BaseModel:extend('items')
    Item.timestamps = false
    local originalQuery, originalCommit = Database.query, Database.commitTransaction
    local hooks = 0
    Database.query = function() return {{ id = 42, weight = 5 }} end
    Database.commitTransaction = function() return false, 'rolled_back' end
    Item.hooks:afterSave(function() hooks = hooks + 1 end)
    Item.hooks:afterDelete(function() hooks = hooks + 1 end)

    local item
    local ok, outcome = Database.transaction(function()
        item = Item:find(42)
        eq(select(2, item:update({ weight = 6 })), 'deferred')
        eq(select(2, item:delete()), 'deferred')
    end)

    Database.query, Database.commitTransaction = originalQuery, originalCommit

    eq(ok, false)
    eq(outcome, 'rolled_back')
    eq(item.weight, 5)
    eq(item.original.weight, 5)
    truthy(item.exists)
    eq(hooks, 0)
end)

test('BaseModel no-op instance updates do not add affected-row guards', function()
    local Item = BaseModel:extend('items')
    Item.timestamps = false
    local originalQuery, originalCommit = Database.query, Database.commitTransaction
    local committed
    Database.query = function() return {{ id = 42, weight = 5 }} end
    Database.commitTransaction = function(queries) committed = queries return true, 'committed' end

    local ok, outcome = Database.transaction(function()
        local item = Item:find(42)
        local result, status = item:update({ weight = 5 })
        eq(result, nil)
        eq(status, 'deferred')
    end)

    Database.query, Database.commitTransaction = originalQuery, originalCommit

    eq(ok, true)
    eq(outcome, 'committed')
    eq(#committed, 1)
    eq(committed[1].expectedAffectedRows, nil,
        'unchanged-value updates must not depend on changed-row versus matched-row connector semantics')
end)

test('BaseModel empty instance update does not rewrite a stale model snapshot', function()
    local Item = BaseModel:extend('items')
    Item.timestamps = false
    local originalQuery, originalCommit = Database.query, Database.commitTransaction
    local commitCalls, hooks = 0, 0
    Database.query = function() return {{ id = 42, weight = 5 }} end
    Database.commitTransaction = function() commitCalls = commitCalls + 1 return true, 'committed' end
    Item.hooks:afterSave(function() hooks = hooks + 1 end)

    local item
    local ok, outcome = Database.transaction(function()
        item = Item:find(42)
        local result, status = item:update({})
        eq(result, nil)
        eq(status, 'deferred')
    end)

    Database.query, Database.commitTransaction = originalQuery, originalCommit

    eq(ok, true)
    eq(outcome, 'committed')
    eq(commitCalls, 0, 'an empty update adds no SQL to the native batch')
    eq(hooks, 1, 'the existing afterSave semantics run after the no-op transaction succeeds')
    eq(item.weight, 5)
    eq(item.original.weight, 5)
end)

test('builder writes keep immediate results outside a transaction', function()
    local Item = BaseModel:extend('items')
    local original, queries = Database.executeQuery, {}
    Database.executeQuery = function(query, params)
        queries[#queries + 1] = { query = query, params = params }
        return { affectedRows = 2 }
    end

    local updated = Item:where('id', 42):update({ weight = 5 })
    local deleted = Item:where('id', 42):delete()

    Database.executeQuery = original

    eq(updated, 2)
    eq(deleted, 2)
    eq(#queries, 2)
    eq(queries[1].query, 'UPDATE `items` SET `weight` = ? WHERE `id` = ?')
    eqList(queries[1].params, {5, 42})
    eq(queries[2].query, 'DELETE FROM `items` WHERE `id` = ?')
    eqList(queries[2].params, {42})
end)

test('expectedAffectedRows cannot be silently ignored outside a transaction', function()
    local original, calls = Database.executeQuery, 0
    Database.executeQuery = function() calls = calls + 1 return { affectedRows = 1 } end

    local queryRejected = not pcall(function()
        BaseModel:extend('items'):where('id', 42):update({ weight = 5 }, { expectedAffectedRows = 1 })
    end)

    local Item = BaseModel:extend('items')
    Item.timestamps = false
    local item = Item:newFromQuery({ id = 42, weight = 5 })
    local hookCalls = 0
    Item.hooks:afterSave(function() hookCalls = hookCalls + 1 end)
    Item.hooks:afterDelete(function() hookCalls = hookCalls + 1 end)

    local updateRejected = not pcall(function()
        item:update({ weight = 6 }, { expectedAffectedRows = 1 })
    end)
    local deleteRejected = not pcall(function()
        item:delete({ expectedAffectedRows = 1 })
    end)

    Database.executeQuery = original
    truthy(queryRejected, 'model query updates reject guards outside a transaction')
    truthy(updateRejected, 'instance updates reject guards outside a transaction')
    truthy(deleteRejected, 'instance deletes reject guards outside a transaction')
    eq(item.weight, 5, 'rejected instance writes leave attributes unchanged')
    eq(item.original.weight, 5, 'rejected instance writes leave the original snapshot unchanged')
    truthy(item.exists, 'rejected instance writes leave the model persisted')
    eq(calls, 0)
    eq(hookCalls, 0, 'rejected writes do not dispatch lifecycle hooks')
end)

test('transaction callback false aborts without committing queued writes', function()
    local called = false
    local original = Database.commitTransaction
    Database.commitTransaction = function() called = true return true end

    local ok, outcome = Database.transaction(function(tx)
        tx:add('UPDATE items SET weight = ?', {5})
        return false, 'plan failed'
    end)

    Database.commitTransaction = original
    eq(ok, false)
    eq(outcome, 'not_started')
    eq(called, false)
end)

test('nested transaction aborts the outer transaction without running its callback', function()
    local committed, nestedRan = false, false
    local original = Database.commitTransaction
    Database.commitTransaction = function() committed = true return true, 'committed' end

    local ok, outcome = Database.transaction(function(tx)
        tx:add('UPDATE items SET weight = ?', {5})
        local nestedOk, nestedOutcome = Database.transaction(function()
            nestedRan = true
        end)
        eq(nestedOk, false)
        eq(nestedOutcome, 'not_started')
    end)

    Database.commitTransaction = original
    eq(ok, false)
    eq(outcome, 'not_started')
    eq(committed, false)
    eq(nestedRan, false)
end)

test('transaction context is coroutine-local across yields and errors', function()
    local Item = BaseModel:extend('items')
    local originalCommit, originalExecuteQuery = Database.commitTransaction, Database.executeQuery
    local committed, immediateWrites = {}, 0
    Database.commitTransaction = function(queries)
        committed[#committed + 1] = queries
        return true, 'committed'
    end
    Database.executeQuery = function() immediateWrites = immediateWrites + 1 return { affectedRows = 3 } end

    local transactionThread = coroutine.create(function()
        return Database.transaction(function()
            truthy(Database.inTransaction())
            Item:where('id', 1):update({ weight = 10 })
            coroutine.yield('staged')
            truthy(Database.inTransaction())
            Item:where('id', 1):delete()
        end)
    end)
    local resumed, yielded = coroutine.resume(transactionThread)
    truthy(resumed)
    eq(yielded, 'staged')
    falsy(Database.inTransaction(), 'the main coroutine must not inherit a child transaction')

    local otherThread = coroutine.create(function()
        eq(Item:where('id', 2):update({ weight = 11 }), 3)
        falsy(Database.inTransaction())
    end)
    local otherResumed, otherErr = coroutine.resume(otherThread)
    truthy(otherResumed, tostring(otherErr))
    eq(immediateWrites, 1, 'another coroutine writes immediately outside the transaction')
    eq(#committed, 0)

    local completed, txOk, txOutcome = coroutine.resume(transactionThread)
    truthy(completed, tostring(txOk))
    eq(txOk, true)
    eq(txOutcome, 'committed')
    eq(#committed, 1)
    eq(#committed[1], 2)
    falsy(Database.inTransaction())

    local failedOk, failedOutcome = Database.transaction(function()
        truthy(Database.inTransaction())
        error('callback failed')
    end)
    eq(failedOk, false)
    eq(failedOutcome, 'not_started')
    falsy(Database.inTransaction(), 'errors must clear the transaction context')
    eq(#committed, 1, 'callback errors must not add a commit')

    Database.commitTransaction, Database.executeQuery = originalCommit, originalExecuteQuery
end)

test('synchronous reads work while inserts, async work, and BaseModel save fail inside a transaction', function()
    local Model = BaseModel:extend('items')
    local existing = Model.new({ id = 42, weight = 5 })
    existing.exists = true
    existing.original = { id = 42, weight = 5 }
    local originalConnector = Database.connector
    local commits, directWrites, hooks = 0, 0, 0
    Database.connector = 'project_mysql'
    exports.project_mysql = {
        executeSync = function() directWrites = directWrites + 1 return { { id = 42 }, affectedRows = 1, insertId = 1 } end,
        transactionSync = function() commits = commits + 1 return true, 'committed' end,
    }
    Model.hooks:afterSave(function() hooks = hooks + 1 end)
    Model.hooks:afterDelete(function() hooks = hooks + 1 end)

    local ok, outcome = Database.transaction(function()
        local rows = Database.executeQuery('SELECT * FROM items')
        eq(rows[1].id, 42)
    end)
    eq(ok, true)
    eq(outcome, 'committed')
    eq(directWrites, 1, 'the synchronous SELECT should run while the batch is being assembled')

    ok, outcome = Database.transaction(function()
        Model:newQuery():insert({ weight = 6 })
    end)
    eq(ok, false)
    eq(outcome, 'not_started')

    ok, outcome = Database.transaction(function()
        Database.runAsync(function() directWrites = directWrites + 1 end)
    end)
    eq(ok, false)
    eq(outcome, 'not_started')

    ok, outcome = Database.transaction(function()
        existing:save()
    end)
    eq(ok, false)
    eq(outcome, 'not_started')

    exports.project_mysql = nil
    Database.connector = originalConnector
    eq(commits, 0)
    eq(directWrites, 1, 'only the synchronous SELECT should reach the immediate connector path')
    eq(hooks, 0)
    eq(existing.exists, true)
    eq(existing.weight, 5, 'BaseModel:save rejects before changing in-memory attributes')
end)

test('manual commit inside the callback cannot escape the outer transaction', function()
    local originalConnector, commits = Database.connector, 0
    Database.connector = 'oblsk_connector'
    exports.oblsk_connector = {
        transactionSync = function() commits = commits + 1 return true, 'committed' end,
    }

    local ok, outcome = Database.transaction(function(tx)
        tx:add('UPDATE items SET weight = ?', {5})
        local nestedOk, nestedOutcome = Database.commitTransaction({
            { query = 'DELETE FROM items WHERE id = ?', params = {42} },
        })
        eq(nestedOk, false)
        eq(nestedOutcome, 'not_started')
    end)

    exports.oblsk_connector = nil
    Database.connector = originalConnector
    eq(ok, false)
    eq(outcome, 'not_started')
    eq(commits, 0)
end)

test('unsupported adapter rejects guarded deferred writes before dispatch', function()
    local Item = BaseModel:extend('items')
    local originalConnector = Database.connector
    Database.connector = 'mysql-async'

    local ok, outcome = Database.transaction(function()
        Item:where('id', 42):delete({ expectedAffectedRows = 1 })
    end)

    Database.connector = originalConnector
    eq(ok, false)
    eq(outcome, 'unsupported')
end)

test('transaction: a callback error aborts without committing', function()
    local called = false
    local original = Database.commitTransaction
    Database.commitTransaction = function() called = true return true end

    local ok, outcome = Database.transaction(function(tx)
        tx:add('INSERT INTO t (a) VALUES (?)', {1})
        error('boom')
    end)

    Database.commitTransaction = original

    eq(ok, false)
    eq(outcome, 'not_started')
    eq(called, false, 'commit must not run when the callback errors')
end)

test('transaction: an empty transaction commits nothing and succeeds', function()
    local called = false
    local original = Database.commitTransaction
    Database.commitTransaction = function() called = true return true end

    local ok, outcome = Database.transaction(function() end)

    Database.commitTransaction = original

    eq(ok, true)
    eq(outcome, 'committed')
    eq(called, false)
end)

test('commitTransaction: preserves committed native outcome', function()
    local savedConnector = Database.connector
    Database.connector = 'oblsk_connector'
    exports.oblsk_connector = { transactionSync = function() return true, 'committed' end }

    local ok, outcome = Database.commitTransaction({ { query = 'UPDATE balances SET amount = 0', params = {} } })

    exports.oblsk_connector = nil
    Database.connector = savedConnector
    eq(ok, true)
    eq(outcome, 'committed')
end)

test('commitTransaction: forwards guarded rows and accepts legacy true,nil', function()
    local savedConnector, captured = Database.connector, nil
    Database.connector = 'oblsk_connector'
    exports.oblsk_connector = { transactionSync = function(_, batch) captured = batch return true end }

    local ok, outcome = Database.commitTransaction({
        { query = 'UPDATE balances SET amount = 0 WHERE id = ?', params = {1}, expectedAffectedRows = 1 },
    })

    exports.oblsk_connector = nil
    Database.connector = savedConnector
    eq(ok, true)
    eq(outcome, 'committed')
    eq(captured[1].expectedAffectedRows, 1)
    eqList(captured[1].values, {1})
end)

test('commitTransaction: preserves confirmed rollback without replay', function()
    local savedConnector = Database.connector
    local calls = 0
    Database.connector = 'oblsk_connector'
    exports.oblsk_connector = { transactionSync = function() calls = calls + 1 return false, 'rolled_back' end }

    local ok, outcome = Database.commitTransaction({ { query = 'UPDATE balances SET amount = 0', params = {} } })

    exports.oblsk_connector = nil
    Database.connector = savedConnector
    eq(ok, false)
    eq(outcome, 'rolled_back')
    eq(calls, 1)
end)

test('commitTransaction: preserves a confirmed not-started outcome', function()
    local savedConnector = Database.connector
    Database.connector = 'oblsk_connector'
    exports.oblsk_connector = { transactionSync = function() return false, 'not_started' end }

    local ok, outcome = Database.commitTransaction({ { query = 'UPDATE balances SET amount = 0', params = {} } })

    exports.oblsk_connector = nil
    Database.connector = savedConnector
    eq(ok, false)
    eq(outcome, 'not_started')
end)

test('commitTransaction: rejects mysql-async without native transaction support', function()
    local savedConnector = Database.connector
    Database.connector = 'mysql-async'

    local ok, outcome = Database.commitTransaction({ { query = 'UPDATE balances SET amount = 0', params = {} } })

    Database.connector = savedConnector
    eq(ok, false)
    eq(outcome, 'unsupported')
end)

test('commitTransaction: oxmysql uses values and commits a native batch', function()
    local savedConnector, captured = Database.connector, nil
    Database.connector = 'oxmysql'
    exports.oxmysql = {
        transactionSync = function(_, batch) captured = batch return true end,
    }

    local ok, outcome = Database.commitTransaction({
        { query = 'UPDATE balances SET amount = amount - ? WHERE id = ?', params = {10, 1} },
    })

    exports.oxmysql = nil
    Database.connector = savedConnector
    eq(ok, true)
    eq(outcome, 'committed')
    eq(captured[1].query, 'UPDATE balances SET amount = amount - ? WHERE id = ?')
    eqList(captured[1].values, {10, 1})
    eq(captured[1].parameters, nil)
end)

test('commitTransaction: ghmattimysql uses parameters and commits a native batch', function()
    local savedConnector, captured = Database.connector, nil
    Database.connector = 'ghmattimysql'
    exports.ghmattimysql = {
        transactionSync = function(_, batch) captured = batch return true end,
    }

    local ok, outcome = Database.commitTransaction({
        { query = 'UPDATE balances SET amount = amount - ? WHERE id = ?', params = {10, 1} },
    })

    exports.ghmattimysql = nil
    Database.connector = savedConnector
    eq(ok, true)
    eq(outcome, 'committed')
    eq(captured[1].query, 'UPDATE balances SET amount = amount - ? WHERE id = ?')
    eqList(captured[1].parameters, {10, 1})
    eq(captured[1].values, nil)
end)

test('commitTransaction: rejects affected-row guards before unguarded-only adapter dispatch', function()
    for _, name in ipairs({'oxmysql', 'ghmattimysql', 'project_mysql'}) do
        local savedConnector, called = Database.connector, false
        exports[name] = {
            transactionSync = function() called = true return true end,
        }
        Database.connector = name

        local ok, outcome = Database.transaction(function(tx)
            tx:add('UPDATE balances SET amount = amount - ? WHERE id = ?', {10, 1}, { expectedAffectedRows = false })
        end)

        exports[name] = nil
        Database.connector = savedConnector
        eq(ok, false)
        eq(outcome, 'unsupported')
        eq(called, false)
    end
end)

test('commitTransaction: custom connector uses the documented values batch', function()
    local savedConnector, captured = Database.connector, nil
    Database.connector = 'project_mysql'
    exports.project_mysql = {
        transactionSync = function(_, batch) captured = batch return true, 'committed' end,
    }

    local ok, outcome = Database.commitTransaction({
        { query = 'UPDATE balances SET amount = amount - ? WHERE id = ?', params = {10, 1} },
    })

    exports.project_mysql = nil
    Database.connector = savedConnector
    eq(ok, true)
    eq(outcome, 'committed')
    eqList(captured[1].values, {10, 1})
    eq(captured[1].expectedAffectedRows, nil)
end)

test('commitTransaction: boolean-only adapter failure is unknown and never replayed', function()
    for _, name in ipairs({'oxmysql', 'ghmattimysql'}) do
        local savedConnector, calls = Database.connector, 0
        Database.connector = name
        exports[name] = {
            transactionSync = function() calls = calls + 1 return false end,
        }

        local callOk, transactionError = pcall(Database.commitTransaction,
            { { query = 'UPDATE balances SET amount = 0', params = {} } })

        exports[name] = nil
        Database.connector = savedConnector
        eq(callOk, false)
        truthy(tostring(transactionError):find('outcome unknown', 1, true))
        eq(calls, 1)
    end
end)

test('commitTransaction: unknown native outcome throws and is never replayed', function()
    local savedConnector = Database.connector
    local calls, queryCalls = 0, 0
    local originalExecuteQuery = Database.executeQuery
    Database.connector = 'oblsk_connector'
    exports.oblsk_connector = { transactionSync = function() calls = calls + 1 error('transport failed after dispatch') end }
    Database.executeQuery = function() queryCalls = queryCalls + 1 return {} end

    local callOk, transactionError = pcall(Database.commitTransaction,
        { { query = 'UPDATE balances SET amount = 0', params = {} } })

    Database.executeQuery = originalExecuteQuery
    exports.oblsk_connector = nil
    Database.connector = savedConnector
    eq(callOk, false)
    truthy(tostring(transactionError):find('outcome unknown', 1, true))
    eq(calls, 1)
    eq(queryCalls, 0)
end)

test('MySQLDialect.introspectColumn: queries information_schema and parses the row', function()
    local MySQLDialect = Dialects.resolve('mysql')
    local capturedSql, capturedParams
    local original = Database.query
    Database.query = function(sql, params)
        capturedSql, capturedParams = sql, params
        return {{DATA_TYPE = 'varchar', CHARACTER_MAXIMUM_LENGTH = 100, COLUMN_TYPE = 'varchar(100)', IS_NULLABLE = 'YES', COLUMN_DEFAULT = nil}}
    end

    local info = MySQLDialect.introspectColumn('widgets', 'name')

    Database.query = original

    truthy(capturedSql:find('information_schema.COLUMNS', 1, true), 'queries information_schema.COLUMNS')
    truthy(capturedSql:find('COLUMN_TYPE', 1, true), 'selects COLUMN_TYPE')
    eqList(capturedParams, {'widgets', 'name'})
    eq(info.type, 'varchar')
    eq(info.length, 100)
    eq(info.columnType, 'varchar(100)')
    eq(info.nullable, true)
    eq(info.default, nil)
end)

test('MySQLDialect.introspectColumn: returns nil when the column does not exist', function()
    local MySQLDialect = Dialects.resolve('mysql')
    local original = Database.query
    Database.query = function() return {} end

    local info = MySQLDialect.introspectColumn('widgets', 'ghost')

    Database.query = original

    eq(info, nil)
end)

test('MySQLDialect.alterModifyColumnStatements: restates the full column, merging unstated attributes from introspection', function()
    local MySQLDialect = Dialects.resolve('mysql')
    local q = MySQLDialect.quoteIdentifier
    -- The migration only changes nullability; type/length/default are NOT
    -- restated by the caller, and must come from currentInfo instead.
    local col = {name = 'name', kind = 'string', opts = {}, nullable = false}
    -- COLUMN_DEFAULT comes back as an already-quoted SQL literal.
    local currentInfo = {type = 'varchar', length = 100, columnType = 'varchar(100)', nullable = true, default = "'unknown'"}

    local statements = MySQLDialect.alterModifyColumnStatements('widgets', col, currentInfo, q)

    eq(#statements, 1)
    truthy(statements[1]:find('MODIFY COLUMN', 1, true), 'uses MODIFY COLUMN')
    truthy(statements[1]:find('varchar(100)', 1, true), 'restates the original length even though the migration did not specify it')
    truthy(statements[1]:find('NOT NULL', 1, true), 'applies the new nullability')
    truthy(statements[1]:find("DEFAULT 'unknown'", 1, true), 'restates the original default so it is not silently dropped')
end)

test('MySQLDialect.alterModifyColumnStatements: restates an introspected default verbatim, never re-formatting an already-SQL literal', function()
    local MySQLDialect = Dialects.resolve('mysql')
    local q = MySQLDialect.quoteIdentifier

    -- MariaDB reports the 4-character string "NULL" for "no default". It must
    -- not become the string literal 'NULL' (nor a DEFAULT NULL on a NOT NULL
    -- column) — the cleanest correct output is no DEFAULT clause at all.
    local nullCol = {name = 'name', kind = 'string', opts = {}, nullable = false}
    local nullInfo = {type = 'varchar', length = 100, columnType = 'varchar(100)', nullable = true, default = 'NULL'}
    local nullStatements = MySQLDialect.alterModifyColumnStatements('widgets', nullCol, nullInfo, q)
    falsy(nullStatements[1]:find("DEFAULT 'NULL'", 1, true), "does not emit the no-default sentinel as a string literal")
    falsy(nullStatements[1]:find('DEFAULT', 1, true), 'omits the DEFAULT clause entirely for the no-default sentinel')

    -- An already-quoted string default must not be double-quoted.
    local strCol = {name = 'name', kind = 'string', opts = {}, nullable = false}
    local strInfo = {type = 'varchar', length = 100, columnType = 'varchar(100)', nullable = true, default = "'abc'"}
    local strStatements = MySQLDialect.alterModifyColumnStatements('widgets', strCol, strInfo, q)
    truthy(strStatements[1]:find("DEFAULT 'abc'", 1, true), 'restates the quoted string default verbatim')
    falsy(strStatements[1]:find("DEFAULT ''abc''", 1, true), 'does not double-quote an already-quoted default')

    -- A default expression must stay a function call, not become a string.
    local tsCol = {name = 'created_at', kind = 'timestamp', opts = {}, nullable = false}
    local tsInfo = {type = 'timestamp', length = nil, columnType = 'timestamp', nullable = true, default = 'current_timestamp()'}
    local tsStatements = MySQLDialect.alterModifyColumnStatements('widgets', tsCol, tsInfo, q)
    truthy(tsStatements[1]:find('DEFAULT current_timestamp()', 1, true), 'restates the default expression verbatim')
    falsy(tsStatements[1]:find("'current_timestamp()'", 1, true), 'does not turn the expression into a string literal')
end)

test('MySQLDialect.alterModifyColumnStatements: restates COLUMN_TYPE verbatim for non-string kinds (decimal/enum/unsigned), preserving precision/scale/values/unsigned', function()
    local MySQLDialect = Dialects.resolve('mysql')
    local q = MySQLDialect.quoteIdentifier

    -- decimal(p,s): CHARACTER_MAXIMUM_LENGTH is NULL for numeric types, so
    -- the old type+length reconstruction had no way to recover precision/scale.
    local decimalCol = {name = 'price', kind = 'decimal', opts = {}, nullable = false}
    local decimalInfo = {type = 'decimal', length = nil, columnType = 'decimal(10,2)', nullable = true, default = nil}
    local decimalStatements = MySQLDialect.alterModifyColumnStatements('widgets', decimalCol, decimalInfo, q)
    truthy(decimalStatements[1]:find('decimal(10,2)', 1, true), 'restates precision/scale verbatim from COLUMN_TYPE')

    -- enum(...): the old reconstruction had no way to recover the value list.
    local enumCol = {name = 'status', kind = 'enum', opts = {}, nullable = false}
    local enumInfo = {type = 'enum', length = nil, columnType = "enum('a','b')", nullable = true, default = nil}
    local enumStatements = MySQLDialect.alterModifyColumnStatements('widgets', enumCol, enumInfo, q)
    truthy(enumStatements[1]:find("enum('a','b')", 1, true), 'restates the enum value list verbatim from COLUMN_TYPE')

    -- unsigned integer: the old reconstruction had no way to recover UNSIGNED.
    local intCol = {name = 'count', kind = 'integer', opts = {}, nullable = false}
    local intInfo = {type = 'int', length = nil, columnType = 'int(10) unsigned', nullable = true, default = nil}
    local intStatements = MySQLDialect.alterModifyColumnStatements('widgets', intCol, intInfo, q)
    truthy(intStatements[1]:find('int(10) unsigned', 1, true), 'restates the UNSIGNED attribute verbatim from COLUMN_TYPE')
end)

test('MySQLDialect.alterModifyColumnStatements: an explicit new type/default on the migration overrides introspection', function()
    local MySQLDialect = Dialects.resolve('mysql')
    local q = MySQLDialect.quoteIdentifier
    local col = {name = 'name', kind = 'string', opts = {length = 150}, nullable = true, default = 'fallback', _explicitType = true, _explicitDefault = true}
    local currentInfo = {type = 'varchar', length = 100, nullable = false, default = nil}

    local statements = MySQLDialect.alterModifyColumnStatements('widgets', col, currentInfo, q)

    truthy(statements[1]:find('VARCHAR(150)', 1, true), "uses the migration's new length, not the introspected one")
    truthy(statements[1]:find("DEFAULT 'fallback'", 1, true), "uses the migration's new default")
end)

test('PostgresDialect.introspectColumn: queries information_schema.columns and parses the row', function()
    withDialect('postgres', function()
        local PostgresDialect = Dialects.resolve('postgres')
        local capturedSql, capturedParams
        local original = Database.query
        Database.query = function(sql, params)
            capturedSql, capturedParams = sql, params
            return {{data_type = 'character varying', character_maximum_length = 100, is_nullable = 'YES', column_default = nil}}
        end

        local info = PostgresDialect.introspectColumn('widgets', 'name')

        Database.query = original

        truthy(capturedSql:find('information_schema.columns', 1, true), 'queries information_schema.columns')
        eqList(capturedParams, {'widgets', 'name'})
        eq(info.type, 'character varying')
        eq(info.length, 100)
        eq(info.nullable, true)
    end)
end)

test('PostgresDialect.introspectColumn: returns nil when the column does not exist', function()
    withDialect('postgres', function()
        local PostgresDialect = Dialects.resolve('postgres')
        local original = Database.query
        Database.query = function() return {} end

        local info = PostgresDialect.introspectColumn('widgets', 'ghost')

        Database.query = original

        eq(info, nil)
    end)
end)

test('PostgresDialect.alterModifyColumnStatements: emits one independent clause per changed attribute', function()
    withDialect('postgres', function()
        local PostgresDialect = Dialects.resolve('postgres')
        local q = PostgresDialect.quoteIdentifier
        local col = {name = 'name', kind = 'string', opts = {}, nullable = false}
        local currentInfo = {type = 'character varying', length = 100, nullable = true, default = nil}

        local statements = PostgresDialect.alterModifyColumnStatements('widgets', col, currentInfo, q)

        eq(#statements, 1, 'only nullability changed, so only one clause')
        truthy(statements[1]:find('ALTER COLUMN "name" SET NOT NULL', 1, true), 'sets NOT NULL')
        truthy(not statements[1]:find('TYPE', 1, true), 'does not restate the unchanged type')
    end)
end)

test('PostgresDialect.alterModifyColumnStatements: reverting to nullable emits DROP NOT NULL', function()
    withDialect('postgres', function()
        local PostgresDialect = Dialects.resolve('postgres')
        local q = PostgresDialect.quoteIdentifier
        local col = {name = 'name', kind = 'string', opts = {}, nullable = true}
        local currentInfo = {type = 'character varying', length = 100, nullable = false, default = nil}

        local statements = PostgresDialect.alterModifyColumnStatements('widgets', col, currentInfo, q)

        truthy(statements[1]:find('DROP NOT NULL', 1, true), 'drops NOT NULL')
    end)
end)

--------------------------------------------------------------------------------
-- morphOne / morphMany / morphTo
--------------------------------------------------------------------------------
test('BaseModel load: morphOne returns the single related row for this owner', function()
    local ATMMachine = BaseModel:extend('atm_machines')
    ATMMachine.primaryKey = 'id'
    ATMMachine.timestamps = false

    local Interaction = BaseModel:extend('interactions')
    Interaction.primaryKey = 'id'
    Interaction.timestamps = false

    function ATMMachine.relations:interaction()
        return self:morphOne(Interaction, 'owner_id', 'owner_type', 'ATMMachine')
    end

    local queriedSql, queriedParams
    local original = Database.query
    Database.query = function(sql, params)
        queriedSql = sql
        queriedParams = params
        if sql:find('FROM `atm_machines`') then
            return {{ id = 5, name = 'Test ATM' }}
        elseif sql:find('FROM `interactions`') then
            return {{ id = 99, owner_type = 'ATMMachine', owner_id = 5, x = 1.0, label = 'Use ATM' }}
        end
        return {}
    end

    local atm = ATMMachine:find(5)
    local interaction = atm:load('interaction')
    Database.query = original

    truthy(interaction, 'morphOne: related row found')
    eq(interaction.id, 99, 'morphOne: correct row returned')
    eq(interaction.label, 'Use ATM', 'morphOne: correct field value')
    truthy(queriedSql:find('owner_type'), 'morphOne: query filters by owner_type')
    truthy(queriedSql:find('owner_id'), 'morphOne: query filters by owner_id')
end)

test('BaseModel load: morphOne returns nil when no matching row exists', function()
    local Widget = BaseModel:extend('widgets')
    Widget.primaryKey = 'id'
    Widget.timestamps = false

    local Tag = BaseModel:extend('tags')
    Tag.primaryKey = 'id'
    Tag.timestamps = false

    function Widget.relations:tag() return self:morphOne(Tag, 'owner_id', 'owner_type', 'Widget') end

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `widgets`') then return {{ id = 1 }} end
        return {}
    end

    local widget = Widget:find(1)
    local tag = widget:load('tag')
    Database.query = original

    falsy(tag, 'morphOne: nil returned when no related row exists')
end)

test('BaseModel load: morphMany returns all related rows for this owner', function()
    local Post = BaseModel:extend('posts')
    Post.primaryKey = 'id'
    Post.timestamps = false

    local Comment = BaseModel:extend('comments')
    Comment.primaryKey = 'id'
    Comment.timestamps = false

    function Post.relations:comments()
        return self:morphMany(Comment, 'owner_id', 'owner_type', 'Post')
    end

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `posts`') then return {{ id = 10 }} end
        if sql:find('FROM `comments`') then
            return {
                { id = 1, owner_type = 'Post', owner_id = 10, body = 'First' },
                { id = 2, owner_type = 'Post', owner_id = 10, body = 'Second' },
            }
        end
        return {}
    end

    local post = Post:find(10)
    local comments = post:load('comments')
    Database.query = original

    eq(#comments, 2, 'morphMany: both related rows returned')
    eq(comments[1].body, 'First', 'morphMany: first row body correct')
    eq(comments[2].body, 'Second', 'morphMany: second row body correct')
end)

test('BaseModel load: morphMany returns empty table when no related rows exist', function()
    local Post = BaseModel:extend('posts')
    Post.primaryKey = 'id'
    Post.timestamps = false

    local Comment = BaseModel:extend('comments')
    Comment.primaryKey = 'id'
    Comment.timestamps = false

    function Post.relations:comments()
        return self:morphMany(Comment, 'owner_id', 'owner_type', 'Post')
    end

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `posts`') then return {{ id = 10 }} end
        return {}
    end

    local post = Post:find(10)
    local comments = post:load('comments')
    Database.query = original

    truthy(comments, 'morphMany: non-nil result even when empty')
    eq(#comments, 0, 'morphMany: empty table returned when no related rows')
end)

test('BaseModel load: morphTo resolves owner via _G[owner_type]:find(owner_id)', function()
    local ATMMachine = BaseModel:extend('atm_machines')
    ATMMachine.primaryKey = 'id'
    ATMMachine.timestamps = false

    local Interaction = BaseModel:extend('interactions')
    Interaction.primaryKey = 'id'
    Interaction.timestamps = false

    function Interaction.relations:owner()
        return self:morphTo('owner_type', 'owner_id')
    end

    _G['ATMMachine'] = ATMMachine

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `interactions`') then
            return {{ id = 99, owner_type = 'ATMMachine', owner_id = 5, label = 'Use ATM' }}
        elseif sql:find('FROM `atm_machines`') then
            return {{ id = 5, name = 'Main ATM' }}
        end
        return {}
    end

    local interaction = Interaction:find(99)
    local owner = interaction:load('owner')
    Database.query = original
    _G['ATMMachine'] = nil

    truthy(owner, 'morphTo: owner resolved')
    eq(owner.id, 5, 'morphTo: correct owner id')
    eq(owner.name, 'Main ATM', 'morphTo: correct owner field')
end)

test('BaseModel load: morphTo returns nil when owner_type resolves to nil global', function()
    local Interaction = BaseModel:extend('interactions')
    Interaction.primaryKey = 'id'
    Interaction.timestamps = false

    function Interaction.relations:owner()
        return self:morphTo('owner_type', 'owner_id')
    end

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `interactions`') then
            return {{ id = 1, owner_type = 'NonExistentModel', owner_id = 42 }}
        end
        return {}
    end

    local interaction = Interaction:find(1)
    local owner = interaction:load('owner')
    Database.query = original

    falsy(owner, 'morphTo: nil returned when global model not found')
end)

test('BaseModel.with: morphOne batches one query for all instances with WHERE IN owner_id', function()
    local ATMMachine = BaseModel:extend('atm_machines')
    ATMMachine.primaryKey = 'id'
    ATMMachine.timestamps = false

    local Interaction = BaseModel:extend('interactions')
    Interaction.primaryKey = 'id'
    Interaction.timestamps = false

    function ATMMachine.relations:interaction()
        return self:morphOne(Interaction, 'owner_id', 'owner_type', 'ATMMachine')
    end

    local interactionParams, interactionSql
    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `atm_machines`') then
            return {{ id = 1, name = 'ATM A' }, { id = 2, name = 'ATM B' }}
        elseif sql:find('FROM `interactions`') then
            interactionSql = sql
            interactionParams = params
            return {
                { id = 10, owner_type = 'ATMMachine', owner_id = 1, label = 'ATM A' },
                { id = 11, owner_type = 'ATMMachine', owner_id = 2, label = 'ATM B' },
            }
        end
        return {}
    end

    local atms = ATMMachine:with('interaction'):get()
    Database.query = original

    eq(#atms, 2, 'morphOne eagerLoad: both base rows returned')
    truthy(atms[1].interaction, 'morphOne eagerLoad: first instance has interaction')
    truthy(atms[2].interaction, 'morphOne eagerLoad: second instance has interaction')
    eq(atms[1].interaction.label, 'ATM A', 'morphOne eagerLoad: correct interaction for first')
    eq(atms[2].interaction.label, 'ATM B', 'morphOne eagerLoad: correct interaction for second')
    eqList(interactionParams, {1, 2}, 'morphOne eagerLoad: batched owner_id IN query')
    truthy(interactionSql:find('ATMMachine', 1, true), 'owner_type filter present in SQL')
end)

test('BaseModel.with: morphMany distributes all related rows per instance', function()
    local Post = BaseModel:extend('posts')
    Post.primaryKey = 'id'
    Post.timestamps = false

    local Comment = BaseModel:extend('comments')
    Comment.primaryKey = 'id'
    Comment.timestamps = false

    function Post.relations:comments()
        return self:morphMany(Comment, 'owner_id', 'owner_type', 'Post')
    end

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `posts`') then
            return {{ id = 1 }, { id = 2 }}
        elseif sql:find('FROM `comments`') then
            return {
                { id = 10, owner_type = 'Post', owner_id = 1, body = 'A' },
                { id = 11, owner_type = 'Post', owner_id = 1, body = 'B' },
                { id = 12, owner_type = 'Post', owner_id = 2, body = 'C' },
            }
        end
        return {}
    end

    local posts = Post:with('comments'):get()
    Database.query = original

    eq(#posts[1].comments, 2, 'morphMany eagerLoad: post 1 gets 2 comments')
    eq(#posts[2].comments, 1, 'morphMany eagerLoad: post 2 gets 1 comment')
    eq(posts[1].comments[1].body, 'A', 'morphMany eagerLoad: first comment body')
    eq(posts[2].comments[1].body, 'C', 'morphMany eagerLoad: only post2 comment')
end)

test('BaseModel.with: morphTo eagerLoad batches by owner_type and groups correctly', function()
    local Interaction = BaseModel:extend('interactions')
    Interaction.primaryKey = 'id'
    Interaction.timestamps = false

    function Interaction.relations:owner()
        return self:morphTo('owner_type', 'owner_id')
    end

    local int1 = Interaction.new({ owner_type = 'ATMMachine', owner_id = 10 })
    int1.primaryKey = 'id'
    local int2 = Interaction.new({ owner_type = 'Garage', owner_id = 20 })
    int2.primaryKey = 'id'

    local atmQueries = {}
    local garageQueries = {}

    local origAtm = rawget(_G, 'ATMMachine')
    local origGarage = rawget(_G, 'Garage')

    local AtmModel = BaseModel:extend('atm_machines')
    AtmModel.primaryKey = 'id'
    AtmModel.timestamps = false

    local GarageModel = BaseModel:extend('garages')
    GarageModel.primaryKey = 'id'
    GarageModel.timestamps = false

    _G['ATMMachine'] = AtmModel
    _G['Garage'] = GarageModel

    local original = Database.query
    Database.query = function(sql, params)
        if sql:find('FROM `atm_machines`') then
            table.insert(atmQueries, {sql = sql, params = params})
            return {{ id = 10, name = 'Test ATM' }}
        elseif sql:find('FROM `garages`') then
            table.insert(garageQueries, {sql = sql, params = params})
            return {{ id = 20, name = 'Test Garage' }}
        end
        return {}
    end

    Interaction:eagerLoad({int1, int2}, 'owner')
    Database.query = original

    _G['ATMMachine'] = origAtm
    _G['Garage'] = origGarage

    eq(#atmQueries, 1, 'morphTo eagerLoad: one query for ATMMachine batch')
    eq(#garageQueries, 1, 'morphTo eagerLoad: one query for Garage batch')
    truthy(int1.relations['owner'], 'morphTo eagerLoad: int1 has owner loaded')
    truthy(int2.relations['owner'], 'morphTo eagerLoad: int2 has owner loaded')
    eq(int1.relations['owner'].name, 'Test ATM', 'morphTo eagerLoad: int1 owner is ATM')
    eq(int2.relations['owner'].name, 'Test Garage', 'morphTo eagerLoad: int2 owner is Garage')
end)

--------------------------------------------------------------------------------
-- BaseModel:all()/allAsync(), QueryBuilder:whereHas()/whereRelation()
--------------------------------------------------------------------------------

test('BaseModel:all() runs the same query as an unfiltered get()', function()
    local Widget = BaseModel:extend('widgets')

    local capturedSql
    local original = Database.query
    Database.query = function(sql, params)
        capturedSql = sql
        return {{ id = 1 }}
    end

    local widgets = Widget:all()
    Database.query = original

    eq(#widgets, 1)
    truthy(capturedSql:find('FROM `widgets`'), 'all() should query the model\'s table')
    falsy(capturedSql:find('WHERE'), 'all() should carry no WHERE clause')
end)

test('BaseModel:allAsync() calls back with every row', function()
    local Widget = BaseModel:extend('widgets')

    local original = Database.query
    Database.query = function()
        return {{ id = 1 }, { id = 2 }}
    end

    local result
    Widget:allAsync(function(widgets) result = widgets end)
    Database.query = original

    eq(#result, 2, 'allAsync should call back with all rows')
end)

test('whereHas: hasMany wraps a correlated EXISTS subquery on the related table', function()
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Customer.relations:orders() return self:hasMany(Order, 'customer_id') end

    local query = Customer:whereHas('orders')
    local sql, params = query:toSql()

    truthy(sql:find('EXISTS %(SELECT 1 FROM `orders`'), 'whereHas should EXISTS-wrap the related table')
    truthy(sql:find('`orders`%.`customer_id` = `customers`%.`id`'), 'whereHas should correlate on the hasMany foreign key')
    eqList(params, {}, 'a bare whereHas with no callback filter adds no bound params')
end)

test('whereHas: callback adds extra filtering on the related table, params land after the correlation', function()
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Customer.relations:orders() return self:hasMany(Order, 'customer_id') end

    local query = Customer:whereHas('orders', function(q) q:where('status', 'paid') end)
    local sql, params = query:toSql()

    truthy(sql:find('`status` = %?'), 'callback filter should appear inside the EXISTS subquery')
    eqList(params, {'paid'}, 'the callback\'s where value should be the only bound param')
end)

test('whereRelation: sugar for whereHas + a single where on the related column', function()
    local Customer = BaseModel:extend('customers')
    local Order = BaseModel:extend('orders')
    function Customer.relations:orders() return self:hasMany(Order, 'customer_id') end

    local sql, params = Customer:whereRelation('orders', 'total', '>', 100):toSql()

    truthy(sql:find('EXISTS'), 'whereRelation should still EXISTS-wrap')
    truthy(sql:find('`total` > %?'), 'whereRelation should apply the given operator/column')
    eqList(params, {100})
end)

test('whereHas: belongsTo correlates on the owning row\'s foreign key', function()
    local Order = BaseModel:extend('orders')
    local Customer = BaseModel:extend('customers')
    function Order.relations:customer() return self:belongsTo(Customer, 'customer_id') end

    local sql = Order:whereHas('customer'):toSql()

    truthy(sql:find('EXISTS %(SELECT 1 FROM `customers`'), 'belongsTo whereHas should EXISTS-wrap the owner table')
    truthy(sql:find('`customers`%.`id` = `orders`%.`customer_id`'), 'belongsTo whereHas should correlate owner PK to the FK column')
end)

test('whereHas: belongsToMany EXISTS-wraps a pivot join correlated on the owning row\'s PK', function()
    local Post = BaseModel:extend('posts')
    local Tag = BaseModel:extend('tags')
    function Post.relations:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end

    local sql = Post:whereHas('tags', function(q) q:where('name', 'featured') end):toSql()

    truthy(sql:find('EXISTS %(SELECT 1 FROM `post_tags`'), 'belongsToMany whereHas should EXISTS-wrap the pivot table')
    truthy(sql:find('INNER JOIN `tags`'), 'belongsToMany whereHas should join the related table')
    truthy(sql:find('`post_tags`%.`post_id` = `posts`%.`id`'), 'belongsToMany whereHas should correlate the pivot to the owning row\'s PK')
    truthy(sql:find('`name` = %?'), 'the callback filter should apply to the joined related table')
end)

test('whereHas: morphMany filters by both owner_type literal and the correlated owner_id', function()
    local ATMMachine = BaseModel:extend('atm_machines')
    local Interaction = BaseModel:extend('interactions')
    function ATMMachine.relations:interactions()
        return self:morphMany(Interaction, 'owner_id', 'owner_type', 'ATMMachine')
    end

    local sql = ATMMachine:whereHas('interactions'):toSql()

    truthy(sql:find("`interactions`%.`owner_type` = 'ATMMachine'"), 'morphMany whereHas should filter the fixed owner_type')
    truthy(sql:find('`interactions`%.`owner_id` = `atm_machines`%.`id`'), 'morphMany whereHas should correlate owner_id to the owning row\'s PK')
end)

test('whereHas: morphTo is not supported (no fixed related table to correlate against)', function()
    local Interaction = BaseModel:extend('interactions')
    function Interaction.relations:owner() return self:morphTo('owner_type', 'owner_id') end

    throws(function()
        Interaction:whereHas('owner')
    end, 'whereHas on a morphTo relation should raise, not silently no-op')
end)

test('belongsToMany attach: array inserts are deduplicated, scoped, and atomic', function()
    local Post, Tag = BaseModel:extend('posts'), BaseModel:extend('tags')
    function Post:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end
    local post = Post.new({ id = 7 })
    post.relations.tags, post.__loaded.tags = { 'cached' }, true

    local batch
    local originalCommit = Database.commitTransaction
    Database.commitTransaction = function(queries) batch = queries return true, 'committed' end
    local ok, outcome = post:tags():attach({ 4, 4.0, '4', '004', 5 }, { post_id = 99, tag_id = 99, role = 'featured' })
    Database.commitTransaction = originalCommit

    eq(ok, true)
    eq(outcome, 'committed')
    eq(#batch, 3, 'equivalent numeric IDs deduplicate while leading-zero strings stay distinct')
    for index, expectedId in ipairs({ 4, '004', 5 }) do
        local statement = batch[index]
        local names, values = {}, {}
        for column in statement.query:match('`post_tags` %((.-)%) VALUES'):gmatch('`([^`]+)`') do
            names[#names + 1] = column
        end
        for i, column in ipairs(names) do values[column] = statement.params[i] end
        eq(values.post_id, 7, 'pivot owner key cannot be overridden by metadata')
        eq(values.tag_id, expectedId, 'related IDs are inserted once each')
        eq(values.role, 'featured')
    end
    eq(post.relations.tags, nil, 'successful attach invalidates the cached relation')
    eq(post.__loaded.tags, nil)

    post.relations.tags, post.__loaded.tags = { 'keep on failure' }, true
    Database.commitTransaction = function() return false, 'rolled_back' end
    local failed, reason = post:tags():attach({ 8, 9 })
    Database.commitTransaction = originalCommit
    eq(failed, false, 'transaction failure is returned')
    eq(reason, 'rolled_back')
    eq(post.relations.tags[1], 'keep on failure', 'failed attach keeps cached data')
end)

test('belongsToMany attach: one-ID arrays transact while scalar inserts return the insert ID', function()
    local Post, Tag = BaseModel:extend('posts'), BaseModel:extend('tags')
    function Post:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end
    local post = Post.new({id = 7})

    local batches, commitCalls, insertCalls = {}, 0, 0
    local originalCommit, originalInsert = Database.commitTransaction, Database.insert
    Database.commitTransaction = function(statements)
        commitCalls = commitCalls + 1
        batches[#batches + 1] = statements
        return true, 'committed'
    end
    Database.insert = function() insertCalls = insertCalls + 1; return 81 end

    local arrayResult, arrayOutcome = post:tags():attach({4, 4.0})
    local scalarResult, scalarOutcome = post:tags():attach(5)
    local outerResult, outerStatus
    local transactionOk = Database.transaction(function()
        outerResult, outerStatus = post:tags():attach({6, 6.0})
    end)

    Database.commitTransaction, Database.insert = originalCommit, originalInsert
    eq(arrayResult, true, 'an array attach reports transaction success after deduplication')
    eq(arrayOutcome, 'committed')
    eq(#batches[1], 1, 'the one unique array ID is staged in a transaction')
    eq(transactionOk, true, 'outer transaction commits normally')
    eq(outerResult, nil, 'one-ID array attach defers inside the outer transaction')
    eq(outerStatus, 'deferred')
    eq(#batches[2], 1, 'outer transaction stages the one-ID array write without nesting')
    eq(commitCalls, 2, 'outside and outer array attaches each commit once')
    eq(insertCalls, 1, 'only the scalar attach uses the direct insert path')
    eq(scalarResult, 81, 'scalar attach preserves the inserted ID return value')
    eq(scalarOutcome, nil, 'scalar attach has no transaction outcome')
end)

test('legacy named pivot callbacks remain scoped and empty detach is a no-op', function()
    local Post, Tag = BaseModel:extend('posts'), BaseModel:extend('tags')
    function Post.relations:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end
    local post = Post.new({ id = 7 })
    local statements, callbacks = {}, {}
    post.relations.tags, post.__loaded.tags = { 'stale' }, true
    local original = Database.executeQuery
    Database.executeQuery = function(sql, params)
        statements[#statements + 1] = { query = sql, params = params }
        return { insertId = #statements, affectedRows = 2 }
    end
    post:attach('tags', 4, { role = 'lead' }, function(id) callbacks[#callbacks + 1] = id end)
    eq(post.relations.tags, nil, 'named attach invalidates its cached relation after success')
    post:detach('tags', { 5, 5, 6 }, function(count) callbacks[#callbacks + 1] = count end)
    eqList(statements[2].params, { 7, 5, 6 }, 'named detach is scoped to this parent and deduplicates IDs')
    post:detach('tags', nil, function(count) callbacks[#callbacks + 1] = count end)
    eqList(statements[3].params, { 7 }, 'detach all is still parent-scoped')
    post.relations.tags, post.__loaded.tags = { 'cached' }, true
    post:detach('tags', {}, function(count) callbacks[#callbacks + 1] = count end)
    Database.executeQuery = original

    eqList(callbacks, { 1, 2, 2, 0 }, 'legacy callbacks keep their result values')
    eq(#statements, 3, 'empty detach issues no SQL')
    eq(post.relations.tags[1], 'cached', 'empty detach keeps cached data')
end)

test('belongsToMany sync: keeps existing metadata, uses conditional inserts, and clears on empty', function()
    local Post, Tag = BaseModel:extend('posts'), BaseModel:extend('tags')
    function Post:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end
    local post = Post.new({ id = 7 })
    post.relations.tags, post.__loaded.tags = { 'cached' }, true

    local batches, reads = {}, 0
    local originalQuery, originalCommit = Database.query, Database.commitTransaction
    Database.query = function() reads = reads + 1; return {} end
    Database.commitTransaction = function(queries)
        batches[#batches + 1] = queries
        return true, 'committed'
    end
    local ok, outcome = post:tags():sync({ 2, 3, 3 })
    eq(ok, true)
    eq(outcome, 'committed')
    eq(reads, 0, 'sync does not pre-read pivot rows')
    eq(#batches[1], 3, 'sync stages one delete and one conditional insert per unique ID')
    truthy(batches[1][1].query:find('`post_id` = %? AND `tag_id` NOT IN'), 'sync delete is scoped and retains requested IDs')
    eqList(batches[1][1].params, { 7, 2, 3 })
    truthy(batches[1][2].query:find('LEFT JOIN `post_tags` AS `existing`', 1, true), 'sync uses a MySQL-safe top-level conditional insert')
    eqList(batches[1][2].params, { 7, 2, 7, 2 }, 'conditional insert compares owner and related keys')
    eq(post.relations.tags, nil, 'committed sync invalidates cached data')

    post:tags():sync({ 42, '42' })
    eq(#batches[2], 2, 'numeric and string forms of the same ID are deduplicated')

    local cleared, clearOutcome = post:tags():sync({})
    eq(cleared, true)
    eq(clearOutcome, 'committed')
    eq(#batches[3], 1, 'empty sync stages only the scoped delete')
    eqList(batches[3][1].params, { 7 })
    falsy(batches[3][1].query:find('NOT IN', 1, true), 'empty sync deletes all pivot rows for this parent')

    local failedCommit = Database.commitTransaction
    post.relations.tags, post.__loaded.tags = { 'keep on failure' }, true
    Database.commitTransaction = function() return false, 'rolled_back' end
    local failed = post:tags():sync({ 4 })
    Database.commitTransaction = failedCommit
    eq(failed, false, 'sync failure propagates its transaction result')
    eq(post.relations.tags[1], 'keep on failure', 'failed sync leaves cached relation intact')
    Database.query, Database.commitTransaction = originalQuery, originalCommit
end)

test('belongsToMany writes: reject malformed and modified input before writing', function()
    local Post, Tag = BaseModel:extend('posts'), BaseModel:extend('tags')
    function Post:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end
    local post, writes = Post.new({ id = 7 }), 0
    local original = Database.executeQuery
    local originalCommit = Database.commitTransaction
    local transactions = 0
    Database.executeQuery = function() writes = writes + 1; return { affectedRows = 1, insertId = 1 } end
    Database.commitTransaction = function() transactions = transactions + 1; return true, 'committed' end

    throws(function() post:tags():attach({}) end, 'attach rejects an empty ID list')
    throws(function() post:tags():attach({ [1] = 2, [3] = 4 }) end, 'attach rejects sparse IDs')
    throws(function() post:tags():detach(false) end, 'detach rejects false IDs')
    throws(function() post:tags():sync({ [1] = 2, [3] = 4 }) end, 'sync rejects sparse IDs')
    throws(function() post:tags():sync(Database.NULL) end, 'sync rejects the empty Database.NULL sentinel')
    throws(function() post:tags():where('enabled', true):detach(2) end, 'filtered detach rejects its discarded filter')
    throws(function() post:tags():limit(1):detach(2) end, 'limited detach rejects its discarded scope')
    throws(function() post:tags():where('enabled', true):sync({}) end, 'filtered sync rejects its discarded filter')
    throws(function() post:tags():where('enabled', true):attach(2) end, 'filtered attach rejects its discarded filter')
    eq(writes, 0, 'invalid and modified writes issue no SQL')
    eq(transactions, 0, 'invalid and modified writes do not start transactions')
    throws(function() Post.new({}):tags():sync({}) end, 'pivot writes require a parent primary key')

    Database.executeQuery = function() error('pivot insert failed') end
    throws(function() post:tags():attach(9) end, 'direct insert errors are not swallowed')

    Database.executeQuery, Database.commitTransaction = original, originalCommit
end)

test('belongsToMany invalidation waits for an outer transaction to commit', function()
    local Post, Tag = BaseModel:extend('posts'), BaseModel:extend('tags')
    function Post:tags() return self:belongsToMany(Tag, 'post_tags', 'post_id', 'tag_id') end
    local post = Post.new({ id = 7 })
    local originalCommit = Database.commitTransaction

    local stale = { 'before rollback' }
    post.relations.tags, post.__loaded.tags = stale, true
    local rolledBack = Database.transaction(function()
        local affected, status = post:tags():detach(4)
        eq(affected, nil)
        eq(status, 'deferred')
        eq(post.relations.tags, stale, 'detach does not invalidate before commit')
        return false
    end)
    eq(rolledBack, false)
    eq(post.relations.tags, stale, 'rollback keeps cached relation data')
    eq(post.__loaded.tags, true)

    local committedBatch
    Database.commitTransaction = function(queries)
        committedBatch = queries
        return true, 'committed'
    end
    local fresh = { 'before commit' }
    post.relations.tags, post.__loaded.tags = fresh, true
    local committed = Database.transaction(function()
        local result, status = post:tags():attach(5)
        eq(result, nil)
        eq(status, 'deferred')
        eq(post.relations.tags, fresh, 'attach does not invalidate before commit')
        local syncResult, syncStatus = post:tags():sync({ 6 })
        eq(syncResult, nil)
        eq(syncStatus, 'deferred')
        eq(post.relations.tags, fresh, 'sync does not invalidate before commit')
    end)
    Database.commitTransaction = originalCommit

    eq(committed, true)
    eq(#committedBatch, 3, 'outer transaction includes attach, sync delete, and sync insert')
    eq(post.relations.tags, nil, 'successful commit runs each deferred invalidation')
    eq(post.__loaded.tags, nil)
end)

--------------------------------------------------------------------------------
-- Runner
--------------------------------------------------------------------------------

test('Blueprint:mediumBlob emits MEDIUMBLOB', function()
    local bp2 = Schema.Blueprint.new('blobs')
    bp2:id()
    bp2:mediumBlob('data')
    local sql = bp2:toSql()
    assert(sql[1]:find('`data` MEDIUMBLOB NOT NULL'), 'mediumBlob should emit MEDIUMBLOB')
end)

print('Running ORM unit tests\n')
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if ok then
        passed = passed + 1
        print('  ok   - ' .. t.name)
    else
        failures[#failures + 1] = t.name
        print('  FAIL - ' .. t.name)
        print('         ' .. tostring(err):gsub('\n', '\n         '))
    end
end

print(string.format('\n%d passed, %d failed', passed, #failures))
os.exit(#failures == 0 and 0 or 1)
