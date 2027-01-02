--- Policy definition persisted for stable numeric identity and legacy adapters.
Policy = BaseModel:extend('policies')

Policy.primaryKey = 'id'
Policy.timestamps = true
Policy.fillable = {
    'name', 'identifier', 'label', 'description', 'enabled',
}

return Policy
