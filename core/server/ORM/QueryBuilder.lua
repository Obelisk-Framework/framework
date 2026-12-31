--- QueryBuilder - Fluent interface for building SQL queries
--- Inspired by Laravel's Eloquent Query Builder

QueryBuilder = {}
QueryBuilder.__index = QueryBuilder

--- Operators permitted in WHERE / JOIN clauses. A caller-supplied operator
--- outside this set is rejected, so an operator can never smuggle in SQL.
local ALLOWED_OPERATORS = {
    ['='] = true, ['!='] = true, ['<>'] = true,
    ['<'] = true, ['<='] = true, ['>'] = true, ['>='] = true,
    ['LIKE'] = true, ['NOT LIKE'] = true, ['IS'] = true, ['IS NOT'] = true,
}

--- Permitted JOIN types.
local ALLOWED_JOIN_TYPES = {
    INNER = true, LEFT = true, RIGHT = true, FULL = true, CROSS = true,
}

--- Quote a column/table identifier for safe interpolation into SQL.
--- Values are parameterized, but identifiers (table/column names, operators,
--- directions) are interpolated, so they are the injection surface. Accepts a
--- bare identifier ("users"), a qualified one ("k.action_id"), "*" or
--- "table.*". Every part must match [A-Za-z0-9_$]+; anything else (quotes,
--- spaces, parentheses, semicolons, comment markers, ...) throws. That throw
--- is what stops identifier-based SQL injection.
--- @param identifier string
--- @return string quoted
function QueryBuilder.quoteIdentifier(identifier)
    return Database.dialect.quoteIdentifier(identifier)
end

--- Validate a WHERE/JOIN operator against the allowlist.
--- @param operator any
--- @return string normalized upper-cased operator
local function normalizeOperator(operator)
    local op = tostring(operator):upper()
    if not ALLOWED_OPERATORS[op] then
        error('QueryBuilder: illegal operator "' .. tostring(operator) .. '"', 2)
    end
    return op
end

--- Create a new QueryBuilder instance
--- @param tableName string
--- @return QueryBuilder
function QueryBuilder.new(tableName, primaryKey)
    local self = setmetatable({}, QueryBuilder)
    self.tableName = tableName
    self.primaryKey = primaryKey or 'id'
    self.selectColumns = {'*'}
    self.rawSelect = nil
    self.whereConditions = {}
    self.orderByList = {}
    self.limitValue = nil
    self.offsetValue = nil
    self.joins = {}
    self.groupByColumns = {}
    self.havingConditions = {}
    self.params = {}
    self.paramIndex = 1
    self.withPaths = {}
    return self
end

--- Select specific columns
--- @param columns table|string
--- @return QueryBuilder
function QueryBuilder:select(columns)
    if type(columns) == 'string' then
        self.selectColumns = {columns}
    else
        self.selectColumns = columns
    end
    self.rawSelect = nil
    return self
end

--- Set a raw, unquoted SELECT expression (e.g. an aggregate like COUNT(*)).
--- Library-internal only: never pass caller-supplied input here, as it is
--- interpolated verbatim.
--- @param expression string
--- @return QueryBuilder
function QueryBuilder:selectRaw(expression)
    self.rawSelect = expression
    return self
end

--- Record a relation path (single-level or dot-separated) to eager-load
--- after the terminal fetch resolves. Chainable, so multiple calls
--- accumulate multiple independent paths (e.g.
--- `Model:with('a'):with('b')`).
--- @param path string
--- @return QueryBuilder
function QueryBuilder:with(path)
    table.insert(self.withPaths, path)
    return self
end

--- Add a WHERE clause
--- @param column string
--- @param operator string|any If only 2 args, this is the value
--- @param value any Optional value if operator provided
--- @return QueryBuilder
function QueryBuilder:where(column, operator, value)
    if value == nil then
        -- where(column, value) syntax
        value = operator
        operator = '='
    end
    
    table.insert(self.whereConditions, {
        type = 'basic',
        column = column,
        operator = operator,
        value = value,
        boolean = 'AND'
    })
    return self
end

--- Add an OR WHERE clause
--- @param column string
--- @param operator string|any
--- @param value any
--- @return QueryBuilder
function QueryBuilder:orWhere(column, operator, value)
    if value == nil then
        value = operator
        operator = '='
    end
    
    table.insert(self.whereConditions, {
        type = 'basic',
        column = column,
        operator = operator,
        value = value,
        boolean = 'OR'
    })
    return self
end

--- WHERE IN clause
--- @param column string
--- @param values table
--- @return QueryBuilder
function QueryBuilder:whereIn(column, values)
    table.insert(self.whereConditions, {
        type = 'in',
        column = column,
        values = values,
        boolean = 'AND'
    })
    return self
end

--- WHERE clause with a raw SQL fragment (no params; caller is responsible for safety)
--- @param sql string Raw SQL fragment, e.g. "`owner_type` = 'ATMMachine'"
--- @return QueryBuilder
--- @warning The sql fragment is embedded verbatim — never pass user-controlled data.
function QueryBuilder:whereRaw(sql)
    table.insert(self.whereConditions, {
        type = 'raw',
        sql = sql,
        boolean = 'AND'
    })
    return self
end

--- WHERE NULL clause
--- @param column string
--- @return QueryBuilder
function QueryBuilder:whereNull(column)
    table.insert(self.whereConditions, {
        type = 'null',
        column = column,
        boolean = 'AND'
    })
    return self
end

--- WHERE NOT NULL clause
--- @param column string
--- @return QueryBuilder
function QueryBuilder:whereNotNull(column)
    table.insert(self.whereConditions, {
        type = 'notNull',
        column = column,
        boolean = 'AND'
    })
    return self
end

--- Add a WHERE EXISTS clause around a correlated subquery (e.g. one built by
--- whereHas()). The subquery's own SQL and params are embedded as one clause,
--- so its params land in this query's param list at the right position.
--- @param subquery QueryBuilder Must already carry its own correlation condition.
--- @param boolean string|nil 'AND' (default) or 'OR', joining this clause to whatever precedes it.
--- @return QueryBuilder
function QueryBuilder:whereExists(subquery, boolean)
    local sql, params = subquery:toSql()
    table.insert(self.whereConditions, {
        type = 'exists',
        sql = sql,
        subParams = params,
        boolean = boolean or 'AND'
    })
    return self
end

--- One entry per relation type: build(outerModel, relation) returns a
--- QueryBuilder over the related (or pivot) table, already correlated back
--- to `outerModel`'s table via a WHERE clause -- the base that whereHas()
--- wraps in EXISTS(...) and hands to the caller's callback for extra
--- filtering. morphTo has no fixed related table (it varies per row) so it
--- has no entry here.
local WHERE_HAS_BUILDERS = {
    hasOne = function(outerModel, relation)
        local related = relation.relatedModel
        return related:newQuery():selectRaw('1'):whereRaw(
            QueryBuilder.quoteIdentifier(related.table .. '.' .. relation.foreignKey) .. ' = ' ..
            QueryBuilder.quoteIdentifier(outerModel.table .. '.' .. relation.localKey)
        )
    end,
    belongsTo = function(outerModel, relation)
        local related = relation.relatedModel
        return related:newQuery():selectRaw('1'):whereRaw(
            QueryBuilder.quoteIdentifier(related.table .. '.' .. relation.ownerKey) .. ' = ' ..
            QueryBuilder.quoteIdentifier(outerModel.table .. '.' .. relation.foreignKey)
        )
    end,
    belongsToMany = function(outerModel, relation)
        local related = relation.relatedModel
        return QueryBuilder.new(relation.pivotTable):selectRaw('1')
            :join(related.table, related.table .. '.' .. related.primaryKey, '=',
                  relation.pivotTable .. '.' .. relation.relatedPivotKey)
            :whereRaw(
                QueryBuilder.quoteIdentifier(relation.pivotTable .. '.' .. relation.foreignPivotKey) .. ' = ' ..
                QueryBuilder.quoteIdentifier(outerModel.table .. '.' .. outerModel.primaryKey)
            )
    end,
    morphOne = function(outerModel, relation)
        local related = relation.relatedModel
        return related:newQuery():selectRaw('1')
            :whereRaw(
                QueryBuilder.quoteIdentifier(related.table .. '.' .. relation.ownerTypeKey) ..
                " = '" .. relation.ownerTypeValue:gsub("'", "''") .. "'"
            )
            :whereRaw(
                QueryBuilder.quoteIdentifier(related.table .. '.' .. relation.ownerIdKey) .. ' = ' ..
                QueryBuilder.quoteIdentifier(outerModel.table .. '.' .. relation.localKey)
            )
    end,
}
WHERE_HAS_BUILDERS.hasMany = WHERE_HAS_BUILDERS.hasOne
WHERE_HAS_BUILDERS.morphMany = WHERE_HAS_BUILDERS.morphOne

--- Filter rows by the existence of a related row, e.g.
--- `Character:whereHas('vehicles', function(q) q:where('impounded', false) end):get()`.
--- Builds a correlated `EXISTS(...)` subquery from the named relation
--- (declared via `hasOne`/`hasMany`/`belongsTo`/`belongsToMany`/`morphOne`/
--- `morphMany`) and, if given, lets `callback` add further conditions on the
--- related table before it's wrapped in EXISTS.
--- @param relationName string
--- @param callback function|nil Receives the related-table QueryBuilder
--- @return QueryBuilder
function QueryBuilder:whereHas(relationName, callback)
    assert(self.model, "whereHas() requires a query opened off a model, e.g. Model:whereHas(...)")
    local relation = self.model:relation(relationName)
    local build = WHERE_HAS_BUILDERS[relation.type]
    assert(build, ("whereHas: relation type %q not supported (morphTo has no fixed related table)"):format(relation.type))

    local subquery = build(self.model, relation)
    if callback then
        callback(subquery)
    end
    return self:whereExists(subquery)
end

--- Sugar for the common `whereHas(name, function(q) q:where(...) end)` case:
--- filter by both a relation's existence and a condition on its own column.
--- @param relationName string
--- @param column string
--- @param operator string|any If only 3 args, this is the value
--- @param value any
--- @return QueryBuilder
function QueryBuilder:whereRelation(relationName, column, operator, value)
    return self:whereHas(relationName, function(q)
        q:where(column, operator, value)
    end)
end

--- OR-joined variant of whereHas -- same correlated EXISTS subquery, but
--- combined with whatever precedes it via OR instead of AND.
--- @param relationName string
--- @param callback function|nil
--- @return QueryBuilder
function QueryBuilder:orWhereHas(relationName, callback)
    assert(self.model, "orWhereHas() requires a query opened off a model, e.g. Model:orWhereHas(...)")
    local relation = self.model:relation(relationName)
    local build = WHERE_HAS_BUILDERS[relation.type]
    assert(build, ("orWhereHas: relation type %q not supported (morphTo has no fixed related table)"):format(relation.type))

    local subquery = build(self.model, relation)
    if callback then
        callback(subquery)
    end
    return self:whereExists(subquery, 'OR')
end

--- Sugar for whereHas(relationName) with no extra filtering -- "has at least
--- one related row", mirroring Eloquent's bare `has('relation')`.
--- @param relationName string
--- @return QueryBuilder
function QueryBuilder:has(relationName)
    return self:whereHas(relationName)
end

--- Add ORDER BY clause
--- @param column string
--- @param direction string 'ASC' or 'DESC'
--- @return QueryBuilder
function QueryBuilder:orderBy(column, direction)
    direction = direction or 'ASC'
    table.insert(self.orderByList, {column = column, direction = direction:upper()})
    return self
end

--- Set LIMIT
--- @param limit number
--- @return QueryBuilder
function QueryBuilder:limit(limit)
    self.limitValue = limit
    return self
end

--- Set OFFSET
--- @param offset number
--- @return QueryBuilder
function QueryBuilder:offset(offset)
    self.offsetValue = offset
    return self
end

--- Add JOIN clause
--- @param tableName string
--- @param first string
--- @param operator string
--- @param second string
--- @param joinType string 'INNER', 'LEFT', 'RIGHT'
--- @return QueryBuilder
function QueryBuilder:join(tableName, first, operator, second, joinType)
    -- NB: the table/type parameters are named tableName/joinType so they don't
    -- shadow the global `table` library (which broke table.insert here) or the
    -- `type` builtin.
    joinType = joinType or 'INNER'
    table.insert(self.joins, {
        table = tableName,
        first = first,
        operator = operator,
        second = second,
        type = joinType
    })
    return self
end

--- Add LEFT JOIN
--- @param tableName string
--- @param first string
--- @param operator string
--- @param second string
--- @return QueryBuilder
function QueryBuilder:leftJoin(tableName, first, operator, second)
    return self:join(tableName, first, operator, second, 'LEFT')
end

--- Add GROUP BY
--- @param columns table|string
--- @return QueryBuilder
function QueryBuilder:groupBy(columns)
    if type(columns) == 'string' then
        table.insert(self.groupByColumns, columns)
    else
        for _, col in ipairs(columns) do
            table.insert(self.groupByColumns, col)
        end
    end
    return self
end

--- Build the WHERE clause SQL
--- @return string SQL fragment
function QueryBuilder:buildWhereClause()
    if #self.whereConditions == 0 then
        return ''
    end
    
    local clauses = {}
    
    for i, condition in ipairs(self.whereConditions) do
        local clause = ''
        
        if i > 1 then
            -- clauses are joined with a single space below, so only a trailing
            -- space is needed here (a leading one produced doubled spaces).
            clause = clause .. condition.boolean .. ' '
        end
        
        if condition.type == 'basic' then
            clause = clause .. QueryBuilder.quoteIdentifier(condition.column) .. ' ' ..
                     normalizeOperator(condition.operator) .. ' ?'
            table.insert(self.params, condition.value)
        elseif condition.type == 'in' then
            local placeholders = {}
            for _, val in ipairs(condition.values) do
                table.insert(placeholders, '?')
                table.insert(self.params, val)
            end
            clause = clause .. QueryBuilder.quoteIdentifier(condition.column) ..
                     ' IN (' .. table.concat(placeholders, ', ') .. ')'
        elseif condition.type == 'null' then
            clause = clause .. QueryBuilder.quoteIdentifier(condition.column) .. ' IS NULL'
        elseif condition.type == 'notNull' then
            clause = clause .. QueryBuilder.quoteIdentifier(condition.column) .. ' IS NOT NULL'
        elseif condition.type == 'raw' then
            clause = clause .. condition.sql
        elseif condition.type == 'exists' then
            clause = clause .. 'EXISTS (' .. condition.sql .. ')'
            for _, subParam in ipairs(condition.subParams) do
                table.insert(self.params, subParam)
            end
        end
        
        table.insert(clauses, clause)
    end
    
    return 'WHERE ' .. table.concat(clauses, ' ')
end

--- Build the ORDER BY clause
--- @return string
function QueryBuilder:buildOrderByClause()
    if #self.orderByList == 0 then
        return ''
    end
    
    local clauses = {}
    for _, order in ipairs(self.orderByList) do
        local direction = tostring(order.direction):upper()
        if direction ~= 'ASC' and direction ~= 'DESC' then
            error('QueryBuilder: illegal order direction "' .. tostring(order.direction) .. '"', 2)
        end
        table.insert(clauses, QueryBuilder.quoteIdentifier(order.column) .. ' ' .. direction)
    end

    return 'ORDER BY ' .. table.concat(clauses, ', ')
end

--- Build the LIMIT/OFFSET clause
--- @return string
function QueryBuilder:buildLimitClause()
    local clause = ''
    
    if self.limitValue ~= nil then
        local n = tonumber(self.limitValue)
        if not n then error('QueryBuilder: LIMIT must be numeric', 2) end
        clause = 'LIMIT ' .. math.floor(n)
    end

    if self.offsetValue ~= nil then
        local n = tonumber(self.offsetValue)
        if not n then error('QueryBuilder: OFFSET must be numeric', 2) end
        clause = clause .. ' OFFSET ' .. math.floor(n)
    end

    return clause
end

--- Build the JOIN clause
--- @return string
function QueryBuilder:buildJoinClause()
    if #self.joins == 0 then
        return ''
    end
    
    local clauses = {}
    for _, join in ipairs(self.joins) do
        local joinType = tostring(join.type):upper()
        if not ALLOWED_JOIN_TYPES[joinType] then
            error('QueryBuilder: illegal join type "' .. tostring(join.type) .. '"', 2)
        end
        local clause = joinType .. ' JOIN ' .. QueryBuilder.quoteIdentifier(join.table) .. ' ON ' ..
                      QueryBuilder.quoteIdentifier(join.first) .. ' ' .. normalizeOperator(join.operator) ..
                      ' ' .. QueryBuilder.quoteIdentifier(join.second)
        table.insert(clauses, clause)
    end
    
    return table.concat(clauses, ' ')
end

--- Build the SELECT column list.
--- A rawSelect expression (set via selectRaw, e.g. COUNT(*)) is emitted as-is;
--- otherwise every column is quoted/validated as an identifier.
--- @return string
function QueryBuilder:buildSelectClause()
    if self.rawSelect then
        return self.rawSelect
    end

    local columns = {}
    for _, col in ipairs(self.selectColumns) do
        table.insert(columns, QueryBuilder.quoteIdentifier(col))
    end
    return table.concat(columns, ', ')
end

--- Build complete SELECT query
--- @return string, table SQL and parameters
function QueryBuilder:toSql()
    self.params = {} -- Reset params

    local sql = 'SELECT ' .. self:buildSelectClause() ..
                ' FROM ' .. QueryBuilder.quoteIdentifier(self.tableName)

    local joinClause = self:buildJoinClause()
    if joinClause ~= '' then
        sql = sql .. ' ' .. joinClause
    end
    
    local whereClause = self:buildWhereClause()
    if whereClause ~= '' then
        sql = sql .. ' ' .. whereClause
    end
    
    if #self.groupByColumns > 0 then
        local grouped = {}
        for _, col in ipairs(self.groupByColumns) do
            table.insert(grouped, QueryBuilder.quoteIdentifier(col))
        end
        sql = sql .. ' GROUP BY ' .. table.concat(grouped, ', ')
    end
    
    local orderByClause = self:buildOrderByClause()
    if orderByClause ~= '' then
        sql = sql .. ' ' .. orderByClause
    end
    
    local limitClause = self:buildLimitClause()
    if limitClause ~= '' then
        sql = sql .. ' ' .. limitClause
    end
    
    return sql, self.params
end

--- Execute the query synchronously
--- @return table Results (raw rows, or model instances if opened via a BaseModel)
function QueryBuilder:get()
    local sql, params = self:toSql()
    local results = Database.query(sql, params)
    if not self.model then
        return type(results) == 'table' and Collection.new(results) or results
    end
    local models = {}
    for _, result in ipairs(results) do
        table.insert(models, self.model:newFromQuery(result))
    end
    if #self.withPaths > 0 then
        for _, path in ipairs(self.withPaths) do
            self.model:eagerLoad(models, path)
        end
    end
    return Collection.new(models)
end

--- Compatibility alias for plugins that still call the older explicit sync
--- name. QueryBuilder:get() has always been synchronous; new code should use
--- get() and async callers should use getAsync().
--- @return table
function QueryBuilder:getSync()
    return self:get()
end

--- Execute the query and return results (async)
--- @param callback function
function QueryBuilder:getAsync(callback)
    Database.runAsync(function() return self:get() end, callback)
end

--- Get first result synchronously
--- @return table|nil
function QueryBuilder:first()
    self:limit(1)
    local results = self:get()
    return results[1]
end

--- Get first result (async)
--- @param callback function
function QueryBuilder:firstAsync(callback)
    Database.runAsync(function() return self:first() end, callback)
end

--- Get first result synchronously, or invoke a fallback if none is found.
--- NOTE: `callback` here is a fallback-value function (Laravel's `firstOr`
--- convention), not a completion callback -- unlike every `...Async` method
--- in this file, `firstOr` is itself synchronous. There is no `firstOrAsync`.
--- @param callback function Called (and its return value returned) when no row matches
--- @return any The found row, or the fallback's return value
function QueryBuilder:firstOr(callback)
    local result = self:first()
    if result then
        return result
    end
    return callback()
end

--- Count synchronously
--- @return number
function QueryBuilder:count()
    local originalRaw = self.rawSelect
    self:selectRaw('COUNT(*) as count')

    local result = self:first()
    self.rawSelect = originalRaw

    return tonumber(result and result.count) or 0
end

--- Count results (async)
--- @param callback function
function QueryBuilder:countAsync(callback)
    Database.runAsync(function() return self:count() end, callback)
end

local function prepareInsertData(self, data)
    if type(data) ~= 'table' then
        error('QueryBuilder:insert expects a data table', 3)
    end

    local prepared = {}
    for column, value in pairs(data) do
        prepared[column] = value
    end

    local primaryKeyKind = Database.getPrimaryKeyKind(self.tableName, self.primaryKey)
    if primaryKeyKind == 'uuid' then
        local id = prepared[self.primaryKey]
        if id == nil then
            if type(UUID) ~= 'table' or type(UUID.generate) ~= 'function' then
                error('QueryBuilder: UUID generator is not loaded', 3)
            end
            id = UUID.generate()
            prepared[self.primaryKey] = id
        elseif type(UUID) ~= 'table' or type(UUID.isValid) ~= 'function' or not UUID.isValid(id) then
            error('QueryBuilder: supplied UUID primary key is invalid', 3)
        end
        return prepared, id, primaryKeyKind
    end

    return prepared, prepared[self.primaryKey], primaryKeyKind
end

local function requireOneInsertRow(affectedRows)
    if tonumber(affectedRows) ~= 1 then
        error(('[QueryBuilder] insert expected one affected row, got %s'):
            format(tostring(affectedRows)), 3)
    end
    return 1
end

--- Insert data (sync). UUID primary keys are generated in Lua/JS and bound
--- into the statement so MySQL and Postgres follow the same write path.
--- @param data table Key-value pairs
--- @return number|string|nil insertId
function QueryBuilder:insert(data)
    local prepared, id, primaryKeyKind = prepareInsertData(self, data)
    if primaryKeyKind == 'uuid' then
        local sql, values = self:buildInsertSql(prepared, false)
        requireOneInsertRow(Database.update(sql, values))
        return id
    end

    local sql, values = self:buildInsertSql(prepared)
    local insertId, affectedRows = Database.insert(sql, values)
    if primaryKeyKind == 'integer' and insertId == nil then
        error('[QueryBuilder] database did not return the generated primary key', 2)
    end
    if affectedRows ~= nil then requireOneInsertRow(affectedRows) end
    return insertId
end

--- Insert data (async). Callback receives (insertId, error).
--- @param data table Key-value pairs
--- @param callback function|nil
function QueryBuilder:insertAsync(data, callback)
    Database.runAsync(function()
        local ok, insertId = pcall(function() return self:insert(data) end)
        if callback then
            if ok then callback(insertId) else callback(nil, insertId) end
        elseif not ok then
            error(insertId, 0)
        end
    end)
end

--- Build the INSERT SQL + values.
--- @param data table
--- @param includeReturning boolean|nil Set false when the caller already has the primary key.
--- @return string sql, table values
function QueryBuilder:buildInsertSql(data, includeReturning)
    local columns = {}
    local placeholders = {}
    local values = {}

    for column, value in pairs(data) do
        table.insert(columns, QueryBuilder.quoteIdentifier(column))
        table.insert(placeholders, '?')
        table.insert(values, value)
    end

    local sql = 'INSERT INTO ' .. QueryBuilder.quoteIdentifier(self.tableName) ..
                ' (' .. table.concat(columns, ', ') .. ') VALUES (' ..
                table.concat(placeholders, ', ') .. ')'
    if includeReturning ~= false and Database.getPrimaryKeyKind(self.tableName, self.primaryKey) == 'integer' then
        sql = sql .. Database.dialect.insertReturningClause(self.primaryKey)
    end

    return sql, values
end

--- Update data (sync)
--- @param data table Key-value pairs
--- @return number affectedRows
function QueryBuilder:update(data)
    local sql, values = self:buildUpdateSql(data)
    return Database.update(sql, values)
end

--- Update data (async)
--- @param data table Key-value pairs
--- @param callback function Receives affectedRows
function QueryBuilder:updateAsync(data, callback)
    Database.runAsync(function() return self:update(data) end, callback)
end

--- Build the UPDATE SQL + values, shared by update()/updateAsync()
--- @param data table
--- @return string sql, table values
function QueryBuilder:buildUpdateSql(data)
    local setClauses = {}
    local values = {}

    for column, value in pairs(data) do
        if value == Database.NULL then
            table.insert(setClauses, QueryBuilder.quoteIdentifier(column) .. ' = NULL')
        else
            table.insert(setClauses, QueryBuilder.quoteIdentifier(column) .. ' = ?')
            table.insert(values, value)
        end
    end

    local sql = 'UPDATE ' .. QueryBuilder.quoteIdentifier(self.tableName) .. ' SET ' .. table.concat(setClauses, ', ')

    local whereClause = self:buildWhereClause()
    if whereClause ~= '' then
        sql = sql .. ' ' .. whereClause
        for _, param in ipairs(self.params) do
            table.insert(values, param)
        end
    end

    return sql, values
end

--- Delete records (sync)
--- @return number affectedRows
function QueryBuilder:delete()
    local sql = self:buildDeleteSql()
    return Database.update(sql, self.params)
end

--- Delete records (async)
--- @param callback function
function QueryBuilder:deleteAsync(callback)
    Database.runAsync(function() return self:delete() end, callback)
end

--- Build the DELETE SQL, shared by delete()/deleteAsync()
--- @return string sql
function QueryBuilder:buildDeleteSql()
    local sql = 'DELETE FROM ' .. QueryBuilder.quoteIdentifier(self.tableName)

    local whereClause = self:buildWhereClause()
    if whereClause ~= '' then
        sql = sql .. ' ' .. whereClause
    end

    return sql
end

--- Paginate results
--- Named with the Async suffix (unlike every other bare-named QueryBuilder
--- method) because it is callback-only internally -- it drives count()/get()
--- via their Async forms and never returns synchronously, so a bare
--- `paginate` name would violate the "bare = sync" convention.
--- @param page number
--- @param perPage number
--- @param callback function Receives {data, total, lastPage, currentPage}
function QueryBuilder:paginateAsync(page, perPage, callback)
    page = page or 1
    perPage = perPage or 15
    
    -- First get total count
    self:countAsync(function(total)
        local lastPage = math.ceil(total / perPage)
        local offset = (page - 1) * perPage
        
        -- Now get the actual data
        self:limit(perPage):offset(offset):getAsync(function(data)
            callback({
                data = data,
                total = total,
                perPage = perPage,
                currentPage = page,
                lastPage = lastPage
            })
        end)
    end)
end

return QueryBuilder
