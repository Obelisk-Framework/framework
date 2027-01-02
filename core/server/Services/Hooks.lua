Hooks = {}
local registeredHooks = {}

Hooks.ASYNC_TIMEOUT_MS = 5000

--- Register a hook callback for a specific hook event.
-- @param hookName string Event name to hook into.
-- @param callback function Function to call when hook runs.
function Hooks.registerHook(hookName, callback)
    if not registeredHooks[hookName] then
        registeredHooks[hookName] = {}
    end
    table.insert(registeredHooks[hookName], callback)
end

--- Run registered hooks sequentially; async hooks return a function(done).
-- The timeout applies only to returned starter functions; synchronous hooks run inline.
-- Errors and timeouts settle as false; each hook and the chain complete once.
-- @param hookName string Event name.
-- @param finalCallback function Called after every hook settles.
function Hooks.runHook(hookName, finalCallback, ...)
    local hooks = registeredHooks[hookName] or {}
    local results = {}
    local index = 1
    local args = {...}

    local function runNext()
        if index > #hooks then
            finalCallback(results)
            return
        end

        local hook = hooks[index]
        index = index + 1
        local settled = false

        local function settle(result)
            if settled then
                print("Hook '" .. hookName .. "' completed more than once")
                return
            end

            settled = true
            if result ~= nil then
                results[#results + 1] = result
            end
            runNext()
        end

        local ok, result = pcall(hook, table.unpack(args))
        if not ok then
            print(("Hook '%s' handler error: %s"):format(hookName, result))
            settle(false)
            return
        end

        if type(result) ~= 'function' then
            settle(result)
            return
        end

        SetTimeout(Hooks.ASYNC_TIMEOUT_MS, function()
            if not settled then
                print("Hook '" .. hookName .. "' timed out")
                settle(false)
            end
        end)

        -- Run the async starter separately so a yielding hook cannot block the
        -- timeout or keep an ActionService.execute waiter from being released.
        Citizen.CreateThread(function()
            if settled then return end

            local started, startError = pcall(result, settle)
            if not started then
                print(("Hook '%s' async handler error: %s"):format(hookName, startError))
                settle(false)
            end
        end)
    end

    runNext()
end

--- Run hooks and return their ordered results once the chain completes.
--- Keeps the callback-based runHook API available for existing callers and
--- supports both synchronous hooks and callback-starter hooks registered with
--- registerHook.
--- @param hookName string Event name.
--- @return table results
function Hooks.runHookAwaitable(hookName, ...)
    local pending = promise.new()
    local completed = false
    local results

    Hooks.runHook(hookName, function(hookResults)
        completed = true
        results = hookResults
        pending:resolve(hookResults)
    end, ...)

    if completed then
        return results
    end

    return Citizen.Await(pending)
end
