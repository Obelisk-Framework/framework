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
dofile(ROOT .. '/core/shared/Utils/Math.lua')
dofile(ROOT .. '/core/shared/Settings.lua')
Settings.actions = { defaultCooldown = 0 }

-- ActionService and InteractionService register client handlers at load time.
_G.Obelisk = _G.Obelisk or {}
_G.Obelisk.onClient = _G.Obelisk.onClient or function() end
local eventHandlers = {}
local originalOn = _G.Obelisk.on
_G.Obelisk.on = function(name, handler)
    eventHandlers[name] = handler
    if originalOn then return originalOn(name, handler) end
end

dofile(ROOT .. '/core/server/Services/ActionService.lua')

-- The interaction integration below uses the real ActionService and Hooks
-- implementations, with just the spatial natives stubbed in memory.
_G.Obelisk.emitClient = function() end
dofile(ROOT .. '/core/server/Services/InteractionService.lua')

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
    local savedRegistry = ActionService.registry
    local savedSettings, savedGetGameTimer = Settings, GetGameTimer
    local savedCooldowns, savedRunHook = ActionService.cooldowns, Hooks.runHook
    local ok, err = pcall(fn)
    PolicyService, NotificationService = savedPolicyService, savedNotificationService
    SetTimeout = savedSetTimeout
    Citizen.Await, Citizen.CreateThread = savedAwait, savedCreateThread
    ActionService.registry = savedRegistry
    Settings, GetGameTimer = savedSettings, savedGetGameTimer
    ActionService.cooldowns, Hooks.runHook = savedCooldowns, savedRunHook
    if not ok then error(err, 2) end
end

local function withCooldownState(fn)
    withRestoredExecutionGlobals(function()
        local now = 1000
        Settings = { actions = { defaultCooldown = 1000 } }
        GetGameTimer = function() return now end
        ActionService.cooldowns = {}
        ActionService.registry = {}
        PolicyService = nil
        NotificationService = nil
        Hooks.runHook = function(_, callback) callback({}) end
        fn(function(value) now = value end)
    end)
end

local function cooldownPlayer(source)
    return { getSource = function() return source end }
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
    ActionService.registry = {}
    ActionService.idToActionId = {}
    ActionService.pendingRegistrations = {}

    local original = Database.executeQuery
    Database.executeQuery = function(query, params)
        if query:find('SELECT', 1, true) and query:find('FROM `actions`', 1, true) then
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
    ActionService.registry = savedRegistry
    ActionService.idToActionId = savedIdToActionId
    ActionService.pendingRegistrations = savedPending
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

test('execute: returns the final successful handler outcome', function()
    ActionService.registry['test:execute-ok'] = {handler = function() return true end}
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
    ActionService.registry['test:execute-false'] = {handler = function() return false, 'no funds' end}
    local ok, reason = ActionService.execute(nil, 'test:execute-false', {})
    eq(ok, false)
    eq(reason, 'error')
end)

test('execute: reports a before-hook veto and skips the handler', function()
    withRestoredExecutionGlobals(function()
        PolicyService = nil
        local handlerCalls = 0
        Hooks.registerHook('action:before:test:execute-veto', function() return false end)
        ActionService.registry['test:execute-veto'] = {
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
        ['test:denied'] = { handler = function() handlerCalls = handlerCalls + 1 end },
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
            ActionService.registry[case.actionId] = {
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
        PolicyService = nil
        local handlerCalls = 0
        local afterHookCalls = 0
        Hooks.registerHook('action:after:test:execute-after-hook-error', function()
            afterHookCalls = afterHookCalls + 1
            error('synchronous after-hook failure')
        end)
        ActionService.registry['test:execute-after-hook-error'] = {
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
        ActionService.registry['test:public-timeout'] = {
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
        ActionService.registry['test:public-after-timeout'] = {handler = function() return true end}

        local ok, reason = ActionService.execute(nil, 'test:public-after-timeout', {})
        eq(awaitCalls, 1)
        eq(ok, true)
        eq(reason, 'ok')
    end)
end)

test('execute: cooldown charges once per player and action after a successful invocation', function()
    withCooldownState(function()
        local calls = 0
        ActionService.registry['test:cooldown-default'] = {
            handler = function() calls = calls + 1; return true end,
        }
        local firstPlayer, secondPlayer = cooldownPlayer(101), cooldownPlayer(102)

        local ok, reason = ActionService.execute(firstPlayer, 'test:cooldown-default', {})
        eq(ok, true)
        eq(reason, 'ok')
        ok, reason = ActionService.execute(firstPlayer, 'test:cooldown-default', {})
        eq(ok, false)
        eq(reason, 'denied')
        eq(calls, 1)

        ok = ActionService.execute(secondPlayer, 'test:cooldown-default', {})
        eq(ok, true, 'a different player has an independent cooldown')
        ActionService.registry['test:other-action'] = {
            handler = function() calls = calls + 1; return true end,
        }
        ok = ActionService.execute(firstPlayer, 'test:other-action', {})
        eq(ok, true, 'a different action has an independent cooldown')
        eq(calls, 3)
    end)
end)

test('execute: action cooldown overrides the default and zero disables it', function()
    withCooldownState(function(setNow)
        local calls = 0
        ActionService.registry['test:cooldown-override'] = {
            handler = function() calls = calls + 1; return true end,
            options = { cooldown = 250 },
        }
        ActionService.registry['test:cooldown-disabled'] = {
            handler = function() calls = calls + 1; return true end,
            options = { cooldown = 0 },
        }
        local player = cooldownPlayer(103)

        eq(ActionService.execute(player, 'test:cooldown-override', {}), true)
        eq(ActionService.execute(player, 'test:cooldown-override', {}), false)
        eq(ActionService.execute(player, 'test:cooldown-disabled', {}), true)
        eq(ActionService.execute(player, 'test:cooldown-disabled', {}), true)
        setNow(1250)
        eq(ActionService.execute(player, 'test:cooldown-override', {}), true)
        eq(calls, 4)
    end)
end)

test('execute: policy denial does not charge the action cooldown', function()
    withCooldownState(function()
        local calls = 0
        local player = cooldownPlayer(105)
        ActionService.registry['test:cooldown-access'] = {
            handler = function() calls = calls + 1; return true end,
        }
        PolicyService = { check = function(_, _, _, callback) callback(false, 'restricted') end }
        local ok, reason = ActionService.execute(player, 'test:cooldown-access', {})
        eq(ok, false)
        eq(reason, 'denied')
        PolicyService = nil
        ok = ActionService.execute(player, 'test:cooldown-access', {})
        eq(ok, true)
        eq(calls, 1)
    end)
end)

test('playerDropped: clears that player cooldown state', function()
    withCooldownState(function()
        local player = cooldownPlayer(106)
        ActionService.registry['test:cooldown-disconnect'] = {
            handler = function() return true end,
        }
        eq(ActionService.execute(player, 'test:cooldown-disconnect', {}), true)
        eq(ActionService.execute(player, 'test:cooldown-disconnect', {}), false)
        _G.source = 106
        eventHandlers.playerDropped()
        _G.source = nil
        eq(ActionService.execute(player, 'test:cooldown-disconnect', {}), true)
    end)
end)

test('InteractionService selectors authorize access only and use real actions/hooks with stale-state guards', function()
    withRestoredExecutionGlobals(function()
        local source, currentPed = 120, 1120
        Settings = { actions = { defaultCooldown = 1000 } }
        GetGameTimer = function() return 1000 end
        ActionService.cooldowns = {}
        InteractionService.registry, InteractionService.byDbId, InteractionService.nextId = {}, {}, 1
        InteractionService.setAccessContextResolver(nil)
        local player = {
            getSource = function() return source end,
            getPosition = function() return { x = 0, y = 0, z = 0 }, currentPed end,
        }
        ActionService.registry = {}
        local actionId = 'test:interaction-selector-lifecycle'
        local first = InteractionService.registerFromDb(1201, {
            x = 0.5, y = 0, z = 0, action = actionId, options = { shopId = 12 },
        })
        local second = InteractionService.registerFromDb(1202, {
            x = 1, y = 0, z = 0, action = actionId, options = { shopId = 13 },
        })

        local policyChecks, handled, usedIds, beforeCalls, afterCalls = {}, {}, {}, 0, 0
        ActionService.registry[actionId] = {
            handler = function(_, data)
                handled[#handled + 1] = data.interactionId
                return true
            end,
            options = { cooldown = 0 },
        }
        Hooks.registerHook('action:before:' .. actionId, function() beforeCalls = beforeCalls + 1 end)
        Hooks.registerHook('action:after:' .. actionId, function() afterCalls = afterCalls + 1 end)
        Hooks.registerHook('interaction:use', function(_, interaction)
            usedIds[#usedIds + 1] = interaction.id
        end)

        PolicyService = { check = function(_, resourceType, resourceId, callback, options)
            if options then
                eq(callback, nil)
                eq(options.accessOnly, true)
                policyChecks[#policyChecks + 1] = { resourceType, resourceId }
            elseif callback then
                callback(true)
            end
            return true
        end }
        local allowed, selected = InteractionService.authorize(player, {
            action = actionId, options = { shopId = '12' },
        })
        eq(allowed, true)
        eq(selected.id, first)
        eq(#policyChecks, 2)
        eq(policyChecks[1][1], 'action')
        eq(policyChecks[2][1], 'interaction')
        eq(policyChecks[2][2], 1201)
        eq(ActionService.cooldowns[source], nil, 'authorization does not reserve a cooldown')
        eq(#handled, 0)
        eq(beforeCalls, 0)
        eq(#usedIds, 0)

        InteractionService.use(player, { id = first })
        InteractionService.use(player, { action = actionId, options = { shopId = 13 } })
        eq(#handled, 2)
        eq(handled[1], first)
        eq(handled[2], second)
        eq(beforeCalls, 2)
        eq(afterCalls, 2)
        eq(usedIds[1], first)
        eq(usedIds[2], second)

        local staleCases = {
            function(id) InteractionService.setEnabled(id, false) end,
            function() currentPed = 2120 end,
        }
        for index, mutate in ipairs(staleCases) do
            local staleAction = 'test:interaction-stale-' .. index
            local staleId = InteractionService.register({
                x = 0.5, y = 0, z = 0, action = staleAction,
            })
            local staleHandlerCalls = 0
            ActionService.registry[staleAction] = {
                handler = function() staleHandlerCalls = staleHandlerCalls + 1; return true end,
            }
            Hooks.registerHook('action:before:' .. staleAction, function() mutate(staleId) end)
            Hooks.registerHook('action:after:' .. staleAction, function() afterCalls = afterCalls + 1 end)
            InteractionService.use(player, { id = staleId })
            eq(staleHandlerCalls, 0)
            eq(ActionService.cooldowns[source], nil, 'a stale interaction does not reserve a cooldown')
            eq(afterCalls, 2)
            eq(#usedIds, 2)
        end

        currentPed = 1120
        PolicyService = { check = function(_, resourceType, _, callback)
            if resourceType == 'action' then InteractionService.setEnabled(first, false) end
            if callback then callback(true) end
            return true
        end }
        InteractionService.use(player, { id = first })
        eq(beforeCalls, 2)
        eq(#handled, 2)
        eq(#usedIds, 2)

        InteractionService.setEnabled(first, true)
        PolicyService = nil
        Hooks.registerHook('action:after:' .. actionId, function(_, data)
            if data.interactionId == first then InteractionService.setEnabled(first, false) end
        end)
        InteractionService.use(player, { id = first })
        eq(#handled, 3)
        eq(#usedIds, 2)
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
