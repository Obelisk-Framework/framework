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

### Media upload URLs

`Storage.uploadUrl()` returns the resource-scoped `/storage/upload` endpoint. ScreenCapture's server-side upload exports send requests from FXServer, so the default `http://127.0.0.1:<storage_http_port>` origin works for captures on the same host. If an upload caller runs outside that host or needs a reverse-proxy route, set `storage_public_url` to an origin reachable by that caller:

```cfg
set storage_public_url "https://uploads.example.com"
```

The framework appends `/<resource>/storage/upload` (for example, `/core/storage/upload`). Configure the HTTP port with `storage_http_port` when the FXServer endpoint uses a non-default port.

The upload endpoint uses the selected storage driver. With `storage_driver "local"`, files go under `storage_local_path` (default `storage`). With `storage_driver "s3"`, uploads go to the configured S3-compatible bucket and returned media URLs point to that bucket; the local storage path is not required.

## Learn the framework

For framework concepts, see the [ORM guide](https://obelisk-framework.github.io/docs/concepts/orm.html) and [modules and plugins guide](https://obelisk-framework.github.io/docs/concepts/modules-and-plugins.html).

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
