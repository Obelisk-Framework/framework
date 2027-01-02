--- Unit tests for native database transaction orchestration.
--- Run from the repository root: lua5.4 tests/database_transaction_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ormTest = dofile(scriptDir .. 'support/orm_test.lua')
ormTest.loadOrm(scriptDir)

local harness = ormTest.newHarness()
local test, eq, eqList = harness.test, harness.eq, harness.eqList
local truthy = harness.truthy
local falsy, throws = harness.falsy, harness.throws
local withConnector = ormTest.withConnector

--------------------------------------------------------------------------------
-- Database.transaction orchestration
--------------------------------------------------------------------------------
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
            return Database.commitTransaction({
                { query = 'UPDATE balances SET amount = amount - ? WHERE id = ?',
                    params = {10, 1}, expectedAffectedRows = false },
            })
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


test('transaction: begins before callback and executes reads, updates, and tx:add on one session', function()
    local calls = {}
    local connector = {
        beginTransactionSync = function()
            calls[#calls + 1] = { kind = 'begin' }
            return 'session-1'
        end,
        executeSync = function(_, query, params, transactionId)
            calls[#calls + 1] = { kind = 'execute', query = query, params = params, id = transactionId }
            if query == 'SELECT balance FROM accounts WHERE id = ?' then
                return { { balance = 100 } }
            end
            return { affectedRows = 1 }
        end,
        finishTransactionSync = function(_, id, commit)
            calls[#calls + 1] = { kind = 'finish', id = id, commit = commit }
            if commit then return true, 'committed' end
            return false, 'rolled_back'
        end,
    }

    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function(tx)
            eq(calls[1].kind, 'begin', 'the session must start before callback work')
            tx:add('UPDATE accounts SET balance = ? WHERE id = ?', {90, 1})
            local affected = BaseModel:extend('accounts'):where('id', 1):update({ balance = 80 })
            eq(affected, 1, 'QueryBuilder writes return their immediate affected-row count')
            local rows = Database.query('SELECT balance FROM accounts WHERE id = ?', {1})
            eq(rows[1].balance, 100)
        end)
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eq(calls[1].kind, 'begin')
    eq(calls[2].kind, 'execute')
    eq(calls[3].kind, 'execute')
    eq(calls[4].kind, 'execute')
    eq(calls[5].kind, 'finish')
    for i = 2, 4 do eq(calls[i].id, 'session-1') end
    eq(calls[5].commit, true)
end)

test('transaction: batch-only adapters commit tx:add and query-builder writes atomically', function()
    for _, name in ipairs({'oxmysql', 'ghmattimysql', 'project_mysql'}) do
        local captured, callbackRan
        local ok, outcome = withConnector(name, {
            transactionSync = function(_, batch)
                captured = batch
                return true, 'committed'
            end,
        }, function()
            return Database.transaction(function(tx)
                callbackRan = true
                tx:add('UPDATE accounts SET balance = ? WHERE id = ?', {80, 1})
                local affected, status = BaseModel:extend('accounts')
                    :where('id', 2)
                    :update({ balance = 70 })
                eq(affected, nil)
                eq(status, 'deferred')
            end)
        end)

        eq(ok, true)
        eq(outcome, 'committed')
        eq(callbackRan, true)
        eq(#captured, 2)
        eq(captured[1].query, 'UPDATE accounts SET balance = ? WHERE id = ?')
        eqList(name == 'ghmattimysql' and captured[1].parameters or captured[1].values, {80, 1})
        truthy(captured[2].query:find('UPDATE `accounts` SET `balance` = ?', 1, true))
        eqList(name == 'ghmattimysql' and captured[2].parameters or captured[2].values, {70, 2})
    end
end)

test('transaction: missing session exports fall back to native batch via independent export lookup', function()
    local captured, callbackRan
    local connector = setmetatable({
        transactionSync = function(_, batch)
            captured = batch
            return true, 'committed'
        end,
    }, {
        __index = function(_, key) error('missing connector export: ' .. tostring(key)) end,
    })
    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function(tx)
            callbackRan = true
            tx:add('UPDATE accounts SET balance = ? WHERE id = ?', {50, 4})
        end)
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eq(callbackRan, true)
    eq(#captured, 1)
    eq(captured[1].query, 'UPDATE accounts SET balance = ? WHERE id = ?')
    eqList(captured[1].values, {50, 4})
end)

test('transaction: missing session and batch exports reject before callback execution', function()
    local callbackRan = false
    local connector = setmetatable({}, {
        __index = function(_, key) error('missing connector export: ' .. tostring(key)) end,
    })
    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function() callbackRan = true end)
    end)

    eq(ok, false)
    eq(outcome, 'unsupported')
    eq(callbackRan, false)
end)

test('transaction: batch-only connectors reject reads and immediate inserts even when caught', function()
    for _, operation in ipairs({
        function() Database.query('SELECT balance FROM accounts WHERE id = ?', {1}) end,
        function() BaseModel:extend('items'):newQuery():insert({ name = 'widget' }) end,
    }) do
        local batchCalls = 0
        local ok, outcome = withConnector('oxmysql', {
            transactionSync = function() batchCalls = batchCalls + 1 return true, 'committed' end,
        }, function()
            return Database.transaction(function(tx)
                local caught = pcall(operation)
                falsy(caught)
            end)
        end)

        eq(ok, false)
        eq(outcome, 'not_started')
        eq(batchCalls, 0, 'a caught unsupported operation must still poison the transaction')
    end
end)

test('transaction: callback false, callback errors, and nested calls roll back', function()
    local finishes = {}
    local connector = {
        beginTransactionSync = function() return 'session-' .. tostring(#finishes + 1) end,
        executeSync = function() return { affectedRows = 1 } end,
        finishTransactionSync = function(_, id, commit)
            finishes[#finishes + 1] = { id = id, commit = commit }
            if commit then return true, 'committed' end
            return false, 'rolled_back'
        end,
    }

    withConnector('oblsk_connector', connector, function()
        local ok, outcome = Database.transaction(function() return false end)
        eq(ok, false)
        eq(outcome, 'rolled_back')

        ok, outcome = Database.transaction(function() error('callback failed') end)
        eq(ok, false)
        eq(outcome, 'rolled_back')

        local nestedRan = false
        ok, outcome = Database.transaction(function()
            local nestedOk, nestedOutcome = Database.transaction(function() nestedRan = true end)
            eq(nestedOk, false)
            eq(nestedOutcome, 'not_started')
        end)
        eq(ok, false)
        eq(outcome, 'rolled_back')
        eq(nestedRan, false)
    end)

    eq(#finishes, 3)
    for _, finish in ipairs(finishes) do eq(finish.commit, false) end
end)

test('transaction: begin not-started returns without invoking callback', function()
    local callbackRan, batchCalls = false, 0
    local ok, outcome = withConnector('oblsk_connector', {
        beginTransactionSync = function() return nil, 'not_started' end,
        executeSync = function() error('no session should execute') end,
        finishTransactionSync = function() error('no session should finish') end,
        transactionSync = function() batchCalls = batchCalls + 1 error('must not fall back after session begin') end,
    }, function()
        return Database.transaction(function() callbackRan = true end)
    end)

    eq(ok, false)
    eq(outcome, 'not_started')
    eq(callbackRan, false)
    eq(batchCalls, 0)
end)

test('transaction: thrown session begin is unknown and never falls back to a batch', function()
    local batchCalls = 0
    local callOk, transactionError = withConnector('oblsk_connector', {
        beginTransactionSync = function() error('begin transport failed') end,
        executeSync = function() error('session should not execute') end,
        finishTransactionSync = function() error('session should not finish') end,
        transactionSync = function() batchCalls = batchCalls + 1 error('batch must not run') end,
    }, function()
        return pcall(Database.transaction, function() error('callback must not run') end)
    end)

    eq(callOk, false)
    truthy(tostring(transactionError):find('outcome unknown', 1, true))
    eq(batchCalls, 0)
end)

test('transaction: unknown finish outcomes throw without replay', function()
    local finishCalls = 0
    local callOk, transactionError = withConnector('oblsk_connector', {
        beginTransactionSync = function() return 'session-1' end,
        executeSync = function() return { affectedRows = 1 } end,
        finishTransactionSync = function()
            finishCalls = finishCalls + 1
            return false, 'unknown'
        end,
    }, function()
        return pcall(Database.transaction, function() end)
    end)

    eq(callOk, false)
    truthy(tostring(transactionError):find('outcome unknown', 1, true))
    eq(finishCalls, 1)
end)

test('transaction: caught statement failures and guards force rollback', function()
    local executeCalls, finishCommit = 0, nil
    local connector = {
        beginTransactionSync = function() return 'session-1' end,
        executeSync = function()
            executeCalls = executeCalls + 1
            error('statement failed')
        end,
        finishTransactionSync = function(_, _, commit)
            finishCommit = commit
            if commit then return true, 'committed' end
            return false, 'rolled_back'
        end,
    }

    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function()
            local caught = pcall(function() Database.query('UPDATE accounts SET balance = 0') end)
            falsy(caught)
            local laterCaught = pcall(function() Database.query('SELECT 1') end)
            falsy(laterCaught, 'a failed session must reject later statements')
        end)
    end)

    eq(ok, false)
    eq(outcome, 'rolled_back')
    eq(executeCalls, 1, 'the poisoned transaction must not dispatch another statement')
    eq(finishCommit, false)

    local guardCommit
    ok, outcome = withConnector('oblsk_connector', {
        beginTransactionSync = function() return 'session-guard' end,
        executeSync = function() error('guarded async call must not execute SQL') end,
        finishTransactionSync = function(_, _, commit)
            guardCommit = commit
            if commit then return true, 'committed' end
            return false, 'rolled_back'
        end,
    }, function()
        return Database.transaction(function()
            local caught = pcall(function()
                Database.runAsync(function() error('unreachable') end)
            end)
            falsy(caught)
        end)
    end)
    eq(ok, false)
    eq(outcome, 'rolled_back')
    eq(guardCommit, false)

    local saveCommit, saveSqlCalls = nil, 0
    local Model = BaseModel:extend('accounts')
    local account = Model.new({ balance = 10 })
    ok, outcome = withConnector('oblsk_connector', {
        beginTransactionSync = function() return 'session-save-guard' end,
        executeSync = function() saveSqlCalls = saveSqlCalls + 1 error('save must be guarded') end,
        finishTransactionSync = function(_, _, commit)
            saveCommit = commit
            if commit then return true, 'committed' end
            return false, 'rolled_back'
        end,
    }, function()
        return Database.transaction(function()
            local caught = pcall(function() account:save() end)
            falsy(caught)
        end)
    end)
    eq(ok, false)
    eq(outcome, 'rolled_back')
    eq(saveCommit, false)
    eq(saveSqlCalls, 0)
    falsy(account.exists)
end)

test('transaction: tx:add cannot escape its callback', function()
    local executeCalls = 0
    local savedTx
    local connector = {
        beginTransactionSync = function() return 'session-1' end,
        executeSync = function() executeCalls = executeCalls + 1 return { affectedRows = 1 } end,
        finishTransactionSync = function() return true, 'committed' end,
    }

    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function(tx) savedTx = tx end)
    end)
    eq(ok, true)
    eq(outcome, 'committed')
    eq(executeCalls, 0)

    throws(function() savedTx:add('UPDATE accounts SET balance = 0') end)
    eq(executeCalls, 0, 'a stale transaction handle must not dispatch through the pool')
end)

test('transaction: synchronous model reads see writes while instance state and hooks wait for commit', function()
    local Account = BaseModel:extend('accounts')
    Account.timestamps = false
    local balance, transactionIds, hookCalls = 100, {}, {}
    Account.hooks:afterSave(function(_, context)
        hookCalls[#hookCalls + 1] = { before = context.before.balance, after = context.after.balance }
    end)
    Account.hooks:afterDelete(function(_, context)
        hookCalls[#hookCalls + 1] = { deletedBalance = context.before.balance }
    end)
    local connector = {
        beginTransactionSync = function() return 'session-account' end,
        executeSync = function(_, query, params, transactionId)
            transactionIds[#transactionIds + 1] = transactionId
            if query:find('SELECT', 1, true) then
                return { { id = params[1], balance = balance } }
            end
            if query:find('UPDATE', 1, true) then
                balance = params[1]
                return { affectedRows = 1 }
            end
            if query:find('DELETE', 1, true) then return { affectedRows = 1 } end
            error('unexpected query: ' .. query)
        end,
        finishTransactionSync = function(_, _, commit)
            if commit then return true, 'committed' end
            return false, 'rolled_back'
        end,
    }

    local account, latest
    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function()
            account = Account:find(7)
            eq(account.balance, 100)
            local result, status = account:update({ balance = account.balance - 40 })
            eq(result, nil)
            eq(status, 'deferred')
            eq(account.balance, 100, 'model attributes stay unchanged until commit')
            eq(#hookCalls, 0, 'hooks stay deferred until commit')
            latest = Account:find(7)
            eq(latest.balance, 60, 'a later read must see the earlier transaction write')
            local deleteResult, deleteStatus = account:delete()
            eq(deleteResult, nil)
            eq(deleteStatus, 'deferred')
            truthy(account.exists, 'delete state stays unchanged until commit')
        end)
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eq(balance, 60)
    eq(account.balance, 60)
    eq(account.original.balance, 60)
    falsy(account.exists)
    eq(#hookCalls, 2)
    eq(hookCalls[1].before, 100)
    eq(hookCalls[1].after, 60)
    eq(hookCalls[2].deletedBalance, 60)
    eq(#transactionIds, 4)
    for _, id in ipairs(transactionIds) do eq(id, 'session-account') end
end)

test('transaction: expectedAffectedRows remains enforced inside the session', function()
    local finishCommit, executeCalls = nil, 0
    local connector = {
        beginTransactionSync = function() return 'session-guard' end,
        executeSync = function()
            executeCalls = executeCalls + 1
            return { affectedRows = 0 }
        end,
        finishTransactionSync = function(_, _, commit)
            finishCommit = commit
            if commit then return true, 'committed' end
            return false, 'rolled_back'
        end,
    }
    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function()
            local caught = pcall(function()
                BaseModel:extend('accounts'):where('id', 7):update({ balance = 10 }, { expectedAffectedRows = 1 })
            end)
            falsy(caught)
        end)
    end)

    eq(ok, false)
    eq(outcome, 'rolled_back')
    eq(executeCalls, 1)
    eq(finishCommit, false)
end)

test('transaction: rollback leaves instance state and hooks unchanged', function()
    local Account = BaseModel:extend('accounts')
    Account.timestamps = false
    local balance, hooks = 100, 0
    Account.hooks:afterSave(function() hooks = hooks + 1 end)
    local connector = {
        beginTransactionSync = function() return 'session-rollback' end,
        executeSync = function(_, query, params)
            if query:find('SELECT', 1, true) then
                return { { id = params[1], balance = balance } }
            end
            balance = params[1]
            return { affectedRows = 1 }
        end,
        finishTransactionSync = function(_, _, commit)
            eq(commit, false)
            return false, 'rolled_back'
        end,
    }

    local account
    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function()
            account = Account:find(7)
            account:update({ balance = 60 })
            eq(account.balance, 100)
            return false
        end)
    end)

    eq(ok, false)
    eq(outcome, 'rolled_back')
    eq(account.balance, 100)
    eq(account.original.balance, 100)
    truthy(account.exists)
    eq(hooks, 0)
end)

test('transaction: empty instance updates run hooks after commit without SQL', function()
    local Account = BaseModel:extend('accounts')
    Account.timestamps = false
    local calls, hooks = 0, 0
    Account.hooks:afterSave(function() hooks = hooks + 1 end)
    local connector = {
        beginTransactionSync = function() return 'session-noop' end,
        executeSync = function(_, query, params)
            calls = calls + 1
            truthy(query:find('SELECT', 1, true))
            return { { id = params[1], balance = 100 } }
        end,
        finishTransactionSync = function() return true, 'committed' end,
    }

    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function()
            local account = Account:find(7)
            local result, status = account:update({})
            eq(result, nil)
            eq(status, 'deferred')
            eq(hooks, 0)
        end)
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eq(calls, 1)
    eq(hooks, 1)
end)

test('transaction: low-level inserts return IDs from the pinned session', function()
    local calls = {}
    local connector = {
        beginTransactionSync = function() return 'session-insert' end,
        executeSync = function(_, query, params, id)
            calls[#calls + 1] = { query = query, params = params, id = id }
            return { insertId = 55, affectedRows = 1 }
        end,
        finishTransactionSync = function() return true, 'committed' end,
    }
    local databaseId, builderId
    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function()
            databaseId = Database.insert('INSERT INTO items (weight) VALUES (?)', {5})
            builderId = BaseModel:extend('items'):newQuery():insert({ weight = 6 })
        end)
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eq(databaseId, 55)
    eq(builderId, 55)
    eq(#calls, 2)
    for _, call in ipairs(calls) do eq(call.id, 'session-insert') end
end)

test('transaction: manual batch commit inside callback marks session for rollback', function()
    local finishCommit, batchCalls = nil, 0
    local connector = {
        beginTransactionSync = function() return 'session-manual-commit' end,
        executeSync = function() return { affectedRows = 1 } end,
        finishTransactionSync = function(_, _, commit)
            finishCommit = commit
            if commit then return true, 'committed' end
            return false, 'rolled_back'
        end,
        transactionSync = function() batchCalls = batchCalls + 1 return true, 'committed' end,
    }
    local ok, outcome = withConnector('oblsk_connector', connector, function()
        return Database.transaction(function(tx)
            tx:add('UPDATE items SET weight = ?', {5})
            local commitOk, commitOutcome = Database.commitTransaction({
                { query = 'DELETE FROM items WHERE id = ?', params = {7} },
            })
            eq(commitOk, false)
            eq(commitOutcome, 'not_started')
        end)
    end)

    eq(ok, false)
    eq(outcome, 'rolled_back')
    eq(finishCommit, false)
    eq(batchCalls, 0)
end)

test('expectedAffectedRows still errors outside an active transaction', function()
    local originalExecuteQuery, calls = Database.executeQuery, 0
    Database.executeQuery = function() calls = calls + 1 return { affectedRows = 1 } end
    throws(function()
        BaseModel:extend('accounts'):where('id', 7):update({ balance = 10 }, { expectedAffectedRows = 1 })
    end)
    local Account = BaseModel:extend('accounts')
    local account = Account:newFromQuery({ id = 7, balance = 10 })
    throws(function() account:update({ balance = 20 }, { expectedAffectedRows = 1 }) end)
    throws(function() account:delete({ expectedAffectedRows = 1 }) end)
    Database.executeQuery = originalExecuteQuery
    eq(account.balance, 10)
    eq(account.original.balance, 10)
    truthy(account.exists)
    eq(calls, 0)
end)

test('transaction: after-commit logging handles non-stringifiable callback errors', function()
    local laterCallbackRan = false
    local unprintable = setmetatable({}, {
        __tostring = function() error('tostring must not escape the logger') end,
    })
    local ok, outcome = withConnector('oblsk_connector', {
        beginTransactionSync = function() return 'session-after-commit' end,
        executeSync = function() return { affectedRows = 1 } end,
        finishTransactionSync = function(_, _, commit)
            truthy(commit)
            return true, 'committed'
        end,
    }, function()
        return Database.transaction(function()
            Database.afterCommit(function() error(unprintable) end)
            Database.afterCommit(function() laterCallbackRan = true end)
        end)
    end)

    eq(ok, true)
    eq(outcome, 'committed')
    eq(laterCallbackRan, true)
end)

test('transaction context is coroutine-local across yields', function()
    local Model = BaseModel:extend('items')
    local calls = {}
    local connector = {
        beginTransactionSync = function() return 'child-session' end,
        executeSync = function(_, query, params, transactionId)
            calls[#calls + 1] = { query = query, id = transactionId }
            return { affectedRows = 3 }
        end,
        finishTransactionSync = function(_, id, commit)
            calls[#calls + 1] = { finish = true, id = id, commit = commit }
            if commit then return true, 'committed' end
            return false, 'rolled_back'
        end,
    }

    withConnector('oblsk_connector', connector, function()
        local transactionThread = coroutine.create(function()
            return Database.transaction(function()
                truthy(Database.inTransaction())
                Model:where('id', 1):update({ weight = 10 })
                coroutine.yield('paused')
                truthy(Database.inTransaction())
                Model:where('id', 1):delete()
            end)
        end)
        local resumed, yielded = coroutine.resume(transactionThread)
        truthy(resumed)
        eq(yielded, 'paused')
        falsy(Database.inTransaction(), 'the main coroutine must not inherit the child transaction')
        eq(Model:where('id', 2):update({ weight = 11 }), 3)
        eq(calls[2].id, nil, 'an unrelated coroutine must use the pool')
        local completed, txOk, txOutcome = coroutine.resume(transactionThread)
        truthy(completed, tostring(txOk))
        eq(txOk, true)
        eq(txOutcome, 'committed')
        eq(calls[1].id, 'child-session')
        eq(calls[3].id, 'child-session')
        eq(calls[4].commit, true)
    end)
end)

harness.run('Database transaction')
