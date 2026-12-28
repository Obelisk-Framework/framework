--- Migration: rename policies.policy_id to policies.name, for the same
--- reason as actions.action_id -> actions.name. The policies table itself
--- is currently unused (PolicyService keeps its registry in memory), but
--- the column is renamed for consistency in case it's read from directly.
return {
    up = function()
        local hasLegacyName = Schema.hasColumn('policies', 'policy_id')
        local hasCurrentName = Schema.hasColumn('policies', 'name')
        if hasLegacyName and hasCurrentName then
            error('policies has both policy_id and name; inspect the table before migration')
        elseif hasLegacyName then
            Schema.renameColumn('policies', 'policy_id', 'name')
        elseif not hasCurrentName then
            error('policies has neither policy_id nor name; inspect the table before migration')
        end
        print('[Migration] Renamed policies.policy_id to policies.name')
    end,

    down = function()
        local hasLegacyName = Schema.hasColumn('policies', 'policy_id')
        local hasCurrentName = Schema.hasColumn('policies', 'name')
        if hasLegacyName and hasCurrentName then
            error('policies has both policy_id and name; inspect the table before rollback')
        elseif hasCurrentName then
            Schema.renameColumn('policies', 'name', 'policy_id')
        elseif not hasLegacyName then
            error('policies has neither policy_id nor name; inspect the table before rollback')
        end
    end
}
