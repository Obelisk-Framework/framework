--- Obelisk Framework Bootstrap (Client)
--- Initializes client-side systems

print([[
  ╔═══════════════════════════════════════╗
  ║   OBELISK FRAMEWORK - CLIENT INIT    ║
  ╚═══════════════════════════════════════╝
]])

-- Initialize NUI
Citizen.CreateThread(function()
    local ok, err = pcall(function()
        Wait(1000)

        -- Enable NUI focus for development
        SetNuiFocus(false, false)

        print('[Obelisk Client] NUI initialized')

        -- Request initial data from server
        Obelisk.emitServer('core:client:ready')

        print('[Obelisk Client] Ready')
    end)
    if ok then
        Obelisk._markReady()
    else
        print('[Obelisk Client] Startup failed: ' .. tostring(err))
        Obelisk._markFailed(err)
    end
end)

print('[Obelisk Client] Bootstrap complete')
