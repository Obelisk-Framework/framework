--- Add stable identifiers alongside the legacy names used by existing callers.
local function ensureIdentifier(tableName)
    if not Schema.hasColumn(tableName, 'name') then
        error(tableName .. '.name is missing; run the legacy name migration first')
    end

    if not Schema.hasColumn(tableName, 'identifier') then
        Schema.table(tableName, function(table)
            table:string('identifier', 100):nullable()
        end)
    end

    local quote = Database.dialect.quoteIdentifier
    Database.query('UPDATE ' .. quote(tableName) .. ' SET ' .. quote('identifier') .. ' = ' .. quote('name') ..
        ' WHERE ' .. quote('identifier') .. ' IS NULL OR ' .. quote('identifier') .. " = ''", {})

    Schema.table(tableName, function(table)
        table:unique({'identifier'})
    end)
end

return {
    up = function()
        ensureIdentifier('actions')
        ensureIdentifier('policies')
        print('[Migration] Added stable action and policy identifiers')
    end,

    down = function()
        for _, tableName in ipairs({'actions', 'policies'}) do
            Schema.dropUnique(tableName, 'identifier')
            Schema.dropColumn(tableName, 'identifier')
        end
        print('[Migration] Removed stable action and policy identifiers')
    end,
}
