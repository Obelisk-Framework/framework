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
dofile(ROOT .. '/core/server/Services/Hooks.lua')

-- ActionService.lua registers a net event handler via Obelisk.onClient at
-- module load time. These tests don't exercise the event handler, so a
-- minimal stub is enough to let the file load.
_G.Obelisk = _G.Obelisk or {}
_G.Obelisk.onClient = function() end
_G.Obelisk.emit = function() end
_G.Obelisk.emitClient = function() end

dofile(ROOT .. '/core/server/Services/ActionService.lua')

-- ActionService.register now defers its DB write until Database.isReady()
-- returns true (it queues into ActionService.pendingRegistrations otherwise).
-- These tests fake Database.executeQuery to model a live database, so mark
-- the database ready here too, otherwise register() would just queue and
-- none of the assertions below (which check the fake `actions` table
-- immediately after calling register) would see a row.
Database.ready = true
Database.registerPrimaryKey('actions', 'id', 'uuid')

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
local function allowPolicies()
    return { check = function(_, _, _, callback) callback(true) end }
end
PolicyService = allowPolicies()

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
--- database. Resets between tests.
---
--- Also resets ActionService's own registry/pendingRegistrations/idToActionId
--- for the duration of the test. ActionService.register now caches entry.dbId
--- once an actionId has been persisted, and skips talking to the DB again for
--- that actionId (see flushPendingRegistrations). Since these tables are
--- module-level globals shared across every test in this file, leaving them
--- in place would let a dbId cached by an earlier test hide the DB calls a
--- later test expects to observe against its own fresh fake table.
local function withFakeActionsTable(fn)
    local rows = {}
    local nextId = 1
    local inserts, updates = 0, 0

    local savedRegistry = ActionService.registry
    local savedIdToActionId = ActionService.idToActionId
    local savedPending = ActionService.pendingRegistrations
    local savedPendingSet = ActionService.pendingRegistrationSet
    ActionService.registry = {}
    ActionService.idToActionId = {}
    ActionService.pendingRegistrations = {}
    ActionService.pendingRegistrationSet = {}

    local original = Database.executeQuery
    Database.executeQuery = function(query, params)
        if query:find('SELECT', 1, true) and query:find('FROM `actions`', 1, true) then
            if not params or not params[1] then return rows end
            for _, row in ipairs(rows) do
                if row.name == params[1] then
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
            local row = {}
            local i = 0
            for col in columnList:gmatch('`([^`]+)`') do
                i = i + 1
                row[col] = params[i]
            end
            table.insert(rows, row)
            inserts = inserts + 1
            return {affectedRows = 1}
        elseif query:find('UPDATE', 1, true) then
            updates = updates + 1
            return {affectedRows = 1}
        end
        return {}
    end

    local ok, err = pcall(fn, function() return {rows = rows, inserts = inserts, updates = updates} end)
    Database.executeQuery = original
    ActionService.registry = savedRegistry
    ActionService.idToActionId = savedIdToActionId
    ActionService.pendingRegistrations = savedPending
    ActionService.pendingRegistrationSet = savedPendingSet
    if not ok then error(err, 2) end
end

test('register: a brand-new actionId inserts exactly one row', function()
    withFakeActionsTable(function(get)
        ActionService.register('test:foo', function() end, {label = 'Foo'})
        local state = get()
        eq(#state.rows, 1)
        eq(state.rows[1].name, 'test:foo')
    end)
end)

test('register: registering the same actionId twice never inserts a second row', function()
    withFakeActionsTable(function(get)
        ActionService.register('test:foo', function() end, {label = 'Foo'})
        ActionService.register('test:foo', function() end, {label = 'Foo v2'})
        local state = get()
        eq(#state.rows, 1)
    end)
end)

test('getId: returns a UUID for a registered action name', function()
    withFakeActionsTable(function()
        ActionService.register('test:bar', function() end, {})
        truthy(UUID.isValid(ActionService.getId('test:bar')), 'getId returns a UUID')
    end)
end)

test('getId: returns nil for an action name that was never registered', function()
    eq(ActionService.getId('test:never-registered'), nil)
end)

test('resolve: action name and UUID resolve to the same runtime entry', function()
    withFakeActionsTable(function()
        ActionService.register('test:baz', function() end, {})
        local id = ActionService.getId('test:baz')
        eq(ActionService.resolveDbId(id), 'test:baz')
        eq(ActionService.resolve(id), ActionService.resolve('test:baz'))
    end)
end)

test('resolve: rejects numeric and unknown UUID references', function()
    eq(ActionService.resolve(999999), nil)
    eq(ActionService.resolve(UUID.generate()), nil)
end)

test('pre-DB registration exposes no provisional UUID and flush uses the persisted row ID', function()
    withFakeActionsTable(function()
        local oldReady = Database.ready
        Database.ready = false
        ActionService.register('test:pre-db', function() end, {})
        eq(ActionService.getId('test:pre-db'), nil)
        eq(ActionService.resolve('test:pre-db').name, 'test:pre-db')
        Database.ready = true
        ActionService.flushPendingRegistrations()
        truthy(UUID.isValid(ActionService.getId('test:pre-db')))
        Database.ready = oldReady
    end)
end)

test('queued registration emits one availability change after its UUID mapping is installed', function()
    local oldEmit = Obelisk.emit
    local emitted = {}
    Obelisk.emit = function(eventName, ...)
        emitted[#emitted + 1] = {eventName, ...}
    end
    local ok, err = pcall(function()
        withFakeActionsTable(function()
            local oldReady = Database.ready
            Database.ready = false
            local checkOk, checkError = pcall(function()
                ActionService.register('test:late', function() end, {})
                eq(#emitted, 0, 'a provisional action name does not publish availability')
                Database.ready = true
                ActionService.flushPendingRegistrations()
                eq(#emitted, 1, 'availability is announced once after persistence')
                eq(emitted[1][1], 'core:server:action-availability-changed')
                eq(emitted[1][2], 'test:late')
                eq(emitted[1][3], true)
                eq(emitted[1][4], ActionService.getId('test:late'))
            end)
            Database.ready = oldReady
            if not checkOk then error(checkError) end
        end)
    end)
    Obelisk.emit = oldEmit
    if not ok then error(err) end
end)

test('register rejects UUID-shaped business names', function()
    eq(pcall(ActionService.register, UUID.generate(), function() end, {}), false)
end)

test('unregister removes a queued action before it acquires a persisted UUID', function()
    withFakeActionsTable(function(get)
        local oldReady = Database.ready
        Database.ready = false
        ActionService.register('test:cancelled', function() end, {})
        eq(ActionService.unregister('test:cancelled'), true)
        Database.ready = true
        ActionService.flushPendingRegistrations()
        eq(ActionService.resolve('test:cancelled'), nil)
        eq(#get().rows, 0)
        Database.ready = oldReady
    end)
end)

test('getCatalog includes persisted actions with runtime availability', function()
    withFakeActionsTable(function(get)
        ActionService.register('test:live', function() end, {label = 'Live'})
        local staleId = UUID.generate()
        table.insert(get().rows, {
            id = staleId, name = 'test:stale', label = 'Old action',
            description = 'No runtime handler', options = '{}', enabled = 1,
        })

        local catalog = ActionService.getCatalog()
        eq(#catalog, 2)
        local byName = {}
        for _, row in ipairs(catalog) do byName[row.name] = row end
        eq(byName['test:live'].available, true)
        eq(byName['test:stale'].id, staleId)
        eq(byName['test:stale'].available, false)
        eq(ActionService.resolve(staleId), nil)
    end)
end)

test('UUID execute keeps policy and hook references canonicalized to action names', function()
    withFakeActionsTable(function()
        local handlerCalls, hooks, policyReference = 0, {}, nil
        ActionService.register('test:canonical', function() handlerCalls = handlerCalls + 1 end, {})
        local id = ActionService.getId('test:canonical')
        local oldHooks, oldPolicy = Hooks, PolicyService
        Hooks = {runHook = function(name, callback)
            hooks[#hooks + 1] = name
            callback({})
        end}
        PolicyService = {check = function(_, resourceType, reference, callback)
            eq(resourceType, 'action')
            policyReference = reference
            callback(true)
        end}

        local ok, reason = ActionService.execute(nil, id, {})
        eq(ok, true)
        eq(reason, 'ok')
        eq(handlerCalls, 1)
        eq(policyReference, 'test:canonical')
        eq(hooks[1], 'action:before:test:canonical')
        eq(hooks[2], 'action:after:test:canonical')
        Hooks, PolicyService = oldHooks, oldPolicy
    end)
end)

test('execute: returns the final successful handler outcome', function()
    ActionService.registry['test:execute-ok'] = {name = 'test:execute-ok', handler = function() return true end}
    local ok, reason = ActionService.execute(nil, 'test:execute-ok', {})
    eq(ok, true)
    eq(reason, 'ok')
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
    ActionService.registry['test:execute-false'] = {name = 'test:execute-false', handler = function() return false, 'no funds' end}
    local ok, reason = ActionService.execute(nil, 'test:execute-false', {})
    eq(ok, false)
    eq(reason, 'error')
end)

test('execute: reports a before-hook veto and skips the handler', function()
    withRestoredExecutionGlobals(function()
        PolicyService = allowPolicies()
        local handlerCalls = 0
        Hooks.registerHook('action:before:test:execute-veto', function() return false end)
        ActionService.registry['test:execute-veto'] = {
            name = 'test:execute-veto',
            handler = function() handlerCalls = handlerCalls + 1; return true end
        }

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
        ActionService.registry['test:execute-denied'] = {
            name = 'test:execute-denied', id = UUID.generate(),
            handler = function() handlerCalls = handlerCalls + 1; return true end
        }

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
    local originalRegistry = ActionService.registry
    local originalPolicyService, originalNotificationService = PolicyService, NotificationService
    local denialReason, notifications, handlerCalls = nil, {}, 0

    PolicyService = { check = function(_, _, _, callback) callback(false, denialReason) end }
    NotificationService = { notify = function(_, notification) notifications[#notifications + 1] = notification end }
    ActionService.registry = {
        ['test:denied'] = { id = UUID.generate(), name = 'test:denied', handler = function() handlerCalls = handlerCalls + 1 end },
    }

    local player = translatedPlayer('de')
    ActionService.execute(player, 'test:denied', {})
    eq(notifications[1].title, 'Zugriff verweigert')
    eq(notifications[1].description, 'Du kannst diese Aktion nicht ausführen')

    denialReason = 'Membership required'
    ActionService.execute(player, 'test:denied', {})
    eq(notifications[2].description, 'Membership required')
    eq(handlerCalls, 0, 'denied action handler must not run')

    ActionService.registry = originalRegistry
    PolicyService, NotificationService = originalPolicyService, originalNotificationService
end)

test('execute: before-hook errors veto and skip the action', function()
    withRestoredExecutionGlobals(function()
        PolicyService = allowPolicies()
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
            ActionService.registry[case.actionId] = {
                name = case.actionId,
                handler = function() handlerCalls = handlerCalls + 1; return true end
            }

            local ok, reason = ActionService.execute(nil, case.actionId, {})
            eq(ok, false)
            eq(reason, 'veto')
            eq(handlerCalls, 0)
        end
    end)
end)

test('execute: after-hook error keeps the successful outcome', function()
    withRestoredExecutionGlobals(function()
        PolicyService = allowPolicies()
        local handlerCalls = 0
        local afterHookCalls = 0
        Hooks.registerHook('action:after:test:execute-after-hook-error', function()
            afterHookCalls = afterHookCalls + 1
            error('synchronous after-hook failure')
        end)
        ActionService.registry['test:execute-after-hook-error'] = {
            name = 'test:execute-after-hook-error',
            handler = function() handlerCalls = handlerCalls + 1; return true end
        }

        local ok, reason = ActionService.execute(nil, 'test:execute-after-hook-error', {})
        eq(ok, true)
        eq(reason, 'ok')
        eq(handlerCalls, 1)
        eq(afterHookCalls, 1)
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
        PolicyService = allowPolicies()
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
        ActionService.registry['test:public-timeout'] = {
            name = 'test:public-timeout',
            handler = function() handlerCalls = handlerCalls + 1; return true end
        }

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
        PolicyService = allowPolicies()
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
        ActionService.registry['test:public-after-timeout'] = {name = 'test:public-after-timeout', handler = function() return true end}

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
