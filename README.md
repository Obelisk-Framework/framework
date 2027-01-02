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

The [installation guide](https://obelisk-framework.github.io/docs/guide/installation.html) covers local server setup. For modules and generators, start with the [quick-start guide](https://obelisk-framework.github.io/docs/guide/quick-start.html) and the [CLI reference](https://obelisk-framework.github.io/docs/cli/).

## Learn the framework

For framework concepts, including relationship queries and writes, see the [ORM guide](https://obelisk-framework.github.io/docs/concepts/orm.html) and [modules and plugins guide](https://obelisk-framework.github.io/docs/concepts/modules-and-plugins.html).

## Database transactions

`db_driver` selects the SQL dialect. Connector detection keeps the existing order unless `db_connector` explicitly names a started resource; an explicit choice does not fall back to another connector.

`Database.transaction` uses one pinned `oblsk_connector` session at SERIALIZABLE isolation when all three session exports are available. Select it explicitly with `set db_connector "oblsk_connector"` when another connector is also installed:

```lua
local Wallet = BaseModel:extend('wallets')

local ok, outcome = Database.transaction(function()
    local wallet = Wallet:find(ownerId)
    if not wallet or wallet.balance < cost then return false end
    wallet:update({ balance = wallet.balance - cost })
end)
```

With pinned sessions, synchronous QueryBuilder `:update()` and `:delete()` calls, reads, inserts, and raw `tx:add()` statements execute immediately on that session. QueryBuilder writes return their affected-row count, and a later read sees earlier writes from the same callback. Returning `false`, throwing from the callback, or catching a failed SQL operation still rolls back the session. `tx:add()` remains chainable and is scoped to the active callback; using it after the callback raises before any query can reach the pool. `Database.inTransaction()` reports whether the current coroutine is in the callback, and nested transactions abort the outer transaction.

When session exports are unavailable, `Database.transaction` uses a connector's native `transactionSync(batch)` API. In this batch mode, raw `tx:add()` statements and QueryBuilder `:update()`/`:delete()` writes are queued and committed atomically after the callback. Those writes return `nil, 'deferred'` because affected-row results are not available while building the batch. Reads and immediate inserts are rejected; even if the callback catches that error, the transaction is aborted before the batch is sent. Batch mode does not provide read-your-writes.

Existing instances found with `Item:find(id)` can call `:update(data, options)` and `:delete(options)` inside either transaction mode. Their in-memory attributes, `exists` flag, and lifecycle hooks change only after a successful commit. With timestamps disabled, empty instance updates execute no SQL and still run the existing after-save hook after the transaction succeeds. `BaseModel:save()` and model creation remain unsupported because their instance state and insert hooks cannot be exposed before commit. Async operations remain unsupported because they move work to another coroutine. The low-level `Database.insert()` and QueryBuilder `:insert()` return an insert ID in pinned-session mode and are rejected in batch mode.

`Database.transaction` uses the pinned session when `oblsk_connector` exposes `beginTransactionSync()`, transaction-aware `executeSync(query, params, transactionId)`, and `finishTransactionSync(id, commitBoolean)`. Otherwise, it needs a native `transactionSync(batch)` export and returns `false, 'unsupported'` before the callback runs if neither mode is available. A failed or uncertain session start does not fall back to batch execution. You can also call `Database.commitTransaction(queries)` directly to use the native batch API on oxmysql, ghmattimysql, oblsk_connector, or a custom connector. `oblsk_connector` must have its authenticated local sidecar ready; `Database.init()` requires the `isReady()` export to return `true` and fails fast otherwise.

`options.expectedAffectedRows` remains available for instance and QueryBuilder writes. The interactive transaction checks it on the pinned session and rolls back on mismatch. Batch transactions support the guard only on `oblsk_connector`; guarded batches on other adapters return `false, 'unsupported'` before dispatch. If commit or rollback transport status is unknown, `Database.transaction` throws and does not retry automatically.

To select a custom MySQL resource, set `db_connector` to its resource name. It must export `executeSync(query, params)` and a native atomic `transactionSync(batch)` accepting `{ query, values }` entries for direct `Database.commitTransaction()` calls. `mysql-async` has no native batch adapter. PostgreSQL remains supported only through `oblsk_connector`.


## Relationship writes

Many-to-many descriptors support scoped `attach`, `detach`, and `sync`; `detach()` removes only this owner's pivot rows. `Relation:create()` supports `hasOne`, `hasMany`, `morphOne`, and `morphMany`. `Relation:delete()` deletes matching related-model rows. For `belongsToMany`, its pivot filter is scoped to this owner, but a related model shared by other owners is still deleted for everyone; use `detach()` to remove only this owner's association. See the [ORM guide](https://obelisk-framework.github.io/docs/concepts/orm.html) for query and write details.

## Client/server event migration

Secure wrappers now use stable event names instead of rotating HMAC names. Restart the bundled resource on the server and clients together; old rotating-name clients cannot communicate with the stable-name server. Plugins using wrapper signatures need no code changes, while plugins using derived names or the old handshake must migrate.

Server receivers resolve the sender to a `Player` and default to 20 attempts per player/event per 1,000 ms. Optional `onClientSecure` validation and authorization guards run before the handler and must return literal `true`; handlers still enforce domain rules. Replay-sensitive operations must consume a server-issued, player-bound operation ID or equivalent one-use state before side effects. Rate limits do not prevent replay.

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
