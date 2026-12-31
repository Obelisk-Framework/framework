--- Migration: Convert the legacy action name stored in keybinds.action_id
--- into the persisted UUID from actions.id. This runs before the later
--- action_id -> name column rename.
return {
    up = function()
        Schema.table('keybinds', function(table)
            table:uuid('action_id_int'):nullable()
        end)

        local rows = Database.query('SELECT id, action_id FROM keybinds', {})
        for _, row in ipairs(rows or {}) do
            local action = Database.query('SELECT id FROM actions WHERE action_id = ?', {row.action_id})
            if action and action[1] then
                Database.update('UPDATE keybinds SET action_id_int = ? WHERE id = ?', {action[1].id, row.id})
            else
                print('[Migration] WARNING: keybind #' .. row.id .. ' references unknown action_id "' .. tostring(row.action_id) .. '", leaving action_id_int NULL')
            end
        end

        Schema.dropColumn('keybinds', 'action_id')
        Schema.renameColumn('keybinds', 'action_id_int', 'action_id')

        print('[Migration] Converted keybinds.action_id to a UUID FK against actions.id')
    end,

    down = function()
        error('This migration is not reversible: the original varchar action_id values are not recoverable once dropped.')
    end
}
