--- ActionPolicy - pivot row attaching a PolicyService-registered policy to
--- an action UUID. Action names remain the stable runtime and hook identifiers.
ActionPolicy = BaseModel:extend('action_policy')

ActionPolicy.primaryKey = 'id'
ActionPolicy.timestamps = true
ActionPolicy.fillable = { 'action_id', 'policy_id', 'data' }
ActionPolicy.casts = { data = 'json' }

return ActionPolicy
