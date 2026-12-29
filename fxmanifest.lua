fx_version 'cerulean'
game 'gta5'

author 'Obelisk Framework'
description 'Modern FiveM Framework with Lua, Vue 3, and MariaDB'
version '1.0.0'

-- Dependencies
dependencies {
    '/server:5848',
    '/onesync'
}

-- UI
ui_page 'core/html/index.html'

files {
    'core/html/**/*',
    -- Config examples are data files: clients may load them as a fallback,
    -- but they must not be executed as shared scripts.
    'modules/*?/shared/**/*.lua.example',
    'plugins/*?/shared/**/*.lua.example'
}

-- Shared scripts (load order matters)
shared_scripts {
    'core/shared/**/*.lua',
    'core/locales/*.lua',
    'plugins/*?/locales/*.lua',
    -- Cfx's MatchFiles strips the character immediately before a slash when
    -- it enters the recursive wildcard path. The trailing ? keeps the * in
    -- the directory prefix, so every provisioned module/plugin is expanded.
    'modules/*?/shared/**/*.lua',
    'plugins/*?/shared/**/*.lua'
}

-- Server scripts
server_scripts {
    -- ORM Layer
    'core/server/ORM/Dialects/Init.lua',
    'core/server/ORM/Dialects/MySQL.lua',
    'core/server/ORM/Dialects/Postgres.lua',
    'core/server/ORM/Database.lua',
    'core/server/ORM/QueryBuilder.lua',
    'core/server/ORM/Schema.lua',
    'core/server/ORM/HasRelationships.lua',
    'core/server/ORM/HasAttributes.lua',
    'core/server/ORM/BaseModel.lua',
    
    -- Core Services
    'core/server/Services/Hooks.lua',
    'core/server/Services/ActionService.lua',
    'core/server/Services/InteractionService.lua',
    'core/server/Services/PolicyService.lua',
    'core/server/Services/NotificationService.lua',
    'core/server/Services/ProgressService.lua',
    'core/server/Services/KeybindService.lua',
    'core/server/Services/storage/*.lua',
    'core/server/Services/*.lua',

    -- Config
    'core/server/Config/*.lua',

    -- Models
    'core/server/Models/**/*.lua',
    
    -- Policies
    'core/server/Policies/**/*.lua',

    -- Traits
    'core/server/Traits/**/*.lua',

    -- Modules/plugins define services and register deferred actions before
    -- bootstrap starts migrations and inspects their globals.
    'modules/*?/server/**/*.lua',
    'plugins/*?/server/**/*.lua',

    -- Bootstrap must run after all server scripts have registered globals.
    'core/server/bootstrap.lua'
}

-- Client scripts
client_scripts {
    -- Client Services
    'core/client/Services/KeybindService.lua',
    'core/client/Services/InteractionService.lua',
    'core/client/Services/NotificationService.lua',
    'core/client/Services/ProgressService.lua',
    'core/client/Services/**/*.lua',
    'core/client/TranslationsService.lua',
    'core/server/Services/storage/sha256.lua',

    -- Client Actions
    'core/client/actions/**/*.lua',
    
    -- Load bundled client scripts before client bootstrap consumes globals.
    'modules/*?/client/**/*.lua',
    'plugins/*?/client/**/*.lua',

    'core/client/bootstrap.lua'
}
