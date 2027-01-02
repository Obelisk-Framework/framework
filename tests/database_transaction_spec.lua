--- Unit tests for native database transaction orchestration.
--- Run from the repository root: lua5.4 tests/database_transaction_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ormTest = dofile(scriptDir .. 'support/orm_test.lua')
ormTest.loadOrm(scriptDir)

local harness = ormTest.newHarness()
local test, eq, eqList = harness.test, harness.eq, harness.eqList
local truthy = harness.truthy
local withConnector = ormTest.withConnector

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
    local ok, outcome = withConnector('oblsk_connector', {
        transactionSync = function() return true, 'committed' end,
    }, function()
        return Database.commitTransaction({ { query = 'UPDATE balances SET amount = 0', params = {} } })
    end)

    eq(ok, true)
    eq(outcome, 'committed')
end)

test('commitTransaction: forwards guarded rows and accepts legacy true,nil', function()
    local captured
    local ok, outcome = withConnector('oblsk_connector', {
        transactionSync = function(_, batch) captured = batch return true end,
    }, function()
        return Database.commitTransaction({
            { query = 'UPDATE balances SET amount = 0 WHERE id = ?', params = {1}, expectedAffectedRows = 1 },
        })
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eq(captured[1].expectedAffectedRows, 1)
    eqList(captured[1].values, {1})
end)

test('commitTransaction: preserves confirmed rollback without replay', function()
    local calls = 0
    local ok, outcome = withConnector('oblsk_connector', {
        transactionSync = function() calls = calls + 1 return false, 'rolled_back' end,
    }, function()
        return Database.commitTransaction({ { query = 'UPDATE balances SET amount = 0', params = {} } })
    end)

    eq(ok, false)
    eq(outcome, 'rolled_back')
    eq(calls, 1)
end)

test('commitTransaction: preserves a confirmed not-started outcome', function()
    local ok, outcome = withConnector('oblsk_connector', {
        transactionSync = function() return false, 'not_started' end,
    }, function()
        return Database.commitTransaction({ { query = 'UPDATE balances SET amount = 0', params = {} } })
    end)

    eq(ok, false)
    eq(outcome, 'not_started')
end)

test('commitTransaction: rejects mysql-async without native transaction support', function()
    local ok, outcome = withConnector('mysql-async', nil, function()
        return Database.commitTransaction({ { query = 'UPDATE balances SET amount = 0', params = {} } })
    end)

    eq(ok, false)
    eq(outcome, 'unsupported')
end)

test('commitTransaction: missing transaction export is unsupported without SQL dispatch', function()
    local sqlCalls = 0
    local originalExecuteQuery = Database.executeQuery
    Database.executeQuery = function() sqlCalls = sqlCalls + 1 return {} end
    local connector = setmetatable({
        executeSync = function() sqlCalls = sqlCalls + 1 return {} end,
    }, {
        __index = function(_, name)
            error('No such export ' .. name .. ' in resource project_mysql')
        end,
    })

    local callSucceeded, ok, outcome = pcall(function()
        return withConnector('project_mysql', connector, function()
            return Database.transaction(function(tx)
                tx:add('UPDATE balances SET amount = 0 WHERE id = ?', {1})
            end)
        end)
    end)
    Database.executeQuery = originalExecuteQuery

    truthy(callSucceeded, tostring(ok))
    eq(ok, false)
    eq(outcome, 'unsupported')
    eq(sqlCalls, 0)
end)

test('commitTransaction: oxmysql uses values and commits a native batch', function()
    local captured
    local ok, outcome = withConnector('oxmysql', {
        transactionSync = function(_, batch) captured = batch return true end,
    }, function()
        return Database.commitTransaction({
            { query = 'UPDATE balances SET amount = amount - ? WHERE id = ?', params = {10, 1} },
        })
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eq(captured[1].query, 'UPDATE balances SET amount = amount - ? WHERE id = ?')
    eqList(captured[1].values, {10, 1})
    eq(captured[1].parameters, nil)
end)

test('commitTransaction: ghmattimysql uses parameters and commits a native batch', function()
    local captured
    local ok, outcome = withConnector('ghmattimysql', {
        transactionSync = function(_, batch) captured = batch return true end,
    }, function()
        return Database.commitTransaction({
            { query = 'UPDATE balances SET amount = amount - ? WHERE id = ?', params = {10, 1} },
        })
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eq(captured[1].query, 'UPDATE balances SET amount = amount - ? WHERE id = ?')
    eqList(captured[1].parameters, {10, 1})
    eq(captured[1].values, nil)
end)

test('commitTransaction: rejects affected-row guards before unguarded-only adapter dispatch', function()
    for _, name in ipairs({'oxmysql', 'ghmattimysql', 'project_mysql'}) do
        local called = false
        local ok, outcome = withConnector(name, {
            transactionSync = function() called = true return true end,
        }, function()
            return Database.transaction(function(tx)
                tx:add('UPDATE balances SET amount = amount - ? WHERE id = ?', {10, 1}, { expectedAffectedRows = false })
            end)
        end)

        eq(ok, false)
        eq(outcome, 'unsupported')
        eq(called, false)
    end
end)

test('commitTransaction: custom connector uses the documented values batch', function()
    local captured
    local ok, outcome = withConnector('project_mysql', {
        transactionSync = function(_, batch) captured = batch return true, 'committed' end,
    }, function()
        return Database.commitTransaction({
            { query = 'UPDATE balances SET amount = amount - ? WHERE id = ?', params = {10, 1} },
        })
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eqList(captured[1].values, {10, 1})
    eq(captured[1].expectedAffectedRows, nil)
end)

test('commitTransaction: boolean-only adapter failure is unknown and never replayed', function()
    for _, name in ipairs({'oxmysql', 'ghmattimysql'}) do
        local calls = 0
        local callOk, transactionError = withConnector(name, {
            transactionSync = function() calls = calls + 1 return false end,
        }, function()
            return pcall(Database.commitTransaction,
                { { query = 'UPDATE balances SET amount = 0', params = {} } })
        end)

        eq(callOk, false)
        truthy(tostring(transactionError):find('outcome unknown', 1, true))
        eq(calls, 1)
    end
end)

test('commitTransaction: unknown native outcome throws and is never replayed', function()
    local calls, queryCalls = 0, 0
    local originalExecuteQuery = Database.executeQuery
    Database.executeQuery = function() queryCalls = queryCalls + 1 return {} end

    local callOk, transactionError = withConnector('oblsk_connector', {
        transactionSync = function() calls = calls + 1 error('transport failed after dispatch') end,
    }, function()
        return pcall(Database.commitTransaction,
            { { query = 'UPDATE balances SET amount = 0', params = {} } })
    end)

    Database.executeQuery = originalExecuteQuery
    eq(callOk, false)
    truthy(tostring(transactionError):find('outcome unknown', 1, true))
    eq(calls, 1)
    eq(queryCalls, 0)
end)

harness.run('Database transaction')
