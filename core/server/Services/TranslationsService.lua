--- Builds and pushes locale payloads for the requesting player's client.
TranslationsService = {}

function TranslationsService.syncPlayer(player)
    local payload = Translations.getPayload(player:getEffectiveLocale())
    player:emit('core:client:translationsChanged', payload)
    return payload
end

Obelisk.onClient('core:client:ready', function(player)
    TranslationsService.syncPlayer(player)
end)

return TranslationsService
