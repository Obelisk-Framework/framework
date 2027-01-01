--- BaseModel - Active Record pattern with relationships
--- Inspired by Laravel's Eloquent ORM

-- Standalone test loaders historically dofile BaseModel.lua directly. FiveM
-- preloads these siblings through fxmanifest.lua; direct loaders use the source
-- path, or './' when invoked as dofile('BaseModel.lua') from this directory.
local source = debug and debug.getinfo and debug.getinfo(1, 'S').source
local siblingPath = source and source:match('^@(.*/)BaseModel%.lua$')
if not siblingPath and source == '@BaseModel.lua' then siblingPath = './' end
local function loadSibling(name, module)
    if not module and siblingPath and type(dofile) == 'function' then
        dofile(siblingPath .. name)
    end
end
loadSibling('HasRelationships.lua', HasRelationships)
loadSibling('InteractsWithPivotTable.lua', InteractsWithPivotTable)
loadSibling('HasAttributes.lua', HasAttributes)
assert(type(HasRelationships) == 'table', '[ORM] HasRelationships.lua must load before BaseModel.lua')
assert(type(InteractsWithPivotTable) == 'table', '[ORM] InteractsWithPivotTable.lua must load before BaseModel.lua')
assert(type(HasAttributes) == 'table', '[ORM] HasAttributes.lua must load before BaseModel.lua')

--- Valid hook names for lifecycle callbacks
local HOOK_NAMES = { afterSave = true, afterDelete = true }

BaseModel = {}
local directMethodProxyTargets = setmetatable({}, { __mode = 'k' })

-- Lua uses the same lookup for `order:customer()` and `order.customer.name`, so this proxy
-- calls the original method for colon calls and resolves property reads through cached
-- `:load()` data. Nested colon calls need the loaded model as `self`; call `:load()` for
-- exact identity or nil checks.
local function directMethodProxy(instance, key, method)
    local proxy
    proxy = setmetatable({}, {
        __call = function(_, receiver, ...)
            if directMethodProxyTargets[receiver] == instance then
                receiver = instance
            end
            return method(receiver, ...)
        end,
        __index = function(_, property)
            local relation = instance:load(key)
            directMethodProxyTargets[proxy] = relation
            if not relation then return nil end

            local value = relation[property]
            local attributes = rawget(relation, 'attributes')
            if (attributes and attributes[property] ~= nil) or rawget(relation, property) ~= nil then
                return value
            end

            if type(value) == 'function' then
                return function(receiver, ...)
                    if receiver == proxy then
                        receiver = relation
                    end
                    return value(receiver, ...)
                end
            end
            return value
        end,
        __len = function()
            local relation = instance:load(key)
            return relation and #relation or 0
        end,
    })
    return proxy
end

local function modelIndex(instance, key)
    local class = getmetatable(instance) or BaseModel
    local attrs = rawget(instance, 'attributes')
    if attrs and attrs[key] ~= nil then
        return attrs[key]
    end
    local method = class[key]
    if type(method) == 'function' then
        if method == BaseModel[key] or (key == 'new' and rawget(class, key) == method) then
            return method
        end
        return directMethodProxy(instance, key, method)
    end
    local rels = rawget(instance, 'relations')
    if rels and rels[key] ~= nil then
        return rels[key]
    end
    local loaded = rawget(instance, '__loaded')
    if loaded and loaded[key] then
        return nil
    end
    if class.__relationDefs[key] then
        return HasRelationships.resolveRelation(class, instance, key)
    end
    return class[key]
end
BaseModel.__index = modelIndex

--- Model configuration (override in child classes)
BaseModel.table = nil
BaseModel.primaryKey = 'id'
BaseModel.timestamps = true
BaseModel.fillable = {}
BaseModel.hidden = {}
BaseModel.casts = {}

HasRelationships.initializeClass(BaseModel)
HasRelationships.install(BaseModel)
HasAttributes.install(BaseModel)

local function newInstance(class, attributes)
    local instance = setmetatable({}, class)
    instance.attributes = attributes or {}
    instance.original = {}
    instance.relations = {}
    instance.__loaded = {}
    instance.exists = false
    return instance
end

local function configureInstance(instance, class, includeAttributeMetadata)
    instance.table = class.table
    instance.primaryKey = class.primaryKey
    instance.timestamps = class.timestamps

    if includeAttributeMetadata then
        instance.fillable = class.fillable
        instance.hidden = class.hidden
        instance.casts = class.casts
    end

    return instance
end

local function initializeHooks(class)
    class.__hookDefs = { afterSave = {}, afterDelete = {} }
    class.hooks = setmetatable({}, {
        __index = function(_, key)
            assert(HOOK_NAMES[key], ("unknown hook %q"):format(key))
            return function(_, fn)
                assert(type(fn) == 'function', ("hook %q must be a function"):format(key))
                table.insert(class.__hookDefs[key], fn)
            end
        end,
    })
end

--- Create a new model instance
--- @param attributes table
--- @return BaseModel
function BaseModel.new(attributes)
    return newInstance(BaseModel, attributes)
end

--- Create a subclass of this model (Active Record class inheritance)
--- Class-level lookups fall back to the parent, and instances use the child
--- as their metatable so custom methods and relationships resolve on instances.
--- @param tableName string|nil Optional table name for the new model
--- @return table The new model class
function BaseModel:extend(tableName)
    local child = {}
    HasRelationships.initializeClass(child, self)
    child.__index = modelIndex
    setmetatable(child, { __index = self })

    if tableName then
        child.table = tableName
    end

    initializeHooks(child)

    --- Create a new instance of the child model
    --- @param attributes table
    --- @return table
    function child.new(attributes)
        return configureInstance(newInstance(child, attributes), child, true)
    end

    return child
end

--- Create a new query builder for this model
--- @return QueryBuilder
function BaseModel:newQuery()
    local query = QueryBuilder.new(self.table, self.primaryKey)
    query.model = self
    return query
end

--- Proxy the chainable QueryBuilder starter methods (and the `get` terminal)
--- onto the model itself, so `Inventory:where('owner', id):get()` works
--- without an explicit `Inventory:newQuery():where(...)` call -- `all()`/
--- `allAsync()` above cover the unconditioned "fetch everything" case; a bare
--- `Inventory:get()` is equivalent but reads as the tail of a query built by
--- proxied `where`/`whereHas`/etc. Each proxy just opens a new query and
--- forwards to the same-named QueryBuilder method.
local QUERY_PROXY_METHODS = {
    'select', 'selectRaw', 'where', 'orWhere', 'whereIn', 'whereNull', 'whereNotNull',
    'whereHas', 'orWhereHas', 'has', 'whereRelation', 'orderBy', 'limit', 'offset',
    'join', 'leftJoin', 'groupBy', 'get', 'firstOr'
}

for _, methodName in ipairs(QUERY_PROXY_METHODS) do
    BaseModel[methodName] = function(self, ...)
        local query = self:newQuery()
        return query[methodName](query, ...)
    end
end

--- Lifecycle hook lists for THIS class only (afterSave/afterDelete),
--- populated via `class.hooks` below. Each `extend()`'d child gets its
--- own fresh lists (see extend()) -- hooks registered on one model never
--- fire for another, unlike relations there's no inheritance story here.
--- `Model.hooks:afterSave(fn)` / `Model.hooks:afterDelete(fn)` register a
--- lifecycle callback, mirroring the `Model.relations:name()` registration
--- surface. Colon-call `hooks:afterSave(fn)` desugars to
--- `hooks.afterSave(hooks, fn)`; since no `afterSave`/`afterDelete` key is
--- ever set directly, `__index` synthesizes a registrar closure per key
--- rather than declaring two near-identical named functions.
initializeHooks(BaseModel)

--- Run every hook registered for `event` on this instance's class, in
--- registration order. Hook errors are caught and logged, never
--- propagated -- a broken listener (e.g. a misconfigured audit rule)
--- must not fail the write it's observing.
--- @param event string 'afterSave'|'afterDelete'
--- @param ctx table
function BaseModel:dispatchHooks(event, ctx)
    local defs = rawget(self, '__hookDefs') or getmetatable(self).__hookDefs
    if not defs then return end
    for _, fn in ipairs(defs[event]) do
        local ok, err = pcall(fn, self, ctx)
        if not ok then
            print(('[ORM] hook %q on %s raised: %s'):format(event, tostring(self.table), tostring(err)))
        end
    end
end

--- Record a relation path (single-level or dot-separated) to eager-load
--- after the terminal fetch resolves. Returns a QueryBuilder so further
--- `:with(...)` calls chain (each accumulates its own independent path)
--- ahead of either `get()` or `getAsync()`.
--- @param path string
--- @return QueryBuilder
function BaseModel:with(path)
    return self:newQuery():with(path)
end

--- Fetch every row, unconditioned -- the explicit-intent counterpart to a
--- bare `Model:get()` (identical query, `Model:newQuery():get()`), for call
--- sites that want to read "fetch everything" rather than "get() the query
--- built above" at a glance.
--- @return table
function BaseModel:all()
    return self:newQuery():get()
end

--- Fetch every row (async).
--- @param callback function
function BaseModel:allAsync(callback)
    Database.runAsync(function() return self:all() end, callback)
end

--- Find synchronously
--- @param id any
--- @return BaseModel|nil
function BaseModel:find(id)
    -- newQuery() attaches `.model`, so `first()` already decodes JSON casts
    -- and returns a wrapped model instance (or nil) -- do not re-wrap it.
    return self:newQuery():where(self.primaryKey, id):first()
end

--- Find a model by primary key (async)
--- @param id any
--- @param callback function
function BaseModel:findAsync(id, callback)
    Database.runAsync(function() return self:find(id) end, callback)
end

--- Create a new model instance from query result
--- @param attributes table
--- @return BaseModel
function BaseModel:newFromQuery(attributes)
    attributes = self:decodeJsonCasts(attributes)
    local instance = configureInstance(self.new(attributes), self, true)
    instance.exists = true
    instance:syncOriginal()
    return instance
end

--- Create synchronously
--- @param attributes table
--- @return BaseModel
function BaseModel:create(attributes)
    local instance = configureInstance(self.new(attributes), self, false)
    instance:save()
    return instance
end

--- Create and save a new model (async)
--- @param attributes table
--- @param callback function
function BaseModel:createAsync(attributes, callback)
    Database.runAsync(function() return self:create(attributes) end, callback)
end

--- Apply each key/value pair in `attributes` as an AND'd WHERE clause on
--- `query`. Shared by firstOrNew/firstOrCreate/updateOrCreate's lookup.
--- @param query QueryBuilder
--- @param attributes table
--- @return QueryBuilder
local function applyAttributeWhere(query, attributes)
    for key, value in pairs(attributes) do
        query:where(key, value)
    end
    return query
end

--- Shallow-merge two attribute tables; `values`' keys win over `attributes`'.
--- @param attributes table
--- @param values table|nil
--- @return table
local function mergeAttributes(attributes, values)
    local merged = {}
    for k, v in pairs(attributes) do merged[k] = v end
    if values then
        for k, v in pairs(values) do merged[k] = v end
    end
    return merged
end

--- Find the first model matching `attributes`, or build (without saving) a
--- new unsaved instance from `attributes` merged with `values`. Mirrors
--- Laravel's `firstOrNew` -- the caller must call `:save()` themselves on
--- the not-found path. Lookup is the only I/O, so there is no async form.
--- @param attributes table Lookup criteria, AND'd together
--- @param values table|nil Additional attributes to set only if not found
--- @return BaseModel
function BaseModel:firstOrNew(attributes, values)
    local found = applyAttributeWhere(self:newQuery(), attributes):first()
    if found then
        return found
    end

    return configureInstance(self.new(mergeAttributes(attributes, values)), self, false)
end

--- Find the first model matching `attributes`, or create and save one from
--- `attributes` merged with `values`. Mirrors Laravel's `firstOrCreate`.
--- @param attributes table Lookup criteria, AND'd together
--- @param values table|nil Additional attributes to set only if not found
--- @return BaseModel
function BaseModel:firstOrCreate(attributes, values)
    local found = applyAttributeWhere(self:newQuery(), attributes):first()
    if found then
        return found
    end
    return self:create(mergeAttributes(attributes, values))
end

--- Async form of firstOrCreate.
--- @param attributes table
--- @param values table|nil
--- @param callback function
function BaseModel:firstOrCreateAsync(attributes, values, callback)
    Database.runAsync(function() return self:firstOrCreate(attributes, values) end, callback)
end

--- Find the first model matching `attributes`; if found, apply `values` and
--- save it; if not found, create one from `attributes` merged with `values`.
--- Mirrors Laravel's `updateOrCreate`.
--- @param attributes table Lookup criteria, AND'd together
--- @param values table|nil Attributes to apply on the found row, or fold into a new one
--- @return BaseModel
function BaseModel:updateOrCreate(attributes, values)
    local found = applyAttributeWhere(self:newQuery(), attributes):first()
    if found then
        if values then
            for key, value in pairs(values) do
                found:set(key, value)
            end
        end
        found:save()
        return found
    end
    return self:create(mergeAttributes(attributes, values))
end

--- Async form of updateOrCreate.
--- @param attributes table
--- @param values table|nil
--- @param callback function
function BaseModel:updateOrCreateAsync(attributes, values, callback)
    Database.runAsync(function() return self:updateOrCreate(attributes, values) end, callback)
end

local function assertOutsideTransaction(operation)
    if Database.inTransaction() then
        error('[ORM] BaseModel:' .. operation .. ' is not supported inside Database.transaction; use a model query update/delete.', 3)
    end
end

local function deferInstanceUpdate(instance, attributes, options)
    if not instance.exists then
        error('[ORM] BaseModel:update cannot create a model inside Database.transaction; use tx:add if no insert id is needed.', 3)
    end

    local updateAttributes = instance:copyTable(attributes)
    local primaryKey = instance.attributes[instance.primaryKey]
    if updateAttributes[instance.primaryKey] ~= nil and updateAttributes[instance.primaryKey] ~= primaryKey then
        error('[ORM] BaseModel:update cannot change a primary key inside Database.transaction.', 3)
    end
    if instance.timestamps then
        updateAttributes.updated_at = Database.now()
    end

    local result, status
    if next(updateAttributes) == nil then
        if options and options.expectedAffectedRows ~= nil then
            error('[ORM] expectedAffectedRows cannot guard an empty model update.', 3)
        end
        result, status = nil, 'deferred'
    else
        result, status = instance:newQuery()
            :where(instance.primaryKey, primaryKey)
            :update(instance:encodeJsonCasts(updateAttributes), options)
    end

    if status == 'deferred' then
        Database.afterCommit(function()
            local before = instance:copyTable(instance.original)
            for key, value in pairs(updateAttributes) do
                instance.attributes[key] = value
                instance.original[key] = type(value) == 'table' and instance:copyTable(value) or value
            end
            instance:dispatchHooks('afterSave', {
                action = 'update',
                before = before,
                after = instance:copyTable(instance.attributes),
            })
        end)
    end

    return result, status
end

--- Save synchronously
--- @return BaseModel
function BaseModel:save()
    assertOutsideTransaction('save')

    local wasExisting = self.exists
    local before = wasExisting and self:copyTable(self.original) or nil

    if self.timestamps then
        if not self.exists then
            self.attributes.created_at = Database.now()
        end
        self.attributes.updated_at = Database.now()
    end

    local writeAttributes = self:encodeJsonCasts(self.attributes)

    if self.exists then
        local pk = self.attributes[self.primaryKey]
        self:newQuery():where(self.primaryKey, pk):update(writeAttributes)
    else
        local insertId = self:newQuery():insert(writeAttributes)
        self.attributes[self.primaryKey] = insertId
        self.exists = true
    end
    self:syncOriginal()

    self:dispatchHooks('afterSave', {
        action = wasExisting and 'update' or 'insert',
        before = before,
        after = self:copyTable(self.attributes),
    })

    return self
end

--- Save the model (async)
--- @param callback function
function BaseModel:saveAsync(callback)
    Database.runAsync(function() return self:save() end, callback)
end

--- Update specific attributes and persist the instance
--- @param attributes table
--- @param options table|nil Transaction options, including expectedAffectedRows
--- @return BaseModel|nil self outside a transaction, nil inside until commit
--- @return string|nil 'deferred' inside Database.transaction
function BaseModel:update(attributes, options)
    local inTransaction = Database.inTransaction()
    if not inTransaction and options and options.expectedAffectedRows ~= nil then
        error('[Database] expectedAffectedRows requires an active Database.transaction.', 2)
    end

    if inTransaction then
        return deferInstanceUpdate(self, attributes, options)
    end

    for k, v in pairs(attributes) do
        self.attributes[k] = v
    end
    return self:save()
end

local function finalizeDelete(instance, before)
    instance.exists = false
    instance:dispatchHooks('afterDelete', { before = before })
end

--- Delete synchronously
--- @param options table|nil Transaction options, including expectedAffectedRows
--- @return boolean|nil True outside a transaction, nil inside until commit
--- @return string|nil 'deferred' inside Database.transaction
function BaseModel:delete(options)
    local inTransaction = Database.inTransaction()
    if not inTransaction and options and options.expectedAffectedRows ~= nil then
        error('[Database] expectedAffectedRows requires an active Database.transaction.', 2)
    end

    if not self.exists then
        return false
    end

    local primaryKey = self.attributes[self.primaryKey]
    local before = not inTransaction and self:copyTable(self.attributes) or nil
    local result, status = self:newQuery()
        :where(self.primaryKey, primaryKey)
        :delete(inTransaction and options or nil)

    if inTransaction then
        if status == 'deferred' then
            Database.afterCommit(function()
                finalizeDelete(self, self:copyTable(self.attributes))
            end)
        end
        return result, status
    end

    finalizeDelete(self, before)
    return true
end

--- Delete the model (async)
--- @param callback function
function BaseModel:deleteAsync(callback)
    if not self.exists then
        if callback then callback(false) end
        return
    end
    Database.runAsync(function() return self:delete() end, callback)
end

--- Convert model to table (for JSON serialization)
--- @return table
function BaseModel:toTable()
    local result = self:copyTable(self.attributes)
    
    -- Add loaded relations
    for name, relation in pairs(self.relations) do
        if type(relation) == 'table' and relation.toTable then
            result[name] = relation:toTable()
        elseif type(relation) == 'table' then
            -- Array of models
            result[name] = {}
            for _, model in ipairs(relation) do
                if model.toTable then
                    table.insert(result[name], model:toTable())
                end
            end
        end
    end
    
    -- Remove hidden attributes
    for _, hidden in ipairs(self.hidden) do
        result[hidden] = nil
    end
    
    return result
end

return BaseModel
