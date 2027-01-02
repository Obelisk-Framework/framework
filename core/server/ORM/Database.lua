--- Database Manager - thin layer over a MySQL connector resource.
--- A real connector (oxmysql / ghmattimysql / mysql-async / oblsk_connector)
--- is REQUIRED; there is no in-memory fallback. If none is present the
--- framework fails fast rather than silently pretending to persist data.
Database = {}

--- Sentinel value for QueryBuilder:update({ column = Database.NULL }) to
--- express "set this column to SQL NULL". Lua tables can never store a
--- key whose value is literal `nil` (a table constructor with a nil
--- value simply omits the key), so a real value is needed to represent
--- "set to NULL" through an update() data table.
Database.NULL = setmetatable({}, { __tostring = function() return 'NULL' end })

Database.ready = false
Database.connector = nil -- name of the detected connector resource
Database.config = {
    host = 'mariadb',
    port = 3306,
    user = 'obelisk',
    password = 'obelisk_password',
    database = 'fivem',
    charset = 'utf8mb4'
}
Database.debug = false

-- Transaction context belongs to the current coroutine. FiveM server threads
-- can yield while another thread performs unrelated database work, so a single
-- global `currentTransaction` would let one transaction capture another's SQL.
local activeTransactions = setmetatable({}, { __mode = 'k' })

local function currentTransaction()
    return activeTransactions[coroutine.running()]
end

--- Whether this coroutine is currently running a Database.transaction.
function Database.inTransaction()
    return currentTransaction() ~= nil
end

local function safeString(value)
    local ok, result = pcall(tostring, value)
    if ok then return result end
    return '<unprintable error>'
end

local function failCurrentTransaction(context, reason)
    if context then
        context.abortReason = context.abortReason or safeString(reason)
    end
end

--- Mark the current transaction for rollback when a guarded operation fails.
--- Used by ORM instance methods that reject unsafe state changes.
function Database.abortCurrentTransaction(reason)
    failCurrentTransaction(currentTransaction(), reason)
end

local function transactionError(message, level)
    failCurrentTransaction(currentTransaction(), message)
    error(message, level or 2)
end

--- Run a callback only after the current transaction commits successfully.
--- @param callback function
function Database.afterCommit(callback)
    local context = currentTransaction()
    if not context then
        error('[Database] afterCommit requires an active Database.transaction.', 2)
    end
    if type(callback) ~= 'function' then
        transactionError('[Database] afterCommit requires a function.', 2)
    end
    table.insert(context.afterCommit, callback)
end

local function runAfterCommit(context)
    for _, callback in ipairs(context.afterCommit) do
        local ok, err = pcall(callback)
        if not ok then
            print('[Database] After-commit callback failed: ' .. safeString(err))
        end
    end
end

-- Default dialect: MySQL, matching Database.config's default host/port. Real
-- driver selection (from db_driver convar or connection-string scheme)
-- happens in Database.init(); this default lets QueryBuilder/Schema build
-- correct SQL even before init() runs (e.g. in unit tests).
Database.dialect = Dialects.resolve('mysql')

--- MySQL connector resources, in order of preference.
local CONNECTORS = { 'oblsk_connector', 'oxmysql', 'ghmattimysql', 'mysql-async' }

local function percentDecode(value)
    return (value:gsub('%%(%x%x)', function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

--- Parse a MySQL/Postgres connection string
--- Format: mysql://user:password@host:port/database
--- @param connectionString string
--- @return table config
function Database.parseConnectionString(connectionString)
    local config = {}

    local scheme, remainder = connectionString:match('^([%a][%w+%.%-]*)://(.+)$')
    local userPass, hostPath
    if remainder then
        userPass, hostPath = remainder:match('^([^@]+)@(.+)$')
    end
    if scheme and userPass and hostPath then
        config.driver = (scheme == 'postgres' or scheme == 'postgresql') and 'postgres' or 'mysql'
    end

    if userPass then
        local user, password = userPass:match('^([^:]+):(.*)$')
        if user then
            config.user = percentDecode(user)
            config.password = percentDecode(password)
        end
    end

    if hostPath then
        local hostPort, database = hostPath:match('([^/]+)/(.+)')
        if hostPort then
            local host, port = hostPort:match('([^:]+):?(%d*)')
            config.host = host
            config.port = tonumber(port) or (config.driver == 'postgres' and 5432 or 3306)
            config.database = database
        end
    end

    return config
end

--- Detect the explicitly configured resource or the first available MySQL connector.
--- @param configuredConnector string|nil Explicit db_connector resource name
--- @return string|nil connector resource name, or nil if none is started
function Database.detectConnector(configuredConnector)
    configuredConnector = configuredConnector or GetConvar('db_connector', '')
    if configuredConnector ~= '' then
        -- An explicit connector is an operator choice. Do not silently switch
        -- to another installed resource if it is unavailable.
        if GetResourceState(configuredConnector) == 'started' then
            return configuredConnector
        end
        return nil
    end

    for _, name in ipairs(CONNECTORS) do
        if GetResourceState(name) == 'started' then
            return name
        end
    end
    return nil
end

--- Initialize database.
--- @return boolean available True if a connector was found; false means the
--- framework must not continue (there is no in-memory fallback).
function Database.init()
    -- `ready` means application schema/bootstrap are complete, not merely
    -- that a connector resource was detected. Migrations use `connector`
    -- directly while dependent module/plugin threads wait on `isReady()`.
    Database.ready = false
    Database.connector = nil

    local connectionString = GetConvar('mysql_connection_string', '')
    Database.debug = GetConvarInt('db_debug', 0) == 1

    if connectionString ~= '' then
        local parsed = Database.parseConnectionString(connectionString)
        for k, v in pairs(parsed) do
            -- driver is deliberately excluded here: the sibling oblsk_connector
            -- resource (a separate process/repo) has no visibility into this
            -- connection string and resolves its own driver purely from the
            -- db_driver convar. If core also inferred a driver from the
            -- connection-string scheme, the two sides could silently disagree
            -- (e.g. core generates Postgres SQL while the connector's sidecar
            -- stays on a MySQL pool). So db_driver is the ONLY source of truth
            -- for Database.config.driver, matching the connector exactly.
            if k ~= 'driver' and (k == 'password' or (v and v ~= '')) then
                Database.config[k] = v
            end
        end
    end

    -- db_driver convar is the sole source of truth for the driver; defaults
    -- to mysql when unset. See the comment above the connection-string merge
    -- for why the connection-string scheme is deliberately NOT consulted.
    local driverConvar = GetConvar('db_driver', '')
    if driverConvar ~= '' then
        Database.config.driver = driverConvar
    end
    Database.config.driver = Database.config.driver or 'mysql'
    Database.dialect = Dialects.resolve(Database.config.driver)

    local configuredConnector = GetConvar('db_connector', '') or ''
    Database.connector = Database.detectConnector(configuredConnector)

    if not Database.connector then
        if configuredConnector ~= '' then
            print('[Database] FATAL: configured db_connector "' .. configuredConnector .. '" is not started; automatic connector detection is disabled.')
            return false
        end
        print('[Database] ============================================================')
        print('[Database] FATAL: No MySQL connector resource found.')
        print('[Database] Obelisk requires a database and has no in-memory fallback.')
        print('[Database] Start one of these BEFORE obelisk in your server.cfg:')
        print('[Database]   ensure oxmysql        (recommended)')
        print('[Database]   ensure ghmattimysql')
        print('[Database]   ensure mysql-async')
        print('[Database]   ensure oblsk_connector')
        print('[Database] ============================================================')
        return false
    end

    if Database.connector == 'oblsk_connector' then
        local success, ready = pcall(function()
            return exports.oblsk_connector:isReady()
        end)
        if not success or ready ~= true then
            Database.connector = nil
            print('[Database] FATAL: oblsk_connector is started but its authenticated local sidecar is not ready.')
            print('[Database] Check oblsk_connector_token and the sidecar process, then restart the resource.')
            return false
        end
    end

    if Database.config.driver == 'postgres' and Database.connector ~= 'oblsk_connector' then
        local detectedConnector = Database.connector
        Database.connector = nil
        print('[Database] ============================================================')
        print('[Database] FATAL: db_driver "postgres" requires oblsk_connector.')
        print('[Database] Connector "' .. tostring(detectedConnector) .. '" only speaks MySQL.')
        print('[Database] Start oblsk_connector instead, or set db_driver back to mysql.')
        print('[Database] ============================================================')
        return false
    end

    print('[Database] Connector available for migrations (connector: ' .. Database.connector .. ', driver: ' .. Database.config.driver .. ')')
    print('[Database] Config: ' .. Database.config.user .. '@' .. Database.config.host .. ':' .. Database.config.port .. '/' .. Database.config.database)

    return true
end

--- Release application work after migrations and core boot setup succeed.
--- The connector remains usable by migrations before this point.
--- @return boolean
function Database.markReady()
    if not Database.connector then
        return false
    end
    if Database.ready then
        return true
    end

    Database.ready = true
    return true
end

--- Execute query synchronously
--- @param query string SQL query
--- @param params table Parameters
--- @return table result
function Database.query(query, params)
    params = params or {}
    return Database.executeQuery(query, params)
end

--- Run a synchronous-looking operation in a yieldable runtime thread.
--- Connector calls already await asynchronous I/O; callback APIs only need
--- this scheduling boundary, not a second implementation of the operation.
--- @param operation function
--- @param callback function|nil Receives the operation's result
function Database.runAsync(operation, callback)
    if currentTransaction() then
        transactionError('[Database] Asynchronous operations are not supported inside Database.transaction.', 2)
    end
    Citizen.CreateThread(function()
        local result = operation()
        if callback then
            callback(result)
        end
    end)
end

--- Execute query asynchronously
--- @param query string SQL query
--- @param params table Parameters
--- @param callback function Callback function
function Database.queryAsync(query, params, callback)
    Database.runAsync(function() return Database.query(query, params) end, callback)
end

--- Insert query sync
--- @param query string SQL query
--- @param params table Parameters
--- @return number insertId
function Database.insert(query, params)
    params = params or {}
    local result = Database.executeQuery(query, params)
    return result and result.insertId or 0
end

--- Insert query async
--- @param query string SQL query
--- @param params table Parameters
--- @param callback function Callback with insertId
function Database.insertAsync(query, params, callback)
    Database.runAsync(function() return Database.insert(query, params) end, callback)
end

--- Update query sync
--- @param query string SQL query
--- @param params table Parameters
--- @param options table|nil Transaction options, including expectedAffectedRows
--- @return number|nil affectedRows, nil while a batch transaction is deferred
--- @return string|nil 'deferred' when the write is queued for native batch commit
function Database.update(query, params, options)
    params = params or {}

    local context = currentTransaction()
    if context and context.mode == 'batch' then
        if context.abortReason then
            error('[Database] Transaction is marked for rollback: ' .. context.abortReason, 2)
        end
        context.batch:add(query, params, options)
        return nil, 'deferred'
    end
    if not context and options and options.expectedAffectedRows ~= nil then
        error('[Database] expectedAffectedRows requires an active Database.transaction.', 2)
    end

    local result = Database.executeQuery(query, params)
    local affectedRows = result and result.affectedRows or 0
    if context and options and options.expectedAffectedRows ~= nil and affectedRows ~= options.expectedAffectedRows then
        transactionError(('[Database] expected %s affected rows but got %s.'):format(
            tostring(options.expectedAffectedRows), tostring(affectedRows)), 2)
    end
    return affectedRows
end

--- Update query async
--- @param query string SQL query
--- @param params table Parameters
--- @param callback function Callback with affectedRows
function Database.updateAsync(query, params, callback)
    Database.runAsync(function() return Database.update(query, params) end, callback)
end

--- Delete query sync (alias for update)
--- @param query string SQL query
--- @param params table Parameters
--- @param options table|nil Transaction options, including expectedAffectedRows
--- @return number affectedRows
function Database.delete(query, params, options)
    return Database.update(query, params, options)
end

--- Delete query async (alias for update)
function Database.deleteAsync(query, params, callback)
    Database.updateAsync(query, params, callback)
end

--- Execute raw query sync
function Database.execute(query, params)
    return Database.query(query, params)
end

--- Execute raw query async
function Database.executeAsync(query, params, callback)
    Database.queryAsync(query, params, callback)
end

--- Prepare query (replace ? with values)
--- @param query string Query with ? placeholders
--- @param params table Parameters
--- @return string preparedQuery
function Database.prepareQuery(query, params)
    if not params or #params == 0 then
        return query
    end
    
    -- Substitute each ? placeholder left-to-right with its escaped value.
    -- A function replacement is used deliberately: the returned value is
    -- inserted literally, so a '%' inside a value is not misinterpreted as a
    -- gsub capture reference, and a '?' inside an already-substituted value is
    -- never re-scanned (both were bugs with the previous one-at-a-time gsub).
    local index = 0
    local prepared = query:gsub('?', function()
        index = index + 1
        if index > #params then
            return '?'
        end
        return Database.escape(params[index])
    end)

    if Database.debug then
        print('[Database] Query: ' .. prepared)
    end

    return prepared
end

--- Execute a query against the detected MySQL connector.
--- oxmysql, ghmattimysql, oblsk_connector, and a configured custom connector
--- receive the raw query and params array through executeSync(). mysql-async
--- receives a string built by prepareQuery(), which escapes every value via
--- Database.escape(). There is no in-memory fallback: if no connector is
--- available this errors rather than silently losing data.
--- @param query string SQL query
--- @param params table Parameters
--- @return table result
function Database.executeQuery(query, params)
    params = params or {}

    if Database.debug then
        print('[Database] SQL: ' .. query)
    end

    local context = currentTransaction()
    if context and context.abortReason then
        error('[Database] Transaction is marked for rollback: ' .. context.abortReason, 2)
    end

    if context then
        if context.mode == 'batch' then
            transactionError('[Database] Reads and immediate inserts require connector session exports; use tx:add or query-builder update/delete.', 2)
        end
        local ok, result = pcall(function()
            return context.connector:executeSync(query, params, context.id)
        end)
        if not ok then
            failCurrentTransaction(context, result)
            error(result, 2)
        end
        return result
    end

    local connector = Database.connector
    if not connector then
        error('[Database] No MySQL connector available (Database.init must succeed first)', 2)
    end

    if connector == 'mysql-async' then
        return exports['mysql-async']:mysql_fetch_all_sync(Database.prepareQuery(query, params))
    end
    return exports[connector]:executeSync(query, params)
end

--- Create a batch transaction accumulator for Database.commitTransaction().
--- @return table tx
function Database.newTransaction()
    local tx = { queries = {} }

    --- Queue a raw statement for the batch transaction API.
    --- @param query string
    --- @param params table|nil
    --- @param options table|nil Optional transaction invariants
    --- @return table tx (chainable)
    function tx:add(query, params, options)
        table.insert(self.queries, {
            query = query,
            params = params or {},
            expectedAffectedRows = options and options.expectedAffectedRows,
        })
        return self
    end

    return tx
end

local function newSessionTransaction(context)
    local tx = {}
    function tx:add(query, params, options)
        if currentTransaction() ~= context then
            error('[Database] tx:add requires the active Database.transaction callback.', 2)
        end
        Database.update(query, params or {}, options)
        return self
    end
    return tx
end

--- Run a synchronous callback on a native connector transaction. Connectors
--- with session exports support interactive reads and writes; batch-only
--- connectors support tx:add and queued query-builder updates/deletes.
---
--- Usage:
---   Database.transaction(function()
---     local account = Account:find(id)
---     if account.balance < cost then return false end
---     account:update({ balance = account.balance - cost })
---   end)
---
--- @param callback function Receives the transaction handle (tx)
--- @return boolean success
--- @return 'committed'|'rolled_back'|'not_started'|'unsupported' outcome (unknown outcomes throw)
function Database.transaction(callback)
    if type(callback) ~= 'function' then
        return false, 'not_started'
    end

    local key = coroutine.running()
    local parent = activeTransactions[key]
    if parent then
        parent.abortReason = parent.abortReason or 'nested Database.transaction is not supported'
        return false, 'not_started'
    end

    local resName = Database.connector
    if not resName then
        return false, 'unsupported'
    end

    local connectorLookupOk, connector = pcall(function()
        return exports[resName]
    end)
    if not connectorLookupOk or not connector then
        return false, 'unsupported'
    end

    local beginTransactionSync, finishTransactionSync, executeSync
    if resName == 'oblsk_connector' then
        local sessionLookupOk
        sessionLookupOk, beginTransactionSync, finishTransactionSync, executeSync = pcall(function()
            return connector.beginTransactionSync, connector.finishTransactionSync, connector.executeSync
        end)
        if not sessionLookupOk then
            beginTransactionSync, finishTransactionSync, executeSync = nil, nil, nil
        end
    end

    local context
    local hasSession = type(beginTransactionSync) == 'function'
        and type(finishTransactionSync) == 'function' and type(executeSync) == 'function'
    if hasSession then
        local beginOk, id, beginOutcome = pcall(function()
            return beginTransactionSync(connector)
        end)
        if not beginOk then
            error('[Database] Transaction start outcome unknown; callback was not run: ' .. safeString(id), 2)
        end
        if id == nil and beginOutcome == 'not_started' then
            return false, 'not_started'
        end
        if type(id) ~= 'string' or id == '' then
            error('[Database] Transaction start outcome unknown; connector returned no usable session id.', 2)
        end

        context = {
            mode = 'session',
            connector = connector,
            id = id,
            afterCommit = {},
        }
    else
        local batchLookupOk, transactionSync = pcall(function()
            return connector.transactionSync
        end)
        if not batchLookupOk or type(transactionSync) ~= 'function' then
            return false, 'unsupported'
        end

        context = { mode = 'batch', afterCommit = {}, batch = Database.newTransaction() }
        context.queries = context.batch.queries
    end

    context.tx = newSessionTransaction(context)
    activeTransactions[key] = context
    local callbackOk, callbackResult = pcall(callback, context.tx)
    activeTransactions[key] = nil

    local shouldCommit = callbackOk and not context.abortReason and callbackResult ~= false
    if not callbackOk then
        failCurrentTransaction(context, callbackResult)
        print('[Database] Transaction aborted: ' .. safeString(callbackResult))
    elseif context.abortReason then
        print('[Database] Transaction aborted: ' .. context.abortReason)
    end

    if context.mode == 'session' then
        local finishOk, finished, outcome = pcall(function()
            return finishTransactionSync(connector, context.id, shouldCommit)
        end)
        if not finishOk then
            error('[Database] Transaction outcome unknown; do not retry automatically: ' .. safeString(finished), 2)
        end

        if shouldCommit and finished == true and outcome == 'committed' then
            runAfterCommit(context)
            return true, 'committed'
        end
        if finished == false and outcome == 'rolled_back' then
            return false, 'rolled_back'
        end
        error('[Database] Transaction outcome unknown; do not retry automatically.', 2)
    end

    if not shouldCommit then
        return false, 'not_started'
    end
    if #context.queries == 0 then
        runAfterCommit(context)
        return true, 'committed'
    end

    local committed, outcome = Database.commitTransaction(context.queries)
    if committed and outcome == 'committed' then
        runAfterCommit(context)
        return true, 'committed'
    end
    return false, outcome
end

--- Commit a list of { query, params } statements atomically.
--- A native connector transaction is mandatory. Once invoked, statements are
--- never replayed: a transport or commit-phase error has an unknown outcome.
--- Each statement may include expectedAffectedRows; only oblsk_connector enforces it.
--- @param queries table Array of { query = string, params = table, expectedAffectedRows = integer|nil }
--- @return boolean success
--- @return 'committed'|'rolled_back'|'not_started'|'unsupported' outcome (unknown outcomes throw)
function Database.commitTransaction(queries)
    local context = currentTransaction()
    if context then
        context.abortReason = context.abortReason or 'manual commit inside Database.transaction is not supported'
        return false, 'not_started'
    end

    local resName = Database.connector
    if not resName or resName == 'mysql-async' then
        print('[Database] Transaction rejected: connector "' .. tostring(resName) .. '" has no native atomic transaction adapter.')
        return false, 'unsupported'
    end

    local supportsAffectedRows = resName == 'oblsk_connector'
    if not supportsAffectedRows then
        for _, query in ipairs(queries) do
            if query.expectedAffectedRows ~= nil then
                print('[Database] Transaction rejected: ' .. resName .. ' does not enforce expectedAffectedRows.')
                return false, 'unsupported'
            end
        end
    end

    local lookupOk, connector, transactionSync = pcall(function()
        local resolved = exports[resName]
        return resolved, resolved and resolved.transactionSync or nil
    end)
    if not lookupOk or type(transactionSync) ~= 'function' then
        print('[Database] Transaction rejected: connector "' .. tostring(resName) .. '" has no usable transactionSync export.')
        return false, 'unsupported'
    end

    local batch = {}
    for _, q in ipairs(queries) do
        local item = { query = q.query }
        if resName == 'ghmattimysql' then
            item.parameters = q.params
        else
            item.values = q.params
        end
        if supportsAffectedRows then
            item.expectedAffectedRows = q.expectedAffectedRows
        end
        batch[#batch + 1] = item
    end

    local invoked, result, outcome = pcall(function()
        return transactionSync(connector, batch)
    end)
    if not invoked then
        error('[Database] Native transaction outcome unknown; do not retry automatically: ' .. safeString(result), 2)
    end
    if result == true then
        if outcome == nil or outcome == 'committed' then
            return true, 'committed'
        end
        error('[Database] Native transaction returned contradictory success; outcome unknown; do not retry automatically.', 2)
    end
    if result == false then
        if outcome == 'rolled_back' or outcome == 'not_started' or outcome == 'unsupported' then
            return false, outcome
        end
        error('[Database] Native transaction outcome unknown; do not retry automatically.', 2)
    end

    error('[Database] Native transaction returned no definitive outcome; do not retry automatically.', 2)
end

--- Escape value for SQL
--- @param value any Value to escape
--- @return string escapedValue
function Database.escape(value)
    if value == nil then
        return 'NULL'
    end
    
    local valueType = type(value)
    
    if valueType == 'number' then
        return tostring(value)
    elseif valueType == 'boolean' then
        return value and '1' or '0'
    elseif valueType == 'string' then
        value = value:gsub("'", "''")
        value = value:gsub("\\", "\\\\")
        return "'" .. value .. "'"
    elseif valueType == 'table' then
        return "'" .. json.encode(value):gsub("'", "''") .. "'"
    end
    
    return 'NULL'
end

--- Current timestamp formatted for DATETIME / TIMESTAMP columns.
--- MySQL expects 'YYYY-MM-DD HH:MM:SS' for these column types; passing a raw
--- os.time() integer is rejected (or stored as 0000-00-00) under strict mode.
--- @return string
function Database.now()
    return os.date('%Y-%m-%d %H:%M:%S')
end

--- Check if database is ready
--- @return boolean
function Database.isReady()
    return Database.ready
end
