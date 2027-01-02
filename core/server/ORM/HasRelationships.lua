--- Relationship definitions, lazy loading, eager loading, and pivot operations.
HasRelationships = {}

local LAZY_LOAD_WARN_THRESHOLD = 10
local lazyLoadCounts = {}

function HasRelationships.resolveRelation(class, instance, key)
    local def = class.__relationDefs[key]
    if not def then
        return nil
    end
    local countKey = class.table .. '.' .. key
    lazyLoadCounts[countKey] = (lazyLoadCounts[countKey] or 0) + 1
    if lazyLoadCounts[countKey] == LAZY_LOAD_WARN_THRESHOLD then
        print(("[ORM] relation '%s' lazy-loaded %d+ times -- consider :with('%s')")
            :format(countKey, LAZY_LOAD_WARN_THRESHOLD, key))
    end
    class:eagerLoad({ instance }, key)
    return rawget(instance, 'relations')[key]
end

function HasRelationships.initializeClass(class, parent)
    class.__relationDefs = parent and setmetatable({}, { __index = parent.__relationDefs }) or {}
    class.relations = setmetatable({}, {
        __newindex = function(_, key, fn)
            assert(type(fn) == 'function', ("relation %q must be a function"):format(key))
            rawset(class.__relationDefs, key, fn)
        end,
        __index = class.__relationDefs,
    })
end

function HasRelationships.install(BaseModel)
local Relation = {}
local relationQueryBuilders = setmetatable({}, { __mode = 'k' })
local NO_QUERY = {}

local function relationIsEmpty(value)
    return value == nil or (Database and value == Database.NULL)
end

local function morphModel(name)
    if type(name) ~= 'string' then return nil end
    local model = _G[name]
    if type(model) ~= 'table' or type(model.newQuery) ~= 'function'
        or type(model.table) ~= 'string' or type(model.primaryKey) ~= 'string' then
        return nil
    end
    return model
end

--- Build and cache the scoped query for one relation descriptor. Keep the
--- builder private so relation filters cannot escape the owner scope.
local function relationQuery(relation)
    local cached = relationQueryBuilders[relation]
    if cached ~= nil then
        if cached == NO_QUERY then return nil end
        return cached
    end

    local parent = relation.parent
    local attributes = type(parent) == 'table' and rawget(parent, 'attributes')
    if type(attributes) ~= 'table' then return nil end

    local related = relation.relatedModel
    local ownerValue
    if relation.type == 'morphTo' then
        related = morphModel(attributes[relation.ownerTypeKey])
        ownerValue = attributes[relation.ownerIdKey]
    elseif relation.type == 'belongsTo' then
        ownerValue = attributes[relation.foreignKey]
    elseif relation.type == 'belongsToMany' then
        ownerValue = attributes[parent.primaryKey]
    else
        ownerValue = attributes[relation.localKey]
    end

    if relationIsEmpty(ownerValue) or type(related) ~= 'table'
        or type(related.newQuery) ~= 'function' then
        return nil
    end

    local query = related:newQuery()
    if relation.type == 'hasOne' or relation.type == 'hasMany' then
        query:where(relation.foreignKey, ownerValue)
    elseif relation.type == 'belongsTo' then
        query:where(relation.ownerKey, ownerValue)
    elseif relation.type == 'belongsToMany' then
        local pivot = QueryBuilder.new(relation.pivotTable)
            :selectRaw('1')
            :whereRaw(
                QueryBuilder.quoteIdentifier(relation.pivotTable .. '.' .. relation.relatedPivotKey) .. ' = ' ..
                QueryBuilder.quoteIdentifier(related.table .. '.' .. related.primaryKey)
            )
            :where(relation.foreignPivotKey, ownerValue)
        query:whereExists(pivot)
    elseif relation.type == 'morphOne' or relation.type == 'morphMany' then
        if type(relation.ownerTypeValue) ~= 'string' then return nil end
        query:where(relation.ownerTypeKey, relation.ownerTypeValue)
            :where(relation.ownerIdKey, ownerValue)
    elseif relation.type == 'morphTo' then
        query:where(related.primaryKey, ownerValue)
    else
        error(("relation query: unsupported relation type %q"):format(tostring(relation.type)))
    end

    relationQueryBuilders[relation] = query
    return query
end

local function copyQueryBuilder(query)
    local copy = setmetatable({}, getmetatable(query))
    for key, value in pairs(query) do
        copy[key] = value
    end
    copy.params = {}
    return copy
end

local function chain(methodName)
    return function(self, ...)
        local query = relationQuery(self)
        if query then
            if methodName == 'whereIn' then
                local _, values = ...
                if type(values) == 'table' and #values == 0 then
                    query:whereRaw('1 = 0')
                else
                    query:whereIn(...)
                end
            else
                query[methodName](query, ...)
            end
        else
            relationQueryBuilders[self] = NO_QUERY
        end
        rawset(self, '__queryModified', true)
        return self
    end
end

for _, methodName in ipairs({ 'select', 'where', 'whereIn', 'whereNull', 'whereNotNull',
    'orderBy', 'limit', 'offset', 'with' }) do
    Relation[methodName] = chain(methodName)
end

function Relation:get()
    local query = relationQuery(self)
    return query and query:get() or {}
end
function Relation:getSync() return self:get() end
function Relation:getAsync(callback) return Database.runAsync(function() return self:get() end, callback) end

function Relation:first()
    local query = relationQuery(self)
    if not query then return nil end
    return copyQueryBuilder(query):first()
end
function Relation:firstAsync(callback) return Database.runAsync(function() return self:first() end, callback) end

function Relation:count()
    local query = relationQuery(self)
    if not query then return 0 end
    local countQuery = copyQueryBuilder(query)
    countQuery.orderByList = {}
    countQuery.limitValue = nil
    countQuery.offsetValue = nil
    countQuery.withPaths = {}
    return countQuery:count()
end
function Relation:countAsync(callback) return Database.runAsync(function() return self:count() end, callback) end
function Relation:exists() return self:first() ~= nil end
function Relation:existsAsync(callback) return Database.runAsync(function() return self:exists() end, callback) end

--- Delete related rows matching this relation scope and any added WHEREs.
--- QueryBuilder DELETE ignores ordering and pagination, so reject them rather
--- than silently widening the requested delete.
--- @return number|nil affectedRows; nil, 'deferred' inside Database.transaction
--- @return string|nil 'deferred' when the write is staged
function Relation:delete()
    local query = relationQuery(self)
    if not query then return 0 end
    if query.orderByList and #query.orderByList > 0 then
        error('Relation:delete does not support orderBy because SQL DELETE ignores ordering.', 2)
    end
    if query.limitValue ~= nil then
        error('Relation:delete does not support limit because SQL DELETE ignores it.', 2)
    end
    if query.offsetValue ~= nil then
        error('Relation:delete does not support offset because SQL DELETE ignores it.', 2)
    end

    local inTransaction = Database.inTransaction()
    local affectedRows, status = query:delete()
    if inTransaction then
        Database.afterCommit(function() self:invalidate() end)
    elseif affectedRows ~= nil then
        self:invalidate()
    end
    return affectedRows, status
end

--- Create one model through this relation, with server-owned owner fields.
--- The related model's normal create path handles casts, timestamps, and hooks.
--- @param attributes table
--- @return BaseModel
function Relation:create(attributes)
    if type(attributes) ~= 'table' then
        error('Relation:create requires an attributes table.', 2)
    end
    if rawget(self, '__queryModified') then
        error('Relation:create cannot follow query filters or modifiers.', 2)
    end

    local relationType = self.type
    local isMorph = relationType == 'morphOne' or relationType == 'morphMany'
    if relationType ~= 'hasOne' and relationType ~= 'hasMany' and not isMorph then
        if relationType == 'belongsToMany' then
            error('Relation:create does not support belongsToMany because related and pivot inserts cannot commit atomically.', 2)
        end
        error(('Relation:create does not support relation type %q.'):format(tostring(relationType)), 2)
    end

    local parent = self.parent
    local parentAttributes = type(parent) == 'table' and rawget(parent, 'attributes')
    if type(parentAttributes) ~= 'table' then
        error('Relation:create requires a model instance as its owner.', 2)
    end
    local ownerValue = parentAttributes[self.localKey]
    if relationIsEmpty(ownerValue) then
        error(('Relation:create requires a non-null owner key %q.'):format(self.localKey), 2)
    end

    local ownerIdKey = isMorph and self.ownerIdKey or self.foreignKey
    local data = {}
    for key, value in pairs(attributes) do data[key] = value end
    data[ownerIdKey] = ownerValue
    if isMorph then data[self.ownerTypeKey] = self.ownerTypeValue end

    local created = self.relatedModel:create(data)
    if created then self:invalidate() end
    return created
end

function Relation:invalidate()
    local parent = self.parent
    if type(parent) ~= 'table' or type(rawget(parent, 'attributes')) ~= 'table'
        or type(rawget(parent, 'relations')) ~= 'table' then return end
    if self.name then
        parent.relations[self.name] = nil
        parent.__loaded[self.name] = nil
    else
        parent.relations = {}
        parent.__loaded = {}
    end
end

Relation.__index = Relation

local function newRelation(parent, fields)
    fields.parent = parent
    return setmetatable(fields, Relation)
end

local function assertUnconstrainedRelation(relation, name)
    assert(getmetatable(relation) == Relation, ("%q is not a relation"):format(name))
    assert(not rawget(relation, '__queryModified'),
        ("relation %q must return a bare descriptor; chain query methods after resolving it"):format(name))
end

    --- Explicit accessor for the relation definer.
    --- @param key string
    --- @return table relation descriptor
    function BaseModel:relation(key)
        local relationDefs = rawget(self, '__relationDefs') or getmetatable(self).__relationDefs
        local def = relationDefs[key]
        if not def then
            local class = rawget(self, '__relationDefs') and self or getmetatable(self)
            while class and class ~= BaseModel do
                def = rawget(class, key)
                if def then break end
                local metatable = getmetatable(class)
                class = metatable and metatable.__index
            end
        end
        assert(type(def) == 'function', ("no relation %q"):format(key))
        local relation = def(self)
        assertUnconstrainedRelation(relation, key)
        relation.name = key
        return relation
    end

local function singularize(tableName)
    return (tableName:gsub('s$', ''))
end

--- Define a hasOne relationship
--- @param relatedModel BaseModel
--- @param foreignKey string
--- @param localKey string
--- @return table
function BaseModel:hasOne(relatedModel, foreignKey, localKey)
    foreignKey = foreignKey or (singularize(self.table) .. '_id')
    localKey = localKey or self.primaryKey
    return newRelation(self, {
        type = 'hasOne',
        relatedModel = relatedModel,
        foreignKey = foreignKey,
        localKey = localKey
    })
end

--- Define a hasMany relationship
--- @param relatedModel BaseModel
--- @param foreignKey string
--- @param localKey string
--- @return table
function BaseModel:hasMany(relatedModel, foreignKey, localKey)
    foreignKey = foreignKey or (singularize(self.table) .. '_id')
    localKey = localKey or self.primaryKey
    return newRelation(self, {
        type = 'hasMany',
        relatedModel = relatedModel,
        foreignKey = foreignKey,
        localKey = localKey
    })
end

--- Define a belongsTo relationship
--- @param relatedModel BaseModel
--- @param foreignKey string
--- @param ownerKey string
--- @return table
function BaseModel:belongsTo(relatedModel, foreignKey, ownerKey)
    ownerKey = ownerKey or relatedModel.primaryKey
    return newRelation(self, {
        type = 'belongsTo',
        relatedModel = relatedModel,
        foreignKey = foreignKey,
        ownerKey = ownerKey
    })
end

--- Define a manyToMany relationship
--- @param relatedModel BaseModel
--- @param pivotTable string
--- @param foreignPivotKey string
--- @param relatedPivotKey string
--- @return table
function BaseModel:belongsToMany(relatedModel, pivotTable, foreignPivotKey, relatedPivotKey)
    return newRelation(self, {
        type = 'belongsToMany',
        relatedModel = relatedModel,
        pivotTable = pivotTable,
        foreignPivotKey = foreignPivotKey,
        relatedPivotKey = relatedPivotKey
    })
end

--- Define a morphOne relationship (this model owns one related row via owner_type/owner_id)
--- owner_type value must equal the Lua global name of this model class.
function BaseModel:morphOne(relatedModel, ownerIdKey, ownerTypeKey, ownerTypeValue)
    return newRelation(self, {
        type = 'morphOne',
        relatedModel = relatedModel,
        ownerIdKey = ownerIdKey,
        ownerTypeKey = ownerTypeKey,
        ownerTypeValue = ownerTypeValue,
        localKey = self.primaryKey,
    })
end

--- Define a morphMany relationship (this model owns many related rows via owner_type/owner_id)
function BaseModel:morphMany(relatedModel, ownerIdKey, ownerTypeKey, ownerTypeValue)
    return newRelation(self, {
        type = 'morphMany',
        relatedModel = relatedModel,
        ownerIdKey = ownerIdKey,
        ownerTypeKey = ownerTypeKey,
        ownerTypeValue = ownerTypeValue,
        localKey = self.primaryKey,
    })
end

--- Define a morphTo relationship (resolve this row's polymorphic owner)
--- Reads self.attributes[ownerTypeKey] as a _G key to find the model class,
--- then calls :find(self.attributes[ownerIdKey]) on it.
function BaseModel:morphTo(ownerTypeKey, ownerIdKey)
    return newRelation(self, {
        type = 'morphTo',
        ownerTypeKey = ownerTypeKey,
        ownerIdKey = ownerIdKey,
    })
end

--- Load relationship synchronously
--- @param relationName string
--- @return any
function BaseModel:load(relationName)
    if self.relations[relationName] ~= nil then
        return self.relations[relationName]
    end
    if self.__loaded[relationName] then
        return nil
    end

    local class = getmetatable(self)
    class:eagerLoad({ self }, relationName)

    return self.relations[relationName]
end

--- Load a relationship (lazy loading, async)
--- @param relationName string
--- @param callback function
function BaseModel:loadAsync(relationName, callback)
    if self.relations[relationName] ~= nil then
        callback(self.relations[relationName])
        return
    end
    if self.__loaded[relationName] then
        callback(nil)
        return
    end

    Database.runAsync(function() return self:load(relationName) end, callback)
end

local function pluckAttributes(instances, getValue)
    local values = {}
    for _, inst in ipairs(instances) do
        local value = getValue(inst)
        if value ~= nil and value ~= Database.NULL then
            table.insert(values, value)
        end
    end
    return values
end

--- Normalize numeric IDs returned by SQL drivers while keeping string keys
--- with leading zeros distinct from their numeric forms.
local function relationIdentityKey(value)
    if type(value) == 'number' then
        return tostring(math.tointeger(value) or value)
    end
    return value
end

local PIVOT_OWNER_KEY = '__obelisk_pivot_owner_key'

--- Shared by the hasOne and hasMany strategies below -- identical batching,
--- differing only in whether each instance gets the first match or all of
--- them.
--- @param segment string
--- @param relation table
--- @param related BaseModel
--- @param instances table
--- @param single boolean
local function eagerLoadHasOneOrMany(segment, relation, related, instances, single)
    local localValues = pluckAttributes(instances, function(inst)
        return inst.attributes[relation.localKey]
    end)
    local rows = #localValues > 0
        and related:newQuery():whereIn(relation.foreignKey, localValues):get()
        or {}
    local byForeign = {}
    for _, row in ipairs(rows) do
        local fk = relationIdentityKey(row.attributes[relation.foreignKey])
        byForeign[fk] = byForeign[fk] or {}
        table.insert(byForeign[fk], row)
    end
    for _, inst in ipairs(instances) do
        local matches = byForeign[relationIdentityKey(inst.attributes[relation.localKey])] or {}
        local value = matches
        if single then value = matches[1] end
        inst.relations[segment] = value
        inst.__loaded[segment] = true
    end
end

--- Shared by the morphOne and morphMany strategies below -- identical
--- batching (filtered by both localKey IN and a fixed ownerType), differing
--- only in whether each instance gets the first match or all of them.
--- @param segment string
--- @param relation table
--- @param related BaseModel
--- @param instances table
--- @param single boolean
local function eagerLoadMorphOneOrMany(segment, relation, related, instances, single)
    local localValues = pluckAttributes(instances, function(inst)
        return inst.attributes[relation.localKey]
    end)
    -- Embed owner_type as a SQL literal so only the IN-list IDs appear in params.
    local typeFilter = QueryBuilder.quoteIdentifier(relation.ownerTypeKey)
                    .. " = '" .. relation.ownerTypeValue:gsub("'", "''") .. "'"
    local rows = #localValues > 0 and related:newQuery()
        :whereRaw(typeFilter)
        :whereIn(relation.ownerIdKey, localValues)
        :get() or {}
    if single then
        local byOwnerId = {}
        for _, row in ipairs(rows) do
            byOwnerId[relationIdentityKey(row.attributes[relation.ownerIdKey])] = row
        end
        for _, inst in ipairs(instances) do
            inst.relations[segment] = byOwnerId[relationIdentityKey(inst.attributes[relation.localKey])]
            inst.__loaded[segment] = true
        end
    else
        local byOwnerId = {}
        for _, row in ipairs(rows) do
            local ownerKey = relationIdentityKey(row.attributes[relation.ownerIdKey])
            byOwnerId[ownerKey] = byOwnerId[ownerKey] or {}
            table.insert(byOwnerId[ownerKey], row)
        end
        for _, inst in ipairs(instances) do
            inst.relations[segment] = byOwnerId[relationIdentityKey(inst.attributes[relation.localKey])] or {}
            inst.__loaded[segment] = true
        end
    end
end

--- One entry per relation type: `run` performs the batched eager-load for
--- that type (populating `inst.relations[segment]`/`inst.__loaded[segment]`
--- for every instance); `isList` says whether the resolved value is an
--- array (hasMany/belongsToMany/morphMany) or a single instance/nil
--- (everything else) -- eagerLoad's own dot-path recursion below needs to
--- know which, to walk into the right shape.
local EAGER_LOAD_STRATEGIES = {
    hasOne = {
        isList = false,
        run = function(segment, relation, related, instances)
            eagerLoadHasOneOrMany(segment, relation, related, instances, true)
        end,
    },
    hasMany = {
        isList = true,
        run = function(segment, relation, related, instances)
            eagerLoadHasOneOrMany(segment, relation, related, instances, false)
        end,
    },
    belongsTo = {
        isList = false,
        run = function(segment, relation, related, instances)
            local foreignValues = pluckAttributes(instances, function(inst)
                return inst.attributes[relation.foreignKey]
            end)
            local rows = #foreignValues > 0
                and related:newQuery():whereIn(relation.ownerKey, foreignValues):get()
                or {}
            local byOwner = {}
            for _, row in ipairs(rows) do
                byOwner[relationIdentityKey(row.attributes[relation.ownerKey])] = row
            end
            for _, inst in ipairs(instances) do
                inst.relations[segment] = byOwner[relationIdentityKey(inst.attributes[relation.foreignKey])]
                inst.__loaded[segment] = true
            end
        end,
    },
    belongsToMany = {
        isList = true,
        run = function(segment, relation, related, instances)
            local localIds = pluckAttributes(instances, function(inst)
                return inst.attributes[inst.primaryKey]
            end)
            -- Keep the pivot grouping key separate from related model attributes.
            local pivotFkColumn = relation.pivotTable .. '.' .. relation.foreignPivotKey
            local rows = #localIds > 0 and related:newQuery()
                :selectRaw(QueryBuilder.quoteIdentifier(related.table .. '.*') .. ', '
                    .. QueryBuilder.quoteIdentifier(pivotFkColumn) .. ' AS '
                    .. QueryBuilder.quoteIdentifier(PIVOT_OWNER_KEY))
                :join(relation.pivotTable,
                      related.table .. '.' .. related.primaryKey,
                      '=',
                      relation.pivotTable .. '.' .. relation.relatedPivotKey)
                :whereIn(pivotFkColumn, localIds)
                :get() or {}
            local byOwner = {}
            -- Reuse a hydrated related model when multiple pivot rows target it.
            local byRelatedId = {}
            for _, row in ipairs(rows) do
                local ownerKey = relationIdentityKey(row.attributes[PIVOT_OWNER_KEY])
                row.attributes[PIVOT_OWNER_KEY] = nil
                row.original[PIVOT_OWNER_KEY] = nil
                if ownerKey ~= nil then
                    local relatedId = row.attributes[row.primaryKey]
                    local relatedKey = relationIdentityKey(relatedId)
                    local shared = byRelatedId[relatedKey]
                    if not shared then
                        shared = row
                        byRelatedId[relatedKey] = shared
                    end
                    byOwner[ownerKey] = byOwner[ownerKey] or {}
                    table.insert(byOwner[ownerKey], shared)
                end
            end
            for _, inst in ipairs(instances) do
                inst.relations[segment] = byOwner[relationIdentityKey(inst.attributes[inst.primaryKey])] or {}
                inst.__loaded[segment] = true
            end
        end,
    },
    morphOne = {
        isList = false,
        run = function(segment, relation, related, instances)
            eagerLoadMorphOneOrMany(segment, relation, related, instances, true)
        end,
    },
    morphMany = {
        isList = true,
        run = function(segment, relation, related, instances)
            eagerLoadMorphOneOrMany(segment, relation, related, instances, false)
        end,
    },
    morphTo = {
        isList = false,
        run = function(segment, relation, related, instances)
            -- Group instances by owner_type; batch one query per distinct type.
            local byType = {}
            for _, inst in ipairs(instances) do
                local ownerType = inst.attributes[relation.ownerTypeKey]
                if ownerType then
                    byType[ownerType] = byType[ownerType] or {}
                    table.insert(byType[ownerType], inst)
                else
                    inst.relations[segment] = nil
                    inst.__loaded[segment] = true
                end
            end
            for ownerType, group in pairs(byType) do
                local model = _G[ownerType]
                local byId = {}
                if model then
                    local ids = pluckAttributes(group, function(inst)
                        return inst.attributes[relation.ownerIdKey]
                    end)
                    if #ids > 0 then
                        local rows = model:newQuery():whereIn(model.primaryKey, ids):get()
                        for _, row in ipairs(rows) do
                            byId[relationIdentityKey(row.attributes[model.primaryKey])] = row
                        end
                    end
                end
                for _, inst in ipairs(group) do
                    local ownerId = inst.attributes[relation.ownerIdKey]
                    inst.relations[segment] = model and ownerId ~= nil and ownerId ~= Database.NULL
                        and byId[relationIdentityKey(ownerId)] or nil
                    inst.__loaded[segment] = true
                end
            end
        end,
    },
}

--- Eager-load a (possibly dot-separated) relation path across a batch of
--- already-fetched model instances, one batched query per path segment.
--- @param instances table Array of model instances sharing this model's relations
--- @param path string e.g. 'customer' or 'customer.address'
function BaseModel:eagerLoad(instances, path)
    local segment, rest = path:match('^([^.]+)%.?(.*)$')
    if #instances == 0 then
        return
    end

    -- Resolve through the validated descriptor accessor so :load() and :with()
    -- reject relation definitions that already contain query constraints.
    local relation = self:relation(segment)
    local related = relation.relatedModel

    local strategy = EAGER_LOAD_STRATEGIES[relation.type]
    assert(strategy, ("eagerLoad: unknown relation type %q"):format(relation.type))
    local pending = {}
    for _, inst in ipairs(instances) do
        if not inst.__loaded[segment] and inst.relations[segment] == nil then
            table.insert(pending, inst)
        end
    end
    if #pending > 0 then
        strategy.run(segment, relation, related, pending)
    end

    if rest ~= '' then
        local nextLevelInstances = {}
        local seenInstances = {}
        for _, inst in ipairs(instances) do
            local rel = inst.relations[segment]
            local relList = strategy.isList and rel or {rel}
            for _, relInst in ipairs(relList) do
                if relInst and not seenInstances[relInst] then
                    seenInstances[relInst] = true
                    table.insert(nextLevelInstances, relInst)
                end
            end
        end
        -- morphTo resolves to a per-instance class at runtime; recursive eager-loading
        -- on a polymorphic inverse is not supported — callers must load nested paths
        -- on each concrete type separately.
        if related then
            related:eagerLoad(nextLevelInstances, rest)
        end
    end
end

--- Attach a many-to-many relationship
--- @param relationName string
--- @param id any
--- @param pivotData table Optional pivot attributes
--- @param callback function
function BaseModel:attach(relationName, id, pivotData, callback)
    -- getmetatable(self).__relationDefs, not self[relationName] -- an
    -- instance property lookup for relationName would re-enter the lazy-
    -- relation __index hook and recurse; the class registry is unaffected.
    local class = getmetatable(self)
    local relation = (class.__relationDefs[relationName] or class[relationName])(self)

    if relation.type ~= 'belongsToMany' then
        error('attach() only works with belongsToMany relationships')
    end

    local data = {
        [relation.foreignPivotKey] = self.attributes[self.primaryKey],
        [relation.relatedPivotKey] = id
    }

    if pivotData then
        for k, v in pairs(pivotData) do
            data[k] = v
        end
    end

    QueryBuilder.new(relation.pivotTable):insertAsync(data, callback)
end

--- Detach a many-to-many relationship
--- @param relationName string
--- @param id any Optional, detaches all if nil
--- @param callback function
function BaseModel:detach(relationName, id, callback)
    -- getmetatable(self).__relationDefs, not self[relationName] -- an
    -- instance property lookup for relationName would re-enter the lazy-
    -- relation __index hook and recurse; the class registry is unaffected.
    local class = getmetatable(self)
    local relation = (class.__relationDefs[relationName] or class[relationName])(self)

    if relation.type ~= 'belongsToMany' then
        error('detach() only works with belongsToMany relationships')
    end

    local query = QueryBuilder.new(relation.pivotTable)
        :where(relation.foreignPivotKey, self.attributes[self.primaryKey])

    if id then
        query:where(relation.relatedPivotKey, id)
    end

    query:deleteAsync(callback)
end

local function validRelationshipId(id)
    if type(id) == 'string' then return id ~= '' end
    return type(id) == 'number' and id == id and id % 1 == 0 and id ~= math.huge and id ~= -math.huge
end

local function normalizeRelationshipIds(value, operation, allowEmpty)
    if Database and value == Database.NULL then
        error(operation .. '() requires an ID array, not Database.NULL', 3)
    end
    if type(value) ~= 'table' then
        if validRelationshipId(value) then return { value } end
        error(operation .. '() requires a non-empty string or integer ID', 3)
    end

    local count, maxIndex = 0, 0
    for key in pairs(value) do
        if type(key) ~= 'number' or key < 1 or key % 1 ~= 0 then
            error(operation .. '() requires a dense array of IDs', 3)
        end
        count = count + 1
        if key > maxIndex then maxIndex = key end
    end
    if maxIndex ~= count then
        error(operation .. '() requires a dense array of IDs', 3)
    end
    if count == 0 then
        if allowEmpty then return {} end
        error(operation .. '() requires at least one ID', 3)
    end

    local ids, seen = {}, {}
    for index = 1, maxIndex do
        local id = value[index]
        if not validRelationshipId(id) then
            error(operation .. '() requires non-empty string or integer IDs', 3)
        end
        local key = relationIdentityKey(id)
        if not seen[key] then
            seen[key] = true
            ids[#ids + 1] = id
        end
    end
    return ids
end

local function pivotParentId(relation, operation)
    if relation.type ~= 'belongsToMany' then
        error(operation .. '() only works with belongsToMany relationships', 3)
    end
    if rawget(relation, '__queryModified') then
        error(operation .. '() cannot discard relation query modifiers', 3)
    end
    local parent = relation.parent
    local attributes = type(parent) == 'table' and rawget(parent, 'attributes')
    local parentId = type(attributes) == 'table' and attributes[parent.primaryKey]
    if not validRelationshipId(parentId) then
        error(operation .. '() requires a parent with a primary key', 3)
    end
    return parentId
end

local function pivotRow(relation, parentId, relatedId, extra)
    local data = {}
    for key, value in pairs(extra or {}) do data[key] = value end
    -- Pivot keys always come from this relationship; metadata cannot redirect
    -- an attach to a different parent or related row.
    data[relation.foreignPivotKey] = parentId
    data[relation.relatedPivotKey] = relatedId
    return data
end

local function queuePivotInsert(relation, parentId, relatedId, pivotData)
    local sql, values = QueryBuilder.new(relation.pivotTable)
        :buildInsertSql(pivotRow(relation, parentId, relatedId, pivotData))
    Database.update(sql, values)
end

local function stagePivotWrite(relation, stage)
    local function stageAndInvalidate()
        stage()
        Database.afterCommit(function() relation:invalidate() end)
    end
    if Database.inTransaction() then
        stageAndInvalidate()
        return nil, 'deferred'
    end
    return Database.transaction(stageAndInvalidate)
end

local function copyPivotData(pivotData)
    local copy = {}
    for key, value in pairs(pivotData or {}) do
        copy[key] = value
    end
    return copy
end

local function prepareAttach(relation, id, pivotData)
    local parentId = pivotParentId(relation, 'attach')
    if pivotData ~= nil and type(pivotData) ~= 'table' then
        error('attach() pivot data must be a table', 3)
    end
    return {
        relation = relation,
        parentId = parentId,
        ids = normalizeRelationshipIds(id, 'attach', false),
        isArray = type(id) == 'table',
        pivotData = copyPivotData(pivotData),
    }
end

local function performAttach(prepared)
    local relation, parentId, ids = prepared.relation, prepared.parentId, prepared.ids
    if not prepared.isArray and not Database.inTransaction() then
        local sql, values = QueryBuilder.new(relation.pivotTable)
            :buildInsertSql(pivotRow(relation, parentId, ids[1], prepared.pivotData))
        local insertedId = Database.insert(sql, values)
        relation:invalidate()
        return insertedId
    end

    return stagePivotWrite(relation, function()
        for _, relatedId in ipairs(ids) do
            queuePivotInsert(relation, parentId, relatedId, prepared.pivotData)
        end
    end)
end

local function prepareDetach(relation, id)
    return {
        relation = relation,
        parentId = pivotParentId(relation, 'detach'),
        ids = id ~= nil and normalizeRelationshipIds(id, 'detach', true) or nil,
    }
end

local function performDetach(prepared)
    local relation, parentId, ids = prepared.relation, prepared.parentId, prepared.ids
    if ids and #ids == 0 then return 0 end

    local query = QueryBuilder.new(relation.pivotTable)
        :where(relation.foreignPivotKey, parentId)
    if ids then
        if #ids == 1 then
            query:where(relation.relatedPivotKey, ids[1])
        else
            query:whereIn(relation.relatedPivotKey, ids)
        end
    end
    local inTransaction = Database.inTransaction()
    local affectedRows, status = query:delete()
    if inTransaction then
        Database.afterCommit(function() relation:invalidate() end)
    elseif affectedRows ~= nil then
        relation:invalidate()
    end
    return affectedRows, status
end

--- Attach one or more IDs; duplicate IDs in an array are inserted once.
--- Array attaches are atomic even when deduplication leaves one ID; scalar
--- attaches outside a transaction use the direct insert path.
--- @param id any Related ID or dense array of related IDs
--- @param pivotData table|nil Optional pivot attributes
--- @return number|boolean|nil result Insert ID, transaction success, or deferred
--- @return string|nil outcome Transaction status for arrays or an outer transaction
function Relation:attach(id, pivotData)
    return performAttach(prepareAttach(self, id, pivotData))
end

--- Detach one or more related IDs, or all rows when id is nil.
--- @param id any|nil Related ID, dense array of IDs, or nil for all
--- @return number|nil affectedRows
--- @return string|nil status 'deferred' inside an outer transaction
function Relation:detach(id)
    return performDetach(prepareDetach(self, id))
end

--- Sync IDs while retaining metadata on existing pivot rows.
--- @param ids table Dense array; empty clears this parent's pivot rows
--- @return boolean|nil success Nil when staged inside an outer transaction
--- @return string outcome
function Relation:sync(ids)
    local parentId = pivotParentId(self, 'sync')
    if type(ids) ~= 'table' then error('sync() requires a dense array of IDs', 2) end
    local wanted = normalizeRelationshipIds(ids, 'sync', true)
    local quotedTable = QueryBuilder.quoteIdentifier(self.pivotTable)
    local quotedForeign = QueryBuilder.quoteIdentifier(self.foreignPivotKey)
    local quotedRelated = QueryBuilder.quoteIdentifier(self.relatedPivotKey)
    local seedTable = QueryBuilder.quoteIdentifier('seed')
    local existingTable = QueryBuilder.quoteIdentifier('existing')
    local existingForeign = QueryBuilder.quoteIdentifier('existing.' .. self.foreignPivotKey)
    local existingRelated = QueryBuilder.quoteIdentifier('existing.' .. self.relatedPivotKey)
    local deleteSql = 'DELETE FROM ' .. quotedTable .. ' WHERE ' .. quotedForeign .. ' = ?'
    local deleteParams = { parentId }
    if #wanted > 0 then
        local placeholders = {}
        for index, id in ipairs(wanted) do
            placeholders[index] = '?'
            deleteParams[#deleteParams + 1] = id
        end
        deleteSql = deleteSql .. ' AND ' .. quotedRelated .. ' NOT IN (' .. table.concat(placeholders, ', ') .. ')'
    end

    return stagePivotWrite(self, function()
        Database.update(deleteSql, deleteParams)
        for _, id in ipairs(wanted) do
            local sql = 'INSERT INTO ' .. quotedTable .. ' (' .. quotedForeign .. ', ' .. quotedRelated ..
                ') SELECT ?, ? FROM (SELECT 1) AS ' .. seedTable .. ' LEFT JOIN ' .. quotedTable .. ' AS ' ..
                existingTable .. ' ON ' .. existingForeign .. ' = ? AND ' .. existingRelated ..
                ' = ? WHERE ' .. existingForeign .. ' IS NULL'
            local params = { parentId, id, parentId, id }
            Database.update(sql, params)
        end
    end)
end

--- Legacy named callback wrapper for Relation:attach().
--- @param relationName string
--- @param id any Related ID or dense array of IDs
--- @param pivotData table|nil Optional pivot attributes
--- @param callback function|nil Receives the insert ID or transaction success
function BaseModel:attach(relationName, id, pivotData, callback)
    if callback ~= nil and type(callback) ~= 'function' then
        error('attach() callback must be a function', 2)
    end
    local relation = self:relation(relationName)
    local prepared = prepareAttach(relation, id, pivotData)
    Database.runAsync(function() return performAttach(prepared) end, callback)
end

--- Legacy named callback wrapper for Relation:detach().
--- @param relationName string
--- @param id any|nil Related ID, dense array of IDs, or nil for all
--- @param callback function|nil Receives affected row count
function BaseModel:detach(relationName, id, callback)
    if callback ~= nil and type(callback) ~= 'function' then
        error('detach() callback must be a function', 2)
    end
    local relation = self:relation(relationName)
    local prepared = prepareDetach(relation, id)
    Database.runAsync(function() return performDetach(prepared) end, callback)
end
end

return HasRelationships
