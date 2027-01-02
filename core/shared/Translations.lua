--- Shared translation registry used by server, client, and bundled locales.
Translations = {
    dictionaries = {},
    clientMessages = {},
}

local function normalizeLocale(locale)
    if type(locale) ~= 'string' or locale == '' then return nil end
    locale = string.lower((locale:gsub('_', '-')))
    if not locale:match('^[%a][%w%-]*$') then return nil end
    return locale
end

Translations.normalizeLocale = normalizeLocale

local configuredLocale = type(GetConvar) == 'function' and GetConvar('oblsk_locale', '') or ''
Translations.serverLocale = normalizeLocale(configuredLocale) or 'en'
Translations.locale = Translations.serverLocale

function Translations.getServerLocale()
    return normalizeLocale(Translations.serverLocale) or 'en'
end

--- Register one namespace/locale dictionary. Re-registering a locale merges keys.
function Translations.register(namespace, locale, messages)
    locale = normalizeLocale(locale)
    if type(namespace) ~= 'string' or not namespace:match('^[%w_-]+$') or not locale or type(messages) ~= 'table' then
        return false
    end

    local namespaceLocales = Translations.dictionaries[namespace]
    if not namespaceLocales then
        namespaceLocales = {}
        Translations.dictionaries[namespace] = namespaceLocales
    end

    local dictionary = namespaceLocales[locale]
    if not dictionary then
        dictionary = {}
        namespaceLocales[locale] = dictionary
    end

    for key, value in pairs(messages) do
        if type(key) == 'string' and type(value) == 'string' then
            dictionary[key] = value
        end
    end
    return true
end

local function splitKey(fullKey)
    if type(fullKey) ~= 'string' then return nil end
    return fullKey:match('^([%w_-]+)%.(.+)$')
end

local function lookup(namespace, key, locale)
    local namespaceLocales = Translations.dictionaries[namespace]
    local dictionary = namespaceLocales and namespaceLocales[locale]
    return dictionary and dictionary[key] or nil
end

local function localeChain(locale)
    local chain, seen = {}, {}
    local candidates = { normalizeLocale(locale), Translations.getServerLocale(), 'en' }
    for index = 1, 3 do
        local candidate = candidates[index]
        if candidate and not seen[candidate] then
            chain[#chain + 1] = candidate
            seen[candidate] = true
        end
    end
    return chain
end

local function resolve(namespace, key, locale)
    for _, candidate in ipairs(localeChain(locale)) do
        local message = lookup(namespace, key, candidate)
        if message ~= nil then return message end
    end
end

local function interpolate(message, params)
    if type(params) ~= 'table' then return message end
    return (message:gsub('{([%w_%-%.]+)}', function(name)
        local value = params[name]
        return value == nil and '{' .. name .. '}' or tostring(value)
    end))
end

--- Translate a namespaced key. Optional locale is used by Player:_ on the server.
_ = function(fullKey, params, locale)
    local namespace, key = splitKey(fullKey)
    if not namespace then return type(fullKey) == 'string' and fullKey or tostring(fullKey) end

    locale = normalizeLocale(locale) or normalizeLocale(Translations.locale) or Translations.getServerLocale()
    local message
    if locale == Translations.locale and type(Translations.clientMessages) == 'table' then
        message = Translations.clientMessages[fullKey]
    end
    message = message or resolve(namespace, key, locale) or fullKey
    return interpolate(message, params)
end
Translations._ = _

--- Build the flat, per-key-resolved payload shared with NUI.
function Translations.getMessages(locale)
    locale = normalizeLocale(locale) or Translations.getServerLocale()
    local messages = {}
    local keys = {}
    for _, candidate in ipairs(localeChain(locale)) do
        for namespace, namespaceLocales in pairs(Translations.dictionaries) do
            local dictionary = namespaceLocales[candidate]
            if dictionary then
                for key in pairs(dictionary) do
                    keys[namespace .. '.' .. key] = { namespace, key }
                end
            end
        end
    end

    for fullKey, parts in pairs(keys) do
        messages[fullKey] = resolve(parts[1], parts[2], locale) or fullKey
    end
    return messages
end

function Translations.getPayload(locale)
    locale = normalizeLocale(locale) or Translations.getServerLocale()
    return { locale = locale, messages = Translations.getMessages(locale) }
end

function Translations.getClientPayload()
    return Translations.currentPayload or Translations.getPayload(Translations.locale)
end

function Translations.applyClientPayload(payload)
    if type(payload) ~= 'table' or type(payload.messages) ~= 'table' then return false end
    Translations.locale = normalizeLocale(payload.locale) or 'en'
    Translations.clientMessages = payload.messages
    Translations.currentPayload = {
        locale = Translations.locale,
        messages = payload.messages,
    }
    return true
end

return Translations
