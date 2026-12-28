return {
    up = function()
        Schema.create('player_injuries', function(t)
            t:id()
            t:string('player_type', 20)
            t:integer('player_id')
            t:string('zone', 40)
            t:integer('hit_count'):default(1)
            t:string('wound_type', 20)
            t:timestamp('created_at')
            t:timestamp('treated_at'):nullable()
            t:index({'player_type', 'player_id', 'treated_at'})
        end)
        Schema.assertColumnDefinition('player_injuries', 'created_at', 'timestamp', {}, false)
        Schema.assertColumnDefinition('player_injuries', 'treated_at', 'timestamp', {}, true)
    end,
    down = function() Schema.drop('player_injuries') end,
}
