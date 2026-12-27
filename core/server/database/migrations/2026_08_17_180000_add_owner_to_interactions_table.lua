return {
    up = function()
        local addOwnerType = not Schema.hasColumn('interactions', 'owner_type')
        local addOwnerId = not Schema.hasColumn('interactions', 'owner_id')
        local addUnique = not Schema.hasUniqueIndex('interactions', 'interactions_owner_type_owner_id_unique')

        Schema.table('interactions', function(table)
            if addOwnerType then table:string('owner_type', 50):nullable() end
            if addOwnerId then table:integer('owner_id'):nullable() end
            if addUnique then table:unique({'owner_type', 'owner_id'}) end
        end)
        print('[Migration] Added owner_type/owner_id to interactions')
    end,

    down = function()
        Schema.dropUnique('interactions', 'owner_type_owner_id')
        Schema.dropColumn('interactions', 'owner_id')
        Schema.dropColumn('interactions', 'owner_type')
        print('[Migration] Dropped owner_type/owner_id from interactions')
    end
}
