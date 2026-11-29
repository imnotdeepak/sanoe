# ADR 0002: Engineering toolchain, project layout and CI (P0.2)

- **Status:** Proposed. The owner accepts or changes it at the P0-A gate.
- **Owner:** Product owner (LycheeCorp)
- **Date:** 2026-11-29
- **Blueprint:** §11 (architecture, repository layout, CI), §13 (backend), §17 (P0.2, P0.10)

## Context

P0.2 needs native Xcode targets, a provisional app and widget shell, a backend skeleton, CI that builds, tests and lints Swift and TypeScript, and a pinned toolchain. §11 asks for minimal, pinned, audited dependencies and leaves the minimum iOS version to P0.10.

## Decision

**iOS**

| Item | Choice |
|---|---|
| Xcode | 27.0 (27A266a), pinned in `.xcode-version` |
| Language | Swift 6 language mode. The app target uses Xcode's defaults of MainActor default isolation and approachable concurrency; the widget and test targets are nonisolated by default |
| Targets | `Sanoe` (app), `SanoeWidgetsExtension`, `SanoeTests` (Swift Testing), `SanoeUITests` (XCTest UI), all with ADR 0001 bundle IDs |
| Platform | iPhone only (`TARGETED_DEVICE_FAMILY = 1`), iOS SDK only |
| Deployment target | iOS 18.0 on every target for now. ADR 0004 sets the minimum to iOS 26.0; the targets change after the P0.3 branch merges |
| Layout | §11 proposed layout: `ios/Sanoe/App`, `ios/Widgets`, `ios/Tests/Unit`, `ios/Tests/UI` |
| Scheme | Shared `Sanoe` scheme runs unit and UI tests; UI tests run serially |
| Swift lint | `swift-format` bundled with the Xcode toolchain (`ios/.swift-format`), no third-party linter |
| Dependencies | None |

**Backend** (`backend/`)

| Item | Choice |
|---|---|
| Runtime | Cloudflare Workers, `compatibility_date = 2026-11-01`, no bindings, no account, no deploy script |
| Node / npm | Node 24 (`.nvmrc`, `engines`), npm 11 with a committed lockfile |
| Packages (exact) | hono 4.13.18; dev: wrangler 4.162.0, typescript 7.0.2, vitest 5.1.0, @biomejs/biome 2.6.7, @cloudflare/workers-types 5.20261114.1 |
| Lint and format | Biome |
| Tests | Vitest in Node via `app.request()`. Move to `@cloudflare/vitest-pool-workers` when D1 tests (P0.9) need the Workers runtime |

Dependency policy: exact versions, and only releases published at least about two weeks before installing them (`npm install --save-exact --before=<date>`). `npm audit` reported 0 vulnerabilities at install on 2026-11-29.

**CI** (GitHub Actions)

- `.github/workflows/ios.yml` runs on the `xcode-27` image (macOS 27; generally available since 2026-11-23). It selects `/Applications/Xcode_<.xcode-version>.app` and fails with a clear error if that Xcode is missing, then runs `ios/scripts/lint.sh` and `ios/scripts/test.sh`. The standard `macos-26` image only has Xcode 26.x.
- `.github/workflows/backend.yml` runs on `ubuntu-24.04`: `npm ci`, lint, typecheck, test.
- Actions are pinned by commit SHA, `permissions: contents: read`, checkout without persisted credentials, and path filters so each workflow runs only for its own files.

## Not decided here

- Minimum iOS version: decided in ADR 0004 (iOS 26.0). No iOS 26 simulator runtime is on the `xcode-27` CI image, which has only iOS 27 runtimes; iOS 26.5 is installed locally.
- Entitlements and capabilities (App Groups, HealthKit, App Attest): added by the P0.6 and P0.7 spikes.
- Signing team: the owner sets `DEVELOPMENT_TEAM` in Xcode for device builds; simulator builds and CI need none.
- Synthetic fixtures: delivered with the P0.3 schema prototype (`ios/Tests/Unit/Persistence/Fixtures/`, seeded generator and committed manifest; ADR 0003).

## Consequences

Toolchain bumps change `.xcode-version`, the CI image label if needed, and this ADR. A newer dependency version is a deliberate pinned update, not a range. If GitHub retires the `xcode-27` label, the iOS workflow fails at Xcode selection rather than silently using another Xcode.
