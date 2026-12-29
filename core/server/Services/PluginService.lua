PluginService = {order = {}, descriptors = {}}
local function readArray(value, label)
    if value == nil then return {} end
    if type(value) ~= 'table' then return nil, nil, label .. ' must be an array' end
    local set, count, max = {}, 0, 0
    for index, name in pairs(value) do
        if type(index) ~= 'number' or index < 1 or index % 1 ~= 0 then
            return nil, nil, label .. ' must be an array'
        end
        if type(name) ~= 'string' or name == '' then return nil, nil, label .. ' contains an invalid name' end
        if set[name] then return nil, nil, label .. ' repeats ' .. name end
        set[name], count, max = true, count + 1, math.max(max, index)
    end
    if count ~= max then return nil, nil, label .. ' has missing entries' end
    return value, set
end
local function readDependencies(value, owner, field)
    if value == nil then value = {} end
    if type(value) ~= 'table' then return nil, owner .. '.' .. field .. ' must be an object' end
    for kind in pairs(value) do
        if kind ~= 'modules' and kind ~= 'plugins' then
            return nil, owner .. '.' .. field .. ' has unknown type ' .. tostring(kind)
        end
    end
    local result = {modules = {}, plugins = {}}
    for _, kind in ipairs({'modules', 'plugins'}) do
        local values, _, err = readArray(value[kind], owner .. '.' .. field .. '.' .. kind)
        if err then return nil, err end
        result[kind] = values
    end
    return result
end
local function manifestMajor(readFile)
    local manifest = readFile('fxmanifest.lua')
    local version = type(manifest) == 'string' and manifest:match("version%s+['\"](%d+)%.%d+%.%d+['\"]")
    return version and tonumber(version) or nil
end
--- Validate descriptor dependencies and return dependency-first plugin order.
--- Missing plugin.json files are treated as legacy descriptors with no deps.
function PluginService.validate(moduleNames, pluginNames, readFile)
    PluginService.order, PluginService.descriptors = {}, {}
    if type(readFile) ~= 'function' then return nil, nil, 'plugin descriptor reader is required' end
    local _, modules, moduleError = readArray(moduleNames, 'module registry')
    if moduleError then return nil, nil, moduleError end
    local _, plugins, pluginError = readArray(pluginNames, 'plugin registry')
    if pluginError then return nil, nil, pluginError end

    local currentMajor, descriptors = manifestMajor(readFile), {}
    for _, name in ipairs(pluginNames) do
        local descriptor = {name = name, dependencies = {modules = {}, plugins = {}},
            optionalDependencies = {modules = {}, plugins = {}}, pluginDependencies = {}}
        local content = readFile('plugins/' .. name .. '/plugin.json')
        if content ~= nil then
            local ok, decoded = pcall(json.decode, content)
            if not ok or type(decoded) ~= 'table' then
                return nil, nil, 'invalid plugin descriptor for ' .. name .. ': ' .. tostring(decoded)
            end
            if decoded.name ~= name then return nil, nil, 'plugin descriptor name does not match directory ' .. name end
            if decoded.frameworkMajor ~= nil then
                local major = decoded.frameworkMajor
                if type(major) ~= 'number' or major % 1 ~= 0 or major < 1 then
                    return nil, nil, 'plugin frameworkMajor must be a positive integer: ' .. name
                end
                if major ~= currentMajor then
                    return nil, nil, 'plugin ' .. name .. ' requires framework major ' .. tostring(major) ..
                        ', current major is ' .. tostring(currentMajor)
                end
            end
            local err
            descriptor.dependencies, err = readDependencies(decoded.dependencies, name, 'dependencies')
            if not descriptor.dependencies then return nil, nil, err end
            descriptor.optionalDependencies, err = readDependencies(decoded.optionalDependencies, name, 'optionalDependencies')
            if not descriptor.optionalDependencies then return nil, nil, err end
        end

        local seen = {}
        for _, dependency in ipairs(descriptor.dependencies.modules) do
            if not modules[dependency] then return nil, nil, 'plugin ' .. name .. ' requires missing module ' .. dependency end
        end
        for _, dependency in ipairs(descriptor.dependencies.plugins) do
            if dependency == name then return nil, nil, 'plugin ' .. name .. ' cannot depend on itself' end
            if not plugins[dependency] then return nil, nil, 'plugin ' .. name .. ' requires missing plugin ' .. dependency end
            seen[dependency] = true
            descriptor.pluginDependencies[#descriptor.pluginDependencies + 1] = dependency
        end
        for _, dependency in ipairs(descriptor.optionalDependencies.plugins) do
            if dependency == name then return nil, nil, 'plugin ' .. name .. ' cannot optionally depend on itself' end
            if plugins[dependency] then
                if seen[dependency] then return nil, nil, 'plugin ' .. name .. ' repeats dependency ' .. dependency end
                descriptor.pluginDependencies[#descriptor.pluginDependencies + 1] = dependency
            end
        end
        descriptors[name] = descriptor
    end

    local state, order = {}, {}
    local function visit(name)
        if state[name] == 'active' then return false end
        if state[name] == 'done' then return true end
        state[name] = 'active'
        for _, dependency in ipairs(descriptors[name].pluginDependencies) do
            if not visit(dependency) then return false end
        end
        state[name] = 'done'
        order[#order + 1] = name
        return true
    end
    for _, name in ipairs(pluginNames) do
        if not visit(name) then return nil, nil, 'plugin dependency cycle includes ' .. name end
    end
    PluginService.order, PluginService.descriptors = order, descriptors
    return order, descriptors
end
return PluginService
