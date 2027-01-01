--- Many-to-many pivot write operations and compatibility wrappers.
InteractsWithPivotTable = {}

function InteractsWithPivotTable.install(BaseModel, Relation, relationIdentityKey)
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
    local affectedRows, status = query:delete()
    if status == 'deferred' then
        Database.afterCommit(function() relation:invalidate() end)
    else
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

return InteractsWithPivotTable
