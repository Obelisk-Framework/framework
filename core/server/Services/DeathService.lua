DeathService = {}

function DeathService:handlePlayerDeath(player)
    Hooks.runHook('death:handle', function(results)
        for _, res in ipairs(results) do
            if res then
                return
            end
        end

        local ped = player:getPed()
        if not ped then return end
        SetEntityHealth(ped, GetEntityMaxHealth(ped))
    end, player)
end
