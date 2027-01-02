local function loadTranslatedPlayer(root)
    dofile(root .. '/core/shared/Translations.lua')
    dofile(root .. '/core/locales/en.lua')
    dofile(root .. '/core/locales/de.lua')

    return function(locale)
        return {
            getSource = function() return 7 end,
            getEffectiveLocale = function() return locale end,
            _ = function(self, key, params)
                return Translations._(key, params, self:getEffectiveLocale())
            end,
        }
    end
end

return loadTranslatedPlayer
