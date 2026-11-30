# Sanoe

@AGENTS.md

Sanoe is a native iPhone health and wellness app (Swift/SwiftUI, local-first) with a small Cloudflare Workers backend. Only P0.2 scaffolding exists so far: a provisional four-tab app and widget shell, a `/health` backend skeleton and CI (`docs/adr/0002-toolchain-and-ci.md`).

## Source of truth

- The blueprint in `docs/` defines what to build. Start at `docs/00_MASTER_BLUEPRINT.md`.
- `§N` in any doc means `docs/NN_*.md`. Every file is short enough to read in one pass: read the files for the task in full, never only the top of a file.
- Record decisions as ADRs in `docs/adr/` (`NNNN-short-title.md`, with status, owner and date) and summarize them in `docs/19_DECISION_LOG.md`. Test and benchmark reports go in `docs/test-reports/`.
- If the code and the blueprint disagree, or two blueprint files conflict, stop and ask. Do not edit the blueprint to match the code; blueprint changes need the owner's approval and a decision-log entry.

## Current phase

P0, stage P0-A (see the P0 gate stages in `docs/17_ROADMAP.md`). Work only on P0-A tickets unless the owner says otherwise.

## Identifiers

Use the identifiers in `docs/adr/0001-app-identifiers.md`. Never change a bundle ID, App Group ID or product ID once it exists.

## Real devices

HealthKit, widget, lock-state, App Attest and performance checks need a physical iPhone, and some HealthKit data needs an Apple Watch. When a step needs a device, say so and give the owner exact steps to run; never report a device result you did not observe.

## Commands

Run these from the repository root unless noted. CI runs the same scripts (`.github/workflows/`).

**iOS** (Xcode version pinned in `.xcode-version`; project `ios/Sanoe.xcodeproj`, scheme `Sanoe`)

- Lint Swift: `ios/scripts/lint.sh` (add `--fix` to reformat with swift-format first)
- Build and run unit and UI tests: `ios/scripts/test.sh`. It picks the newest available iPhone simulator; set `SANOE_SIMULATOR_ID=<udid>` to choose one. The result bundle goes to `ios/build/TestResults.xcresult`.
- Performance (Release builds; see each script's header for device runs): `ios/scripts/performance.sh` (launch, memory, hitches), `ios/scripts/app-size.sh` (app size) and `ios/scripts/benchmark.sh` (persistence at 100k entries). Reports go in `docs/test-reports/`.
- Build only: `xcodebuild -project ios/Sanoe.xcodeproj -scheme Sanoe -destination 'generic/platform=iOS Simulator' build`
- Run the app: open `ios/Sanoe.xcodeproj` in Xcode and run the `Sanoe` scheme on a simulator. Device runs need the owner's signing team.
- Source folders (`ios/Sanoe`, `ios/Widgets`, `ios/Tests/Unit`, `ios/Tests/UI`) are synchronized with their targets: add files to the folder and they join the target with no project edit.

**Backend** (run in `backend/`; Node version in `backend/.nvmrc`)

- Install: `npm ci`
- Lint, typecheck, test: `npm run lint`, `npm run typecheck`, `npm test`, or all three with `npm run check`. Format with `npm run lint:fix`.
- Local server: `npm run dev` (Wrangler, local only). Never deploy (AGENTS.md rule 10).
- Add dependencies only as exact versions at least about two weeks old: `npm install --save-exact --before=<YYYY-MM-DD> <pkg>@<version>`.
