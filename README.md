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

For framework concepts, see the [ORM guide](https://obelisk-framework.github.io/docs/concepts/orm.html) and [modules and plugins guide](https://obelisk-framework.github.io/docs/concepts/modules-and-plugins.html).

## Database transactions

`db_driver` selects the SQL dialect. Connector detection keeps the existing order unless `db_connector` explicitly names a started resource; an explicit choice does not fall back to another connector.

`Database.transaction` batches writes through the connector's native transaction API:

The guarded transfer example requires `oblsk_connector`. Select it explicitly with `set db_connector "oblsk_connector"` when another connector is also installed.

```lua
local function transfer(amount, fromId, toId)
    local ok, outcome = Database.transaction(function(tx)
        tx:add(
            'UPDATE accounts SET balance = balance - ? WHERE id = ? AND balance >= ?',
            {amount, fromId, amount},
            { expectedAffectedRows = 1 }
        )
        tx:add(
            'UPDATE accounts SET balance = balance + ? WHERE id = ?',
            {amount, toId},
            { expectedAffectedRows = 1 }
        )
    end)
    return ok, outcome
end
```

The framework adapts native batch keys: `oxmysql` receives `{ query, values }`, `ghmattimysql` receives `{ query, parameters }`, and `oblsk_connector` receives `{ query, values, expectedAffectedRows }`. `expectedAffectedRows` is supported only by `oblsk_connector`; guarded batches on other connectors return `false, 'unsupported'` before dispatch. Omit the guard option for unguarded transactions on oxmysql, ghmattimysql, or a custom connector. A successful boolean-only native call maps to `committed`; a false result without a definitive rollback status throws because the transaction outcome may be unknown. Do not retry such an error automatically.

To select a custom MySQL resource, set `db_connector` to its resource name. It must export `executeSync(query, params)` and a native atomic `transactionSync(batch)` accepting `{ query, values }` entries. A compatible custom transaction may return `(true, 'committed')` or `(false, 'rolled_back'|'not_started'|'unsupported')`; `true` without a status also means committed. A false result without a definitive status or a thrown error is treated as unknown. Custom connectors do not support `expectedAffectedRows` through this framework API. The built-in `mysql-async` adapter does not expose this native transaction contract, so `Database.transaction` returns unsupported for it. PostgreSQL remains supported only through `oblsk_connector`.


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
