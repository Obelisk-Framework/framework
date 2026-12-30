<div align="center">
  <img alt="Obelisk Framework" src="assets/logo.png" width="180" height="180">

# Obelisk Framework

**A developer-first framework for building FiveM roleplay servers.**

Lua at the core. Vue 3 in the interface. MySQL/MariaDB and PostgreSQL behind one ORM.

[![CI](https://github.com/Obelisk-Framework/framework/actions/workflows/ci.yml/badge.svg)](https://github.com/Obelisk-Framework/framework/actions/workflows/ci.yml)
[![License: CC BY-NC 4.0](https://img.shields.io/badge/license-CC%20BY--NC%204.0-8b5cf6.svg)](https://github.com/Obelisk-Framework/framework/blob/main/LICENSE)
[![FiveM](https://img.shields.io/badge/platform-FiveM-f40552.svg)](https://fivem.net/)
[![Lua](https://img.shields.io/badge/core-Lua%205.4-2c2d72.svg?logo=lua&logoColor=white)](https://www.lua.org/)
[![Vue.js](https://img.shields.io/badge/NUI-Vue%203-42b883.svg?logo=vuedotjs&logoColor=white)](https://vuejs.org/)

[Get started](#quick-start) · [Documentation](https://obelisk-framework.github.io/docs/) · [Framework source](https://github.com/Obelisk-Framework/framework) · [Discussions](https://github.com/Obelisk-Framework/framework/discussions)
</div>

---

Obelisk gives FiveM developers a consistent foundation for data, game logic, UI, and extensions. Its conventions are shared by the framework itself, the CLI, first-party modules, and community plugins, so features remain familiar as a server grows.

## Why Obelisk?

- **One ORM, two SQL dialects** — use an Eloquent-inspired model and query API with either MySQL/MariaDB or PostgreSQL.
- **Composable modules and plugins** — keep first-party domains separate from optional or project-specific features without inventing a new structure for each resource.
- **Actions, interactions, and policies** — model player capabilities, world interaction points, and reusable authorization checks through focused interfaces.
- **A modern in-game UI** — build NUI experiences with Vue 3 and Vite, connected to Lua through Obelisk's WebView layer.
- **Convention-driven generators** — scaffold modules, plugins, models, migrations, seeders, actions, interactions, and policies from one CLI.
- **Repeatable local infrastructure** — run FXServer, the connector, and either MariaDB or PostgreSQL through Docker Compose.

## Architecture

```text
FiveM client                         FXServer
┌──────────────────┐                ┌─────────────────────────────┐
│ Vue 3 NUI        │◀── WebView ──▶│ Lua services               │
│ player interface │                │ actions · policies · ORM    │
└──────────────────┘                └──────────────┬──────────────┘
                                                   │ HTTP
                                    ┌──────────────▼──────────────┐
                                    │ oblsk_connector             │
                                    │ MySQL/MariaDB · PostgreSQL  │
                                    └─────────────────────────────┘
```

| Project | Purpose |
| --- | --- |
| [`framework`](https://github.com/Obelisk-Framework/framework) | Core Lua resource, ORM, services, Vue NUI, and CLI |
| [`infrastructure`](https://github.com/Obelisk-Framework/infrastructure) | Docker Compose stack, FXServer setup scripts, and server configuration |
| [`oblsk_connector`](https://github.com/Obelisk-Framework/oblsk_connector) | Database bridge between FXServer's Lua runtime and SQL backends |
| [`oblsk_items`](https://github.com/Obelisk-Framework/oblsk_items) | First-party item domain module |
| [`oblsk_vehicles`](https://github.com/Obelisk-Framework/oblsk_vehicles) | First-party vehicle domain module |
| [`docs`](https://github.com/Obelisk-Framework/docs) | Guides, concepts, examples, and API reference |

## Quick start

### Requirements

- [Git](https://git-scm.com/)
- [Docker](https://docs.docker.com/get-docker/) with Compose
- Node.js and npm for the connector
- A [FiveM server license key](https://keymaster.fivem.net/)

### Run a local server

The runtime stack lives in the [`infrastructure`](https://github.com/Obelisk-Framework/infrastructure) repository. Clone it, then add the framework and connector resources at the paths expected by Docker Compose:

```bash
git clone https://github.com/Obelisk-Framework/infrastructure.git
cd infrastructure

git clone https://github.com/Obelisk-Framework/framework.git core
git clone https://github.com/Obelisk-Framework/oblsk_connector.git oblsk_connector
npm ci --prefix oblsk_connector

cp server.cfg.example server.cfg
```

Add your `sv_licenseKey` to `server.cfg`, then start FXServer with MariaDB:

```bash
docker compose --profile mariadb up --build mariadb fxserver
```

To use PostgreSQL instead, set `db_driver "postgres"` and the PostgreSQL connection string in `server.cfg`, then run:

```bash
docker compose --profile postgres up --build postgres fxserver
```

For the current setup guidance, see the [installation guide](https://obelisk-framework.github.io/docs/guide/installation.html).

## Build with the CLI

Install the framework's development dependencies, then inspect the available generators:

```bash
npm install
npm run cli -- --help
```

Create a module using the framework's standard layout:

```bash
npm run cli -- make:module MyFeature
npm run cli -- registry:generate
```

Other generators include:

```text
make:plugin       make:model         make:migration
make:seeder       make:action        make:interaction
make:policy
```

Read the [quick-start guide](https://obelisk-framework.github.io/docs/guide/quick-start.html) for the generated structure and loading workflow.

## Core concepts

### Framework readiness

Use `Obelisk.ready(callback)` to run code after startup on the current side. Pending callbacks run when startup settles; callbacks registered later run immediately. The callback receives `(ready, failureReason)`, where `ready` is false and `failureReason` is set if startup failed. `Obelisk.isReady()` reports whether startup succeeded. Callback errors are logged without blocking other readiness callbacks.

```lua
Obelisk.ready(function(ready, failureReason)
    if not ready then
        print('Framework startup failed: ' .. tostring(failureReason))
        return
    end

    -- Access framework services after startup has completed.
end)
```

On the server, `playerConnecting` is deferred until required startup work finishes. Success accepts the connection without a rejection reason; failure rejects it with a general message while detailed errors stay in server logs. The client settles readiness after its bootstrap setup. Application code should use `ready()` and `isReady()`; the bootstrap-only `_markReady()` and `_markFailed(reason)` hooks settle the internal state.

### Plugin descriptors

`obelisk make:plugin` creates a `plugin.json` descriptor. `frameworkMajor` is read from the resource's `fxmanifest.lua`; hard dependencies must name installed modules or plugins, while missing optional dependencies are allowed. Installed plugin dependencies are validated for cycles and returned in dependency-first order. Existing plugins without a descriptor remain loadable.

Core does not require the `oblsk_items` module to start. Plugins that need it should declare it in `dependencies.modules`; the items module gathers their binding requirements during its lifecycle register phase and checks assigned bindings after migrations.

```json
{
  "name": "ExamplePlugin",
  "frameworkMajor": 1,
  "dependencies": { "modules": ["oblsk_items"], "plugins": [] },
  "optionalDependencies": { "modules": [], "plugins": ["oblsk_garage"] }
}
```

### Module and plugin lifecycle

Server modules and plugins can register ordered lifecycle callbacks with `LifecycleService.register(kind, name, hooks)`. Registration callbacks run before migrations, boot callbacks after the database becomes ready, and start callbacks after core scheduler/weather startup. Resource stop callbacks run in reverse module/plugin dependency order. A startup hook that throws or returns `false, reason` fails framework startup and rejects new connections.

```lua
LifecycleService.register('plugin', 'ExamplePlugin', {
    register = function(context) end,
    boot = function(context) end,
    start = function(context) end,
    stop = function(context) end,
})
```

Each hook receives a shared context with the ordered `modules` and `plugins` registry names, followed by its own component name and kind. Lifecycle hooks are separate from `Obelisk.ready(callback)`, which remains the consumer notification for completed startup.

### ORM

Models, relationships, query building, schemas, migrations, and transactions share one Lua API. `db_driver` selects the SQL dialect. Connector detection keeps the existing order unless `db_connector` explicitly names a started resource; an explicit choice does not fall back to another connector.

`Database.transaction` runs the callback on one pinned `oblsk_connector` session at SERIALIZABLE isolation. Select it explicitly with `set db_connector "oblsk_connector"` when another connector is also installed:

```lua
local Wallet = BaseModel:extend('wallets')

local ok, outcome = Database.transaction(function()
    local wallet = Wallet:find(ownerId)
    if not wallet or wallet.balance < cost then return false end
    wallet:update({ balance = wallet.balance - cost })
end)
```

Synchronous QueryBuilder `:update()` and `:delete()` calls, reads, inserts, and raw `tx:add()` statements execute immediately on the pinned session. QueryBuilder writes return their affected-row count, and a later read sees earlier writes from the same callback. Returning `false`, throwing from the callback, or catching a failed SQL operation still rolls back the session. `tx:add()` remains chainable and is scoped to the active callback; using it after the callback raises before any query can reach the pool. `Database.inTransaction()` reports whether the current coroutine is in the callback, and nested transactions abort the outer transaction.

Existing instances found with `Item:find(id)` can call `:update(data, options)` and `:delete(options)` inside the callback. Their in-memory attributes, `exists` flag, and lifecycle hooks change only after a successful commit. Empty instance updates execute no SQL and still run the existing after-save hook after the transaction succeeds. `BaseModel:save()` and model creation remain unsupported because their instance state and insert hooks cannot be exposed before commit. Async operations remain unsupported because they move work to another coroutine. The low-level `Database.insert()` and QueryBuilder `:insert()` return an insert ID from the transaction session.

`Database.transaction` requires `oblsk_connector`'s `beginTransactionSync()`, transaction-aware `executeSync(query, params, transactionId)`, and `finishTransactionSync(id, commitBoolean)` exports. Batch-only adapters return `false, 'unsupported'` before the callback runs. You can still call `Database.commitTransaction(queries)` directly to use the existing native batch API on oxmysql, ghmattimysql, oblsk_connector, or a custom connector. It does not provide read-your-writes because its statements are committed as a batch after construction.

`options.expectedAffectedRows` remains available for instance and QueryBuilder writes. The interactive transaction checks it on the pinned session and rolls back on mismatch. Batch transactions support the guard only on `oblsk_connector`; guarded batches on other adapters return `false, 'unsupported'` before dispatch. If commit or rollback transport status is unknown, `Database.transaction` throws and does not retry automatically.

To select a custom MySQL resource, set `db_connector` to its resource name. It must export `executeSync(query, params)` and a native atomic `transactionSync(batch)` accepting `{ query, values }` entries for direct `Database.commitTransaction()` calls. `mysql-async` has no native batch adapter. PostgreSQL remains supported only through `oblsk_connector`.

### Actions and interactions

An **action** can be invoked from UI, a keybind, or another script. An **interaction** associates behavior with a position or entity in the game world. Both use a small execution contract:

```lua
local function execute(player, subject, data)
    -- Perform the action or interaction.
end

return execute
```

### Policies

Policies are reusable checks evaluated before an action or interaction runs. They can enforce distance, permissions, cooldowns, inventory requirements, or project-specific rules.

```lua
local function check(player, data)
    return true
end

return check
```

If any attached policy returns `false`, execution is cancelled.

### Client/server events

`Obelisk.onClientSecure`, `emitClientSecure`, `onServerSecure`, and `emitServerSecure`
keep their plugin-facing signatures, but now use **stable names**, not rotating
HMAC names. No handshake is required. The `Secure` suffix is a compatibility name,
not a promise that a client or its payload can be trusted.

Server receivers resolve the native sender to a `Player` and limit each
player/event to **20 attempts per 1,000 ms** by default, including rejected
payloads. An optional third argument to `onClientSecure` adds synchronous guards:

```lua
Obelisk.onClientSecure('garage:open', function(player, garageId)
    GarageService.open(player, garageId)
end, {
    validate = function(player, garageId)
        return type(garageId) == 'number' and garageId > 0
            and garageId < math.huge and garageId % 1 == 0
    end,
    authorize = function(player, garageId)
        return GarageService.canOpen(player, garageId) == true
    end,
    rateLimit = { max = 5, windowMs = 1000 },
})
```

Guards must return literal `true`; false, nil, or errors reject the request.
Validation runs before authorization, and both run before the handler. Existing
two-argument registrations still work: their handlers **must** enforce payload
shape, ownership, permissions, distance and other domain rules themselves. Client
receivers accept only server-origin events, but clients remain untrusted.

Replay-sensitive operations (purchases, rewards, etc.) must atomically consume a
**server-issued, player-bound operation ID** or enforce an equivalent one-use
state transition before side effects. Consume before yielding; use a database
constraint/transaction when persistence is involved. Rate limits are not replay
protection. Do not accept a fresh client-generated ID as proof of a new operation.

**Rollout:** restart the bundled resource on server and clients together. Old
rotating-name clients and new stable-name servers cannot communicate through
these APIs. Plugins calling the four wrappers need no send/receive changes;
plugins using raw derived names or the old handshake must migrate. Native names
are `obelisk:secure:client_to_server:<logicalEvent>` and
`obelisk:secure:server_to_client:<logicalEvent>`; ordinary event APIs are unchanged.
`SecureEventService.startSession` remains a no-op, `endSession` clears rate buckets,
and `EventNaming.deriveName` is retained only as a deprecated compatibility helper.
Rollback by reverting this change and restarting server and clients together;
there is no data migration.

### Modules and plugins

Modules contain first-party domain behavior maintained with the framework. Plugins provide optional, third-party, or server-specific functionality. Both follow the same conventions and load as part of the core resource.

## Development

```bash
# Framework and Lua tests (requires Lua 5.4)
npm test

# Vue NUI
cd web
npm install
npm run dev
npm run build
```

Runtime behavior that depends on FiveM natives, network events, NUI, or real database I/O should also be verified on a running server.

## Contributing

Contributions are welcome. Before opening a pull request:

1. Fork [`Obelisk-Framework/framework`](https://github.com/Obelisk-Framework/framework) and branch from `main`.
2. Follow the existing module, plugin, and service conventions.
3. Add or update relevant tests.
4. Run `npm test` and verify runtime changes on FXServer where applicable.
5. Describe what changed, why it changed, and any environment requirements in the pull request.

See the framework's [contribution guide](https://github.com/Obelisk-Framework/framework/blob/main/CONTRIBUTING.md) for complete details. Bugs and feature requests can be submitted through [GitHub Issues](https://github.com/Obelisk-Framework/framework/issues).

## License

The framework is distributed under the [Creative Commons Attribution-NonCommercial 4.0 International license](https://github.com/Obelisk-Framework/framework/blob/main/LICENSE). You may share and adapt it with attribution for non-commercial purposes. Review the full license before redistributing or building on the project.

---

<div align="center">
  <strong>Build your world on a foundation made for developers.</strong>
</div>
