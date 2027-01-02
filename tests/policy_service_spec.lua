--- Unit tests for PolicyService: policy registration and the
--- attach/detach/getPolicies pivot-model CRUD (ActionPolicy/InteractionPolicy).
--- Run from the repository root: lua5.4 tests/policy_service_spec.lua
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
dofile(ROOT .. '/core/server/Models/Policy.lua')
dofile(ROOT .. '/core/server/Models/ActionPolicy.lua')
dofile(ROOT .. '/core/server/Models/InteractionPolicy.lua')
dofile(ROOT .. '/core/server/Services/internal/DefinitionRegistry.lua')
dofile(ROOT .. '/core/server/Services/PolicyService.lua')

local makeFakeQueryBuilderModule = dofile(scriptDir .. 'support/fake_query_builder.lua')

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

local function falsy(v, msg)
    if v then error(msg or 'expected a falsy value', 2) end
end

local translatedPlayer = dofile(scriptDir .. 'support/translated_player.lua')(ROOT)

local function withFakeDb(fn, initialTables)
    local tables = initialTables or {}
    local original = QueryBuilder
    QueryBuilder = makeFakeQueryBuilderModule(tables)

    local ok, err = pcall(fn, tables)

    QueryBuilder = original
    if not ok then error(err, 2) end
end

test('register: policies are immediately discoverable and metadata hides validators', function()
    local first = PolicyService.register('test:registry-lookup', function() return true end, {role = {level = 2}})
    truthy(first)
    truthy(PolicyService.exists('test:registry-lookup'))

    local metadata = PolicyService.get('test:registry-lookup')
    eq(metadata.validator, nil)
    metadata.options.role.level = 9
    eq(PolicyService.get('test:registry-lookup').options.role.level, 2)
    truthy(PolicyService.getAll()['test:registry-lookup'])
end)

test('register: duplicate policies keep the first validator and report both sources', function()
    local messages = {}
    local originalPrint = print
    print = function(message) messages[#messages + 1] = tostring(message) end

    local first = PolicyService.register('test:duplicate-policy', function() return true end)
    local duplicate = PolicyService.register('test:duplicate-policy', function() return false end)
    print = originalPrint

    truthy(first)
    eq(duplicate, false)
    eq(PolicyService.register('test:duplicate-policy', function() return true end), false)
    truthy(messages[2]:find('Duplicate policy identifier "test:duplicate-policy"', 1, true))
    truthy(messages[2]:find('Keeping the first definition.', 1, true))
    local _, ownerCount = messages[2]:gsub('tests/policy_service_spec.lua:', '')
    eq(ownerCount, 2)

    local originalGetPolicies = PolicyService.getPolicies
    PolicyService.getPolicies = function()
        return {{policyId = 'test:duplicate-policy', config = {}}}
    end
    local allowed
    PolicyService.check(nil, 'action', 'test:duplicate-policy', function(result) allowed = result end)
    PolicyService.getPolicies = originalGetPolicies
    eq(allowed, true, 'the first validator remains active')
end)

test('sync: reuses persisted IDs, keeps database overrides, and resolves legacy policy links', function()
    local originalReady = Database.ready
    Database.ready = false
    local ok, err = pcall(function()
        withFakeDb(function(tables)
            tables.policies = {{
                id = 73,
                name = 'legacy-admin',
                identifier = 'test:stable-admin',
                label = 'Database label',
                description = 'Database description',
            }}
            tables.action_policy = {{
                id = 19,
                action_id = 'legacy-open',
                policy_id = 'legacy-admin',
                data = {role = 'moderator'},
            }}

            PolicyService.register('test:stable-admin', function() return true end, {label = 'Code label'})
            Database.ready = true
            local synced, reason = PolicyService.sync()
            eq(synced, true, reason)

            local policies = PolicyService.getPolicies('action', 'legacy-open')
            eq(#policies, 1)
            eq(policies[1].policyId, 'test:stable-admin')
            eq(policies[1].config.role, 'moderator')
            local persisted = 0
            local stableRow
            for _, row in ipairs(tables.policies) do
                if row.identifier == 'test:stable-admin' then
                    persisted = persisted + 1
                    stableRow = row
                end
            end
            eq(persisted, 1)
            eq(stableRow.id, 73)
            eq(stableRow.name, 'legacy-admin')
            eq(stableRow.label, 'Database label')
            eq(PolicyService.getDbId('test:stable-admin'), 73)
            eq(PolicyService.resolveIdentifier('legacy-admin'), 'test:stable-admin')
            eq(PolicyService.resolveDbId(73), 'test:stable-admin')

            local policyCount = #tables.policies
            PolicyService.register('test:late-policy', function() return true end, {label = 'Late'})
            eq(#tables.policies, policyCount + 1)
            eq(tables.policies[#tables.policies].identifier, 'test:late-policy')
            truthy(PolicyService.getDbId('test:late-policy'))

            policyCount = #tables.policies
            local repeated, repeatedReason = PolicyService.sync()
            eq(repeated, true, repeatedReason)
            eq(#tables.policies, policyCount)
            eq(#tables.action_policy, 1)
        end)
    end)
    Database.ready = originalReady
    if not ok then error(err, 2) end
end)

test('attach: fails when the policy was never registered', function()
    withFakeDb(function(tables)
        local ok = PolicyService.attach('action', 'refill_shops', 'nope', {})
        eq(ok, false)
        eq(tables.action_policy, nil)
    end)
end)

test('attach: inserts one action_policy row on first attach', function()
    withFakeDb(function(tables)
        PolicyService.register('is_admin', function() return true end)
        local ok = PolicyService.attach('action', 'refill_shops', 'is_admin', { level = 2 })
        truthy(ok)
        eq(#tables.action_policy, 1)
        eq(tables.action_policy[1].action_id, 'refill_shops')
        eq(tables.action_policy[1].policy_id, 'is_admin')
    end)
end)

test('attach: attaching the same policy twice updates the existing row, not a new one', function()
    withFakeDb(function(tables)
        PolicyService.register('is_admin', function() return true end)
        PolicyService.attach('action', 'refill_shops', 'is_admin', { level = 1 })
        PolicyService.attach('action', 'refill_shops', 'is_admin', { level = 5 })
        eq(#tables.action_policy, 1)

        local policies = PolicyService.getPolicies('action', 'refill_shops')
        eq(#policies, 1)
        eq(policies[1].config.level, 5)
    end)
end)

test('attach: interaction resource type writes to interaction_policy, not action_policy', function()
    withFakeDb(function(tables)
        PolicyService.register('within_distance', function() return true end)
        PolicyService.attach('interaction', 42, 'within_distance', { range = 3 })
        eq(tables.action_policy, nil)
        eq(#tables.interaction_policy, 1)
        eq(tables.interaction_policy[1].interaction_id, 42)
    end)
end)

test('attach: an unknown resource type raises', function()
    withFakeDb(function()
        PolicyService.register('is_admin', function() return true end)
        local ok, err = pcall(function()
            PolicyService.attach('bogus', 1, 'is_admin', {})
        end)
        falsy(ok)
        truthy(tostring(err):find('invalid resource type'))
    end)
end)

test('getPolicies: returns policyId + decoded config for every attached policy', function()
    withFakeDb(function()
        PolicyService.register('is_admin', function() return true end)
        PolicyService.register('cooldown', function() return true end)
        PolicyService.attach('action', 'refill_shops', 'is_admin', { level = 2 })
        PolicyService.attach('action', 'refill_shops', 'cooldown', { seconds = 30 })

        local policies = PolicyService.getPolicies('action', 'refill_shops')
        eq(#policies, 2)

        local byId = {}
        for _, p in ipairs(policies) do byId[p.policyId] = p.config end
        eq(byId.is_admin.level, 2)
        eq(byId.cooldown.seconds, 30)
    end)
end)

test('getPolicies: returns an empty table when nothing is attached', function()
    withFakeDb(function()
        eq(#PolicyService.getPolicies('action', 'no_policies_here'), 0)
    end)
end)

test('detach: a specific policyId removes only that row', function()
    withFakeDb(function(tables)
        PolicyService.register('is_admin', function() return true end)
        PolicyService.register('cooldown', function() return true end)
        PolicyService.attach('action', 'refill_shops', 'is_admin', {})
        PolicyService.attach('action', 'refill_shops', 'cooldown', {})

        PolicyService.detach('action', 'refill_shops', 'is_admin')

        eq(#tables.action_policy, 1)
        eq(tables.action_policy[1].policy_id, 'cooldown')
    end)
end)

test('detach: no policyId removes every attachment for that resource', function()
    withFakeDb(function(tables)
        PolicyService.register('is_admin', function() return true end)
        PolicyService.register('cooldown', function() return true end)
        PolicyService.attach('action', 'refill_shops', 'is_admin', {})
        PolicyService.attach('action', 'refill_shops', 'cooldown', {})
        PolicyService.attach('action', 'other_action', 'is_admin', {})

        PolicyService.detach('action', 'refill_shops')

        eq(#tables.action_policy, 1)
        eq(tables.action_policy[1].action_id, 'other_action')
    end)
end)

test('check: allows by default when no policies are attached', function()
    withFakeDb(function()
        local called, allowed = false, nil
        PolicyService.check({ getSource = function() return 1 end }, 'action', 'refill_shops', function(ok)
            called, allowed = true, ok
        end)
        truthy(called)
        eq(allowed, true)
    end)
end)

test('check: denies when an attached policy validator returns false', function()
    withFakeDb(function()
        PolicyService.register('always_deny', function() return false, 'nope' end)
        PolicyService.attach('action', 'refill_shops', 'always_deny', {})

        local allowed, reason
        PolicyService.check({ getSource = function() return 1 end }, 'action', 'refill_shops', function(ok, r)
            allowed, reason = ok, r
        end)
        eq(allowed, false)
        eq(reason, 'nope')
    end)
end)

test('check and checkSync: translate policy defaults and preserve custom reasons', function()
    local scenarios = {
        {
            name = 'policy denial',
            validator = function() return false end,
            expected = 'Zugriff durch Richtlinie verweigert',
        },
        {
            name = 'validator error',
            validator = function() error('validator failed') end,
            expected = 'Richtlinienprüfung fehlgeschlagen',
        },
        {
            name = 'custom denial',
            validator = function() return false, 'Benutzerdefinierter Grund' end,
            expected = 'Benutzerdefinierter Grund',
        },
    }

    for _, method in ipairs({ 'check', 'checkSync' }) do
        for _, scenario in ipairs(scenarios) do
            local actualAllowed, actualReason
            withFakeDb(function()
                local policyId = 'test_denial:' .. method .. ':' .. scenario.name
                PolicyService.register(policyId, scenario.validator)
                PolicyService.attach('action', policyId, policyId, {})
                local player = translatedPlayer('de')

                if method == 'check' then
                    PolicyService.check(player, 'action', policyId, function(allowed, reason)
                        actualAllowed, actualReason = allowed, reason
                    end)
                else
                    actualAllowed, actualReason = PolicyService.checkSync(player, 'action', policyId)
                end
            end)

            eq(actualAllowed, false, method .. ' ' .. scenario.name .. ' denied')
            eq(actualReason, scenario.expected, method .. ' ' .. scenario.name .. ' reason')
        end
    end
end)

--------------------------------------------------------------------------------
-- Runner
--------------------------------------------------------------------------------
print('Running PolicyService unit tests\n')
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
