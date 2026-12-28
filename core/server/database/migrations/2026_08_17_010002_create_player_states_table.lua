return {
    up = function()
        Schema.create('player_states', function(t)
            t:id()
            t:string('player_type', 20)
            t:integer('player_id')
            t:string('state', 20)
            t:timestamp('state_since')
            t:timestamp('updated_at')
            t:unique({'player_type', 'player_id'})
        end)
        Schema.assertColumnDefinition('player_states', 'state_since', 'timestamp', {}, false)
        Schema.assertColumnDefinition('player_states', 'updated_at', 'timestamp', {}, false)
    end,
    down = function() Schema.drop('player_states') end,
}
