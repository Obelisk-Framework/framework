--- Unit coverage for shared translations and their NUI sync path.
local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(actual, expected, message)
    if actual ~= expected then
        error((message or 'assertion failed') .. '\n  expected: ' .. tostring(expected) .. '\n  actual:   ' .. tostring(actual), 2)
    end
end

local function freshTranslations(serverLocale)
    _G.GetConvar = function(name, default)
        if name == 'oblsk_locale' then return serverLocale or default end
        return default
    end
    _G.Translations = nil
    dofile(ROOT .. '/core/shared/Translations.lua')
    dofile(ROOT .. '/core/locales/en.lua')
    dofile(ROOT .. '/core/locales/de.lua')
end

test('lookup resolves selected, server, then English per key', function()
    freshTranslations('fr')
    Translations.register('sample', 'en', {
        hello = 'Hello {name}',
        english_only = 'English fallback',
        placeholders = '{first_name} {user.name} {role-id} { first_name }',
    })
    Translations.register('sample', 'fr', {
        hello = 'Bonjour {name}',
        french_only = 'Français',
    })

    eq(_('sample.hello', { name = 'Ada' }), 'Bonjour Ada')
    eq(_('sample.placeholders', {
        first_name = 'Nia',
        ['user.name'] = 'Ada',
        ['role-id'] = 'Admin',
        [' first_name '] = 'Wrong',
    }), 'Nia Ada Admin { first_name }')
    eq(_('sample.french_only'), 'Français')
    eq(_('sample.english_only'), 'English fallback')
    eq(_('sample.missing'), 'sample.missing')
    eq(Translations._, _)
end)

test('explicit locale falls back to server locale and keeps missing params intact', function()
    freshTranslations('fr')
    Translations.register('sample', 'en', { greeting = 'Hello {name}' })
    Translations.register('sample', 'fr', { greeting = 'Salut {name}' })

    eq(Translations._('sample.greeting', nil, 'de'), 'Salut {name}')
    eq(Translations._('sample.greeting', { name = 'Lin' }, 'de'), 'Salut Lin')
end)

test('namespace validation matches resolvable keys and preserves nested message keys', function()
    freshTranslations('en')
    eq(Translations.register('bad.namespace', 'en', { hello = 'Rejected' }), false)
    eq(Translations.register('bad namespace', 'en', { hello = 'Rejected' }), false)
    eq(Translations.dictionaries['bad.namespace'], nil)
    eq(Translations.dictionaries['bad namespace'], nil)

    local namespace = 'sample_namespace-2'
    local key = 'forms.profile.display_name'
    eq(Translations.register(namespace, 'en', { [key] = 'Display name' }), true)
    eq(_(namespace .. '.' .. key), 'Display name')
    eq(Translations.getMessages('en')[namespace .. '.' .. key], 'Display name')
end)

test('getMessages returns a flat per-key resolved payload', function()
    freshTranslations('fr')
    Translations.register('sample', 'en', { hello = 'Hello', fallback = 'English' })
    Translations.register('sample', 'fr', { hello = 'Bonjour' })

    local messages = Translations.getPayload('de')
    eq(messages.locale, 'de')
    eq(messages.messages['sample.hello'], 'Bonjour')
    eq(messages.messages['sample.fallback'], 'English')
    eq(messages.messages['core.access_denied_title'], 'Zugriff verweigert')
end)

test('client bridge provides initial translations and forwards runtime updates', function()
    freshTranslations('en')
    Translations.register('sample', 'en', { hello = 'Hello {name}' })
    local nuiCallbacks, serverHandlers, nuiEvents = {}, {}, {}
    _G.WebView = {
        on = function(name, callback) nuiCallbacks[name] = callback end,
        emit = function(name, payload) nuiEvents[#nuiEvents + 1] = { name, payload } end,
    }
    _G.Obelisk = { onServer = function(name, callback) serverHandlers[name] = callback end }
    dofile(ROOT .. '/core/client/TranslationsService.lua')

    local initial = nuiCallbacks['core:client:getTranslations']({})
    eq(initial.locale, 'en')
    eq(initial.messages['sample.hello'], 'Hello {name}')

    local pushed = { locale = 'de', messages = { ['sample.hello'] = 'Hallo {name}' } }
    serverHandlers['core:client:translationsChanged'](pushed)
    eq(Translations.locale, 'de')
    eq(_('sample.hello', { name = 'Mia' }), 'Hallo Mia')
    eq(nuiEvents[1][1], 'core:client:translationsChanged')
    eq(nuiEvents[1][2], pushed)
    local afterRuntimePush = nuiCallbacks['core:client:getTranslations']({})
    eq(afterRuntimePush.locale, 'de')
    eq(afterRuntimePush.messages['sample.hello'], 'Hallo {name}', 'NUI reload keeps server-applied messages')
end)

test('server pushes the resolved payload on client readiness', function()
    freshTranslations('fr')
    Translations.register('sample', 'en', { hello = 'Hello' })
    Translations.register('sample', 'fr', { hello = 'Bonjour' })
    Translations.serverLocale = 'de'
    local readyHandler
    _G.Obelisk = {
        onClient = function(name, callback)
            eq(name, 'core:client:ready')
            readyHandler = callback
        end,
    }
    _G.TranslationsService = nil
    dofile(ROOT .. '/core/server/Services/TranslationsService.lua')

    local sent, localeOverride = nil, 'fr'
    local player = {
        getEffectiveLocale = function() return localeOverride or Translations.getServerLocale() end,
        emit = function(_, event, payload) sent = { event, payload } end,
    }
    readyHandler(player)
    eq(sent[1], 'core:client:translationsChanged')
    eq(sent[2].locale, 'fr')
    eq(sent[2].messages['sample.hello'], 'Bonjour')

    localeOverride = nil
    TranslationsService.syncPlayer(player)
    eq(sent[2].locale, 'de', 'cleared player locale falls back to server locale')
    eq(sent[2].messages['core.access_denied_title'], 'Zugriff verweigert')
end)

for _, current in ipairs(tests) do
    local ok, err = pcall(current.fn)
    if ok then
        passed = passed + 1
        print('  ok   - ' .. current.name)
    else
        failures[#failures + 1] = current.name
        print('  FAIL - ' .. current.name)
        print('         ' .. tostring(err):gsub('\n', '\n         '))
    end
end

print(string.format('\n%d passed, %d failed', passed, #failures))
os.exit(#failures == 0 and 0 or 1)
