--- Unit tests for ActionService registration and execution outcomes.
--- Run from the repository root:  lua5.4 tests/action_service_spec.lua

local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(scriptDir .. 'support/fivem_stubs.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Init.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/MySQL.lua')
dofile(ROOT .. '/core/server/ORM/Dialects/Postgres.lua')
dofile(ROOT .. '/core/server/ORM/Database.lua')
dofile(ROOT .. '/core/server/ORM/Collection.lua')
dofile(ROOT .. '/core/server/ORM/QueryBuilder.lua')
dofile(ROOT .. '/core/server/ORM/BaseModel.lua')
dofile(ROOT .. '/core/server/Models/Action.lua')
dofile(ROOT .. '/core/server/Models/Policy.lua')
dofile(ROOT .. '/core/server/Services/Hooks.lua')
dofile(ROOT .. '/core/server/Services/internal/DefinitionRegistry.lua')

-- ActionService.lua registers a net event handler via Obelisk.onClient at
-- module load time. These tests don't exercise the event handler, so a
-- minimal stub is enough to let the file load.
_G.Obelisk = _G.Obelisk or {onClient = function() end}

dofile(ROOT .. '/core/server/Services/ActionService.lua')

-- ActionService.register now defers its DB write until Database.isReady()
-- returns true (it queues into ActionService.pendingRegistrations otherwise).
-- These tests fake Database.executeQuery to model a live database, so mark
-- the database ready here too, otherwise register() would just queue and
-- none of the assertions below (which check the fake `actions` table
-- immediately after calling register) would see a row.
Database.ready = true

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = {name = name, fn = fn} end

local function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format('%s\n     expected: %s\n     actual:   %s',
            msg or 'assertion failed', tostring(expected), tostring(actual)), 2)
    end
end

local function truthy(v, msg)
    if not v then error(msg or 'expected a truthy value', 2) end
end

local translatedPlayer = dofile(scriptDir .. 'support/translated_player.lua')(ROOT)

local function withRestoredExecutionGlobals(fn)
    local savedPolicyService, savedNotificationService = PolicyService, NotificationService
    local savedSetTimeout = SetTimeout
    local savedAwait, savedCreateThread = Citizen.Await, Citizen.CreateThread
    local ok, err = pcall(fn)
    PolicyService, NotificationService = savedPolicyService, savedNotificationService
    SetTimeout = savedSetTimeout
    Citizen.Await, Citizen.CreateThread = savedAwait, savedCreateThread
    if not ok then error(err, 2) end
end

--- Fakes the `actions` table as an in-memory list, so ActionService.register's
--- upsert logic (SELECT-then-INSERT-or-UPDATE) can be tested without a real
--- database. Use a unique identifier for each fixture because definitions
--- intentionally remain in the private registry for the process lifetime.
local function withFakeActionsTable(fn, initialRows)
    local rows = initialRows or {}
    local nextId = 1
    local inserts, updates = 0, 0
    for _, row in ipairs(rows) do
        if row.id and row.id >= nextId then nextId = row.id + 1 end
    end

    local original = Database.executeQuery
    Database.executeQuery = function(query, params)
        if query:find('SELECT', 1, true) and query:find('FROM `actions`', 1, true) then
            if not params or #params == 0 then return rows end
            for _, row in ipairs(rows) do
                if row.identifier == params[1] or row.name == params[1] then
                    return {row}
                end
            end
            return {}
        elseif query:find('INSERT INTO', 1, true) then
            -- QueryBuilder.insert iterates the data table with pairs(), so the
            -- column order in the generated SQL (and therefore the position of
            -- each value in `params`) is not fixed. Map values back to columns
            -- by reading the column list straight out of the query instead of
            -- assuming a fixed params[1..4] order.
            local columnList = query:match('%((.-)%)%s*VALUES')
            local row = {id = nextId}
            local i = 0
            for col in columnList:gmatch('`([^`]+)`') do
                i = i + 1
                row[col] = params[i]
            end
            table.insert(rows, row)
            nextId = nextId + 1
            inserts = inserts + 1
            return {insertId = row.id}
        elseif query:find('UPDATE', 1, true) then
            updates = updates + 1
            return {affectedRows = 1}
        end
        return {}
    end

    local ok, err = pcall(fn, function() return {rows = rows, inserts = inserts, updates = updates} end)
    Database.executeQuery = original
    if not ok then error(err, 2) end
end

local nextActionTestId = 1000
Database.executeQuery = function(query)
    if query:find('SELECT', 1, true) and query:find('FROM `actions`', 1, true) then
        return {}
    elseif query:find('INSERT INTO', 1, true) then
        nextActionTestId = nextActionTestId + 1
        return {insertId = nextActionTestId}
    elseif query:find('UPDATE', 1, true) then
        return {affectedRows = 1}
    end
    return {}
end

test('register: a brand-new actionId inserts exactly one row', function()
    withFakeActionsTable(function(get)
        ActionService.register('test:foo', function() end, {label = 'Foo'})
        local state = get()
        eq(#state.rows, 1)
        eq(state.rows[1].name, 'test:foo')
        eq(state.rows[1].identifier, 'test:foo')
    end)
end)

test('register: registering the same actionId twice never inserts a second row', function()
    withFakeActionsTable(function(get)
        local messages = {}
        local originalPrint = print
        print = function(message) messages[#messages + 1] = tostring(message) end
        ActionService.register('test:foo-duplicate', function() end, {label = 'Foo'})
        ActionService.register('test:foo-duplicate', function() end, {label = 'Foo v2'})
        print = originalPrint
        local state = get()
        eq(#state.rows, 1)
        eq(ActionService.get('test:foo-duplicate').options.label, 'Foo')
        truthy(messages[2]:find('Duplicate action identifier "test:foo-duplicate"', 1, true))
        truthy(messages[2]:find('Keeping the first definition.', 1, true))
        local _, ownerCount = messages[2]:gsub('tests/action_service_spec.lua:', '')
        eq(ownerCount, 2)
    end)
end)

test('sync: preserve existing IDs, links, and database overrides while resolving legacy names', function()
    local handlerCalls = 0
    local seededRows = {{
        id = 42,
        name = 'legacy-open',
        identifier = 'test:stable-open',
        label = 'Database label',
        options = {default_key = 'J'},
        enabled = 0,
    }}
    withFakeActionsTable(function(get)
        ActionService.register('test:stable-open', function() handlerCalls = handlerCalls + 1; return true end, {
            label = 'Code label', default_key = 'E',
        })
        local synced, reason = ActionService.sync()
        eq(synced, true, reason)

        local state = get()
        eq(#state.rows, 1)
        eq(state.inserts, 0)
        eq(state.updates, 0)
        eq(state.rows[1].id, 42)
        eq(state.rows[1].name, 'legacy-open')
        eq(state.rows[1].label, 'Database label')
        eq(state.rows[1].options.default_key, 'J')
        eq(state.rows[1].enabled, 0)
        eq(ActionService.getDbId('test:stable-open'), 42)
        eq(ActionService.resolveIdentifier('legacy-open'), 'test:stable-open')
        eq(ActionService.resolveDbId(42), 'test:stable-open')

        local ok, result = ActionService.execute(nil, 'legacy-open', {})
        eq(ok, true)
        eq(result, 'ok')
        eq(handlerCalls, 1)
        InternalDefinitionRegistry.setSynchronized(false)
    end, seededRows)
end)

test('getDbId: returns the integer id for a registered actionId', function()
    withFakeActionsTable(function()
        ActionService.register('test:bar', function() end, {})
        truthy(type(ActionService.getDbId('test:bar')) == 'number', 'getDbId returns a number')
    end)
end)

test('getDbId: returns nil for an actionId that was never registered', function()
    eq(ActionService.getDbId('test:never-registered'), nil)
end)

test('resolveDbId: reverse-resolves the integer id back to the string actionId', function()
    withFakeActionsTable(function()
        ActionService.register('test:baz', function() end, {})
        local dbId = ActionService.getDbId('test:baz')
        eq(ActionService.resolveDbId(dbId), 'test:baz')
    end)
end)

test('resolveDbId: returns nil for an unknown integer id', function()
    eq(ActionService.resolveDbId(999999), nil)
end)

test('execute: registered actions are visible immediately and gated until sync', function()
    local handlerCalls = 0
    ActionService.register('test:execute-ok', function() handlerCalls = handlerCalls + 1; return true end)
    truthy(ActionService.exists('test:execute-ok'))
    eq(ActionService.get('test:execute-ok').handler, nil)

    local beforeSync, beforeReason = ActionService.execute(nil, 'test:execute-ok', {})
    eq(beforeSync, false)
    eq(beforeReason, 'not_synced')
    eq(handlerCalls, 0)

    local synced, syncReason = ActionService.sync()
    eq(synced, true, syncReason)
    local ok, reason = ActionService.execute(nil, 'test:execute-ok', {})
    eq(ok, true)
    eq(reason, 'ok')
    eq(handlerCalls, 1)
end)

test('late registration: persists after initial sync without another startup pass', function()
    withFakeActionsTable(function(get)
        local synced, syncReason = ActionService.sync()
        eq(synced, true, syncReason)

        ActionService.register('test:late-after-sync', function() end, {label = 'Late'})

        local state = get()
        eq(#state.rows, 1)
        eq(state.rows[1].identifier, 'test:late-after-sync')
        truthy(ActionService.getDbId('test:late-after-sync'))
    end)
end)

test('get: metadata is a detached copy without handler access', function()
    ActionService.register('test:metadata-copy', function() end, {key = {default = 'E'}})
    local metadata = ActionService.get('test:metadata-copy')
    eq(metadata.handler, nil)
    metadata.options.key.default = 'F'
    eq(ActionService.get('test:metadata-copy').options.key.default, 'E')
end)

test('execute: reports a missing action without awaiting a result', function()
    withRestoredExecutionGlobals(function()
        Citizen.Await = function() error('missing actions should return immediately') end
        local ok, reason = ActionService.execute(nil, 'test:missing-action', {})
        eq(ok, false)
        eq(reason, 'error')
    end)
end)

test('execute: reports explicit handler failure as an error outcome', function()
    ActionService.register('test:execute-false', function() return false, 'no funds' end)
    local ok, reason = ActionService.execute(nil, 'test:execute-false', {})
    eq(ok, false)
    eq(reason, 'error')
end)

test('execute: reports a before-hook veto and skips the handler', function()
    withRestoredExecutionGlobals(function()
        PolicyService = nil
        local handlerCalls = 0
        Hooks.registerHook('action:before:test:execute-veto', function() return false end)
        ActionService.register('test:execute-veto', function() handlerCalls = handlerCalls + 1; return true end)

        local ok, reason = ActionService.execute(nil, 'test:execute-veto', {})
        eq(ok, false)
        eq(reason, 'veto')
        eq(handlerCalls, 0)
    end)
end)

test('execute: reports policy denial for player and system callers', function()
    withRestoredExecutionGlobals(function()
        local player = translatedPlayer('de')
        local handlerCalls = 0
        local notifiedPlayer
        local checkedPlayer
        local notificationCalls = 0
        local validatorFails = false
        dofile(ROOT .. '/core/server/Services/PolicyService.lua')
        PolicyService.register('test:deny', function(policyPlayer)
            checkedPlayer = policyPlayer
            if validatorFails then error('policy validator failure') end
            return false, policyPlayer and 'restricted' or nil
        end)
        PolicyService.getPolicies = function()
            return {{policyId = 'test:deny', config = {}}}
        end
        NotificationService = {notify = function(target, notification)
            notificationCalls = notificationCalls + 1
            notifiedPlayer = target
            eq(notification.description, 'restricted')
        end}
        ActionService.register('test:execute-denied', function() handlerCalls = handlerCalls + 1; return true end)

        local ok, reason = ActionService.execute(player, 'test:execute-denied', {})
        eq(ok, false)
        eq(reason, 'denied')
        eq(handlerCalls, 0)
        eq(notifiedPlayer, player)

        notifiedPlayer = nil
        checkedPlayer = 'not checked'
        ok, reason = ActionService.execute(nil, 'test:execute-denied', {})
        eq(checkedPlayer, nil)
        eq(ok, false)
        eq(reason, 'denied')
        eq(handlerCalls, 0)
        eq(notificationCalls, 1)
        eq(notifiedPlayer, nil)

        local checkAllowed, checkReason
        PolicyService.check(nil, 'action', 'test:execute-denied', function(allowed, denialReason)
            checkAllowed, checkReason = allowed, denialReason
        end)
        eq(checkAllowed, false)
        eq(checkReason, 'Access denied by policy')

        validatorFails = true
        ok, reason = ActionService.execute(nil, 'test:execute-denied', {})
        eq(ok, false)
        eq(reason, 'denied')

        PolicyService.check(nil, 'action', 'test:execute-denied', function(allowed, denialReason)
            checkAllowed, checkReason = allowed, denialReason
        end)
        eq(checkAllowed, false)
        eq(checkReason, 'Policy check failed')
    end)
end)

test('execute: localizes default denial and preserves custom reason', function()
    local originalPolicyService, originalNotificationService = PolicyService, NotificationService
    local denialReason, notifications, handlerCalls = nil, {}, 0

    PolicyService = { check = function(_, _, _, callback) callback(false, denialReason) end }
    NotificationService = { notify = function(_, notification) notifications[#notifications + 1] = notification end }
    ActionService.register('test:denied', function() handlerCalls = handlerCalls + 1 end)

    local player = translatedPlayer('de')
    ActionService.execute(player, 'test:denied', {})
    eq(notifications[1].title, 'Zugriff verweigert')
    eq(notifications[1].description, 'Du kannst diese Aktion nicht ausführen')

    denialReason = 'Membership required'
    ActionService.execute(player, 'test:denied', {})
    eq(notifications[2].description, 'Membership required')
    eq(handlerCalls, 0, 'denied action handler must not run')

    PolicyService, NotificationService = originalPolicyService, originalNotificationService
end)

test('execute: before-hook errors veto and skip the action', function()
    withRestoredExecutionGlobals(function()
        PolicyService = nil
        SetTimeout = function() end
        local cases = {
            {
                actionId = 'test:execute-sync-before-error',
                hook = function() error('synchronous before-hook failure') end
            },
            {
                actionId = 'test:execute-async-before-error',
                hook = function()
                    return function() error('async before-hook starter failure') end
                end
            }
        }

        for _, case in ipairs(cases) do
            local handlerCalls = 0
            Hooks.registerHook('action:before:' .. case.actionId, case.hook)
            ActionService.register(case.actionId, function() handlerCalls = handlerCalls + 1; return true end)

            local ok, reason = ActionService.execute(nil, case.actionId, {})
            eq(ok, false)
            eq(reason, 'veto')
            eq(handlerCalls, 0)
        end
    end)
end)

test('execute: after-hook error keeps the successful outcome', function()
    withRestoredExecutionGlobals(function()
        PolicyService = nil
        local handlerCalls = 0
        local afterHookCalls = 0
        Hooks.registerHook('action:after:test:execute-after-hook-error', function()
            afterHookCalls = afterHookCalls + 1
            error('synchronous after-hook failure')
        end)
        ActionService.register('test:execute-after-hook-error', function() handlerCalls = handlerCalls + 1; return true end)

        local ok, reason = ActionService.execute(nil, 'test:execute-after-hook-error', {})
        eq(ok, true)
        eq(reason, 'ok')
        eq(handlerCalls, 1)
        eq(afterHookCalls, 1)
    end)
end)

test('Hooks: awaitable chains preserve order and callback-starter registrations', function()
    withRestoredExecutionGlobals(function()
        SetTimeout = function() end
        local order = {}
        local hookName = 'test:awaitable:ordered'
        Hooks.registerHook(hookName, function(value)
            order[#order + 1] = 'first:' .. value
            return function(done)
                order[#order + 1] = 'async'
                done(true)
            end
        end)
        Hooks.registerHook(hookName, function()
            order[#order + 1] = 'last'
            return 'complete'
        end)

        local results = Hooks.runHookAwaitable(hookName, 'payload')
        eq(table.concat(order, ','), 'first:payload,async,last')
        eq(results[1], true)
        eq(results[2], 'complete')
    end)
end)

test('Hooks: existing callback completion API remains supported', function()
    withRestoredExecutionGlobals(function()
        SetTimeout = function() end
        local completed, results = false, nil
        local hookName = 'test:callback:compatibility'
        Hooks.registerHook(hookName, function()
            return function(done) done('callback-result') end
        end)

        Hooks.runHook(hookName, function(hookResults)
            completed = true
            results = hookResults
        end)

        eq(completed, true)
        eq(results[1], 'callback-result')
    end)
end)

test('execute: nested before-hook mutations do not change handler data', function()
    withRestoredExecutionGlobals(function()
        PolicyService = nil
        local originalData = {shop = {id = 12, options = {currency = 'cash'}}}
        local receivedData
        local actionId = 'test:execute-protected-data'

        Hooks.registerHook('action:before:' .. actionId, function(_, data)
            data.shop.id = 13
            data.shop.options.currency = 'gold'
            data.extra = true
        end)
        ActionService.register(actionId, function(_, data)
            receivedData = data
            return true
        end)

        local ok, reason = ActionService.execute(nil, actionId, originalData)
        eq(ok, true)
        eq(reason, 'ok')
        eq(receivedData.shop.id, 12)
        eq(receivedData.shop.options.currency, 'cash')
        eq(receivedData.extra, nil)
        eq(originalData.shop.id, 12)
        eq(originalData.shop.options.currency, 'cash')
        eq(originalData.extra, nil)
    end)
end)

test('Hooks: asynchronous completion is single-shot even after duplicate calls and timeout', function()
    withRestoredExecutionGlobals(function()
        local completeHook
        local timeoutHook
        local completed = 0
        local results
        SetTimeout = function(delay, callback)
            eq(delay, Hooks.ASYNC_TIMEOUT_MS)
            timeoutHook = callback
        end

        Hooks.registerHook('test:async:duplicate', function()
            return function(done) completeHook = done end
        end)
        Hooks.runHook('test:async:duplicate', function(value)
            completed = completed + 1
            results = value
        end)

        eq(completed, 0)
        completeHook(true)
        completeHook(false)
        timeoutHook()
        eq(completed, 1)
        eq(results[1], true)
    end)
end)

test('Hooks: async starter does not run after its timeout settles', function()
    withRestoredExecutionGlobals(function()
        local timeoutHook
        local startThread
        local starterCalls = 0
        local results
        SetTimeout = function(_delay, callback) timeoutHook = callback end
        Citizen.CreateThread = function(callback) startThread = callback end

        Hooks.registerHook('test:async:timeout-before-start', function()
            return function(done)
                starterCalls = starterCalls + 1
                done(true)
            end
        end)
        Hooks.runHook('test:async:timeout-before-start', function(value) results = value end)

        eq(starterCalls, 0)
        timeoutHook()
        startThread()
        eq(starterCalls, 0)
        eq(results[1], false)
    end)
end)

test('execute: awaits an async before-hook timeout and ignores its late callback', function()
    withRestoredExecutionGlobals(function()
        local timeoutHook
        local completeHook
        local awaitCalls = 0
        local handlerCalls = 0
        local savedAwait = Citizen.Await
        PolicyService = nil
        SetTimeout = function(delay, callback)
            eq(delay, Hooks.ASYNC_TIMEOUT_MS)
            timeoutHook = callback
        end
        Citizen.Await = function(pending)
            awaitCalls = awaitCalls + 1
            timeoutHook()
            completeHook(true)
            return savedAwait(pending)
        end

        Hooks.registerHook('action:before:test:public-timeout', function()
            return function(done) completeHook = done end
        end)
        ActionService.register('test:public-timeout', function() handlerCalls = handlerCalls + 1; return true end)

        local ok, reason = ActionService.execute(nil, 'test:public-timeout', {})
        eq(awaitCalls, 1)
        eq(ok, false)
        eq(reason, 'veto')
        eq(handlerCalls, 0)
    end)
end)

test('execute: after-hook timeout keeps the successful outcome after late callback', function()
    withRestoredExecutionGlobals(function()
        local timeoutHook
        local completeHook
        local awaitCalls = 0
        local savedAwait = Citizen.Await
        PolicyService = nil
        SetTimeout = function(delay, callback)
            eq(delay, Hooks.ASYNC_TIMEOUT_MS)
            timeoutHook = callback
        end
        Citizen.Await = function(pending)
            awaitCalls = awaitCalls + 1
            timeoutHook()
            completeHook(false)
            return savedAwait(pending)
        end

        Hooks.registerHook('action:after:test:public-after-timeout', function()
            return function(done) completeHook = done end
        end)
        ActionService.register('test:public-after-timeout', function() return true end)

        local ok, reason = ActionService.execute(nil, 'test:public-after-timeout', {})
        eq(awaitCalls, 1)
        eq(ok, true)
        eq(reason, 'ok')
    end)
end)

--------------------------------------------------------------------------------
-- Runner
--------------------------------------------------------------------------------
print('Running ActionService unit tests\n')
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
