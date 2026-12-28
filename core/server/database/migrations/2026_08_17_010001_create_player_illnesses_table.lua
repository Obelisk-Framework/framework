return {
    up = function()
        Schema.create('player_illnesses', function(t)
            t:id()
            t:string('player_type', 20)
            t:integer('player_id')
            t:string('illness_type', 40)
            t:string('stage', 20)
            t:integer('exposure_accumulated'):default(0)
            t:timestamp('onset_at')
            t:timestamp('treated_at'):nullable()
            t:index({'player_type', 'player_id', 'treated_at'})
        end)
        Schema.assertColumnDefinition('player_illnesses', 'onset_at', 'timestamp', {}, false)
        Schema.assertColumnDefinition('player_illnesses', 'treated_at', 'timestamp', {}, true)
    end,
    down = function() Schema.drop('player_illnesses') end,
}
