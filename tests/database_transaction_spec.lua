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

    throws(function()
        BaseModel:extend('items'):where('id', 42):update({ weight = 5 }, { expectedAffectedRows = 1 })
    end)

    Database.executeQuery = original
    eq(calls, 0)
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

harness.run('Database transaction')
