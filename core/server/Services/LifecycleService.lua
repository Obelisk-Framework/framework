--- Ordered server lifecycle hooks for modules and plugins.
LifecycleService = {registrations = {}, order = {}, context = {}, stage = 0}

local phases = {register = 1, boot = 2, start = 3}
local function key(kind, name) return kind .. ':' .. name end

function LifecycleService.register(kind, name, callbacks)
    if LifecycleService.stage ~= 0 then error('lifecycle registration is closed', 2) end
    if kind ~= 'module' and kind ~= 'plugin' then error('lifecycle kind must be module or plugin', 2) end
    if type(name) ~= 'string' or name == '' then error('lifecycle component name is required', 2) end
    if type(callbacks) ~= 'table' then error('lifecycle callbacks must be a table', 2) end
    local id = key(kind, name)
    if LifecycleService.registrations[id] then error('lifecycle already registered for ' .. id, 2) end
    for phase, callback in pairs(callbacks) do
        if phase ~= 'register' and phase ~= 'boot' and phase ~= 'start' and phase ~= 'stop' then
            error('unknown lifecycle phase ' .. tostring(phase), 2)
        end
        if type(callback) ~= 'function' then error(id .. '.' .. phase .. ' must be a function', 2) end
    end
    LifecycleService.registrations[id] = callbacks
end

local function invoke(component, phase, context)
    local callback = LifecycleService.registrations[key(component.kind, component.name)]
    if not callback or not callback[phase] then return true end
    local label = component.kind .. ' ' .. component.name .. ' ' .. phase
    local ok, result, reason = pcall(callback[phase], context, component.name, component.kind)
    if ok and result ~= false then return true end
    local message = label .. ' failed: ' .. tostring(ok and (reason or 'returned false') or result)
    print('[Lifecycle] ' .. message)
    return false, message
end

--- Run phases in package order; stop always runs in reverse order.
--- Startup phases must run register, boot, start, exactly once and in order.
function LifecycleService.run(phase, order, context)
    if phase ~= 'stop' and not phases[phase] then return false, 'unknown lifecycle phase ' .. tostring(phase) end
    if order then LifecycleService.order, LifecycleService.context = order, context or {} end
    if phase == 'stop' then
        if LifecycleService.stage == 4 then return true end
        local firstError
        for index = #LifecycleService.order, 1, -1 do
            local ok, err = invoke(LifecycleService.order[index], phase, LifecycleService.context)
            if not ok and not firstError then firstError = err end
        end
        LifecycleService.stage = 4
        return firstError == nil, firstError
    end

    local expected = phases[phase] - 1
    if LifecycleService.stage ~= expected then
        return false, phase .. ' lifecycle phase is out of order'
    end
    for _, component in ipairs(LifecycleService.order) do
        local ok, err = invoke(component, phase, LifecycleService.context)
        if not ok then LifecycleService.stage = -1; return false, err end
    end
    LifecycleService.stage = phases[phase]
    return true
end

return LifecycleService
