--- Migration: rename actions.action_id to actions.name. The old name read
--- like a foreign key to itself; this column is the action's own string
--- business key (e.g. "gasstation:refill"), not a reference to anything.
return {
    up = function()
        local hasLegacyName = Schema.hasColumn('actions', 'action_id')
        local hasCurrentName = Schema.hasColumn('actions', 'name')
        if hasLegacyName and hasCurrentName then
            error('actions has both action_id and name; inspect the table before migration')
        elseif hasLegacyName then
            Schema.renameColumn('actions', 'action_id', 'name')
        elseif not hasCurrentName then
            error('actions has neither action_id nor name; inspect the table before migration')
        end
        print('[Migration] Renamed actions.action_id to actions.name')
    end,

    down = function()
        local hasLegacyName = Schema.hasColumn('actions', 'action_id')
        local hasCurrentName = Schema.hasColumn('actions', 'name')
        if hasLegacyName and hasCurrentName then
            error('actions has both action_id and name; inspect the table before rollback')
        elseif hasCurrentName then
            Schema.renameColumn('actions', 'name', 'action_id')
        elseif not hasLegacyName then
            error('actions has neither action_id nor name; inspect the table before rollback')
        end
    end
}
