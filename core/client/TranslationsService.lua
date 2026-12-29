--- Bridges server-resolved translations to NUI and exposes the initial payload.
WebView.on('core:client:getTranslations', function()
    return Translations.getClientPayload()
end)

Obelisk.onServer('core:client:translationsChanged', function(payload)
    if not Translations.applyClientPayload(payload) then return end
    WebView.emit('core:client:translationsChanged', payload)
end)

return Translations
