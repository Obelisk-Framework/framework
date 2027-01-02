--- Obelisk - shared event wrapper around FXServer's native event primitives.
--- Loaded on both server and client (covered by fxmanifest.lua's
--- 'core/shared/**/*.lua' shared_scripts glob, no manifest change needed).
--- Every method takes the full event name string; nothing here auto-namespaces.
---
--- Naming: onX / emitX names the event's ORIGIN side, and the function itself
--- lives on the OTHER side. emitClient sends to a client (called from the
--- server); onClient handles something a client sent (registered on the
--- server). emitServer sends to the server (called from the client);
--- onServer handles something the server sent (registered on the client).
Obelisk = {}

local readiness = { state = 'pending', callbacks = {} }

local function invokeReadinessCallback(callback, ready, reason)
    local ok, err = pcall(callback, ready, reason)
    if not ok then
        print('[Obelisk] readiness callback failed: ' .. tostring(err))
    end
end

--- Whether full framework startup has completed successfully on this side.
--- @return boolean
function Obelisk.isReady()
    return readiness.state == 'ready'
end

--- Run after full framework startup. If startup is pending, callback is queued;
--- if startup already completed or failed, callback runs immediately.
--- Callback receives (ready, failureReason). Consumer callback errors are logged.
--- @param callback fun(ready: boolean, failureReason: string|nil)
function Obelisk.ready(callback)
    if type(callback) ~= 'function' then
        error('Obelisk.ready requires a callback', 2)
    end

    if readiness.state == 'pending' then
        table.insert(readiness.callbacks, callback)
        return
    end

    invokeReadinessCallback(callback, readiness.state == 'ready', readiness.failure)
end

local function settleReadiness(state, reason)
    if readiness.state ~= 'pending' then return false end

    readiness.state = state
    readiness.failure = reason
    local callbacks = readiness.callbacks
    readiness.callbacks = {}
    for _, callback in ipairs(callbacks) do
        invokeReadinessCallback(callback, state == 'ready', reason)
    end
    return true
end

-- Bootstrap-only completion hooks. Consumer code should use ready()/isReady().
function Obelisk._markReady()
    return settleReadiness('ready')
end

function Obelisk._markFailed(reason)
    return settleReadiness('failed', tostring(reason or 'framework startup failed'))
end

local isServer = IsDuplicityVersion()

--- Trigger a local, same-side event (no networking).
--- @param eventName string
function Obelisk.emit(eventName, ...)
    TriggerEvent(eventName, ...)
end

--- Register a handler for a local, same-side event (or a global engine event
--- like playerJoining/playerConnecting/onResourceStop).
--- @param eventName string
--- @param callback function
function Obelisk.on(eventName, callback)
    AddEventHandler(eventName, callback)
end

--- Register a handler for state bag key changes.
--- bagFilter narrows to a bag-name prefix (e.g. 'entity:', 'player:') or '' for all bags.
--- callback receives (bagName, key, value, bagId, replicated).
--- @param keyName string
--- @param bagFilter string
--- @param callback function
function Obelisk.onStateBag(keyName, bagFilter, callback)
    AddStateBagChangeHandler(keyName, bagFilter, callback)
end

if isServer then
    --- Send an event to one client. Server only.
    --- @param eventName string
    --- @param player Player|number the recipient, or the literal -1 to broadcast to all clients
    function Obelisk.emitClient(eventName, player, ...)
        local target = player == -1 and -1 or player:getSource()
        TriggerClientEvent(eventName, target, ...)
    end

    --- Register a handler for an event a client sent via Obelisk.emitServer.
    --- The handler receives the resolved Player as its first argument, not a
    --- raw source. If PlayerService has no Player for this connection yet
    --- (only possible in the brief window before playerJoining fires, which
    --- no net event can reach), the event is dropped and logged rather than
    --- calling the handler with nil. Server only.
    --- @param eventName string
    --- @param callback function(player, ...)
    function Obelisk.onClient(eventName, callback)
        RegisterNetEvent(eventName)
        AddEventHandler(eventName, function(...)
            local player = PlayerService.get(source)
            if not player then
                print('[Obelisk] dropped ' .. eventName .. ': no Player for source ' .. tostring(source))
                return
            end
            callback(player, ...)
        end)
    end

    --- Register a command for connected players. Console invocations and
    --- sources without a Player are ignored. Native RegisterCommand remains
    --- available for commands that also accept console execution.
    --- @param name string
    --- @param handler function(player, args, rawCommand)
    --- @param restricted boolean|nil Passed through to native RegisterCommand
    function Obelisk.registerCommand(name, handler, restricted)
        RegisterCommand(name, function(source, args, rawCommand)
            if source == 0 then return end
            local player = PlayerService.get(source)
            if not player then return end
            handler(player, args, rawCommand)
        end, restricted == true)
    end

    function Obelisk.emitServer()
        error('Obelisk.emitServer can only be called from the client', 2)
    end

    function Obelisk.onServer()
        error('Obelisk.onServer can only be called from the client', 2)
    end

    --- Legacy name for stable, rate-limited client events. Security comes
    --- from server-side payload validation and authorization, not the name.
    --- @param eventName string
    --- @param callback function(player, ...) must enforce domain rules and replay safety
    --- @param options table|nil validate/authorize hooks and rateLimit overrides
    function Obelisk.onClientSecure(eventName, callback, options)
        SecureEventService.onClientSecure(eventName, callback, options)
    end

    --- @param eventName string
    --- @param player Player
    function Obelisk.emitClientSecure(eventName, player, ...)
        SecureEventService.emitClientSecure(eventName, player, ...)
    end

    function Obelisk.emitServerSecure()
        error('Obelisk.emitServerSecure can only be called from the client', 2)
    end

    function Obelisk.onServerSecure()
        error('Obelisk.onServerSecure can only be called from the client', 2)
    end
else
    --- Send an event to the server. Client only.
    --- @param eventName string
    function Obelisk.emitServer(eventName, ...)
        TriggerServerEvent(eventName, ...)
    end

    --- Register a handler for an event the server sent via Obelisk.emitClient.
    --- Client only.
    --- @param eventName string
    --- @param callback function
    function Obelisk.onServer(eventName, callback)
        RegisterNetEvent(eventName)
        AddEventHandler(eventName, callback)
    end

    function Obelisk.emitClient()
        error('Obelisk.emitClient can only be called from the server', 2)
    end

    function Obelisk.onClient()
        error('Obelisk.onClient can only be called from the server', 2)
    end

    --- @param eventName string
    --- @param callback function
    function Obelisk.onServerSecure(eventName, callback)
        SecureEventService.onServerSecure(eventName, callback)
    end

    --- @param eventName string
    function Obelisk.emitServerSecure(eventName, ...)
        SecureEventService.emitServerSecure(eventName, ...)
    end

    function Obelisk.emitClientSecure()
        error('Obelisk.emitClientSecure can only be called from the server', 2)
    end

    function Obelisk.onClientSecure()
        error('Obelisk.onClientSecure can only be called from the server', 2)
    end
end

return Obelisk
