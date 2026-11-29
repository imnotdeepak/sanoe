# Sanoe

@AGENTS.md

Sanoe is a native iPhone health and wellness app (Swift/SwiftUI, local-first) with a small Cloudflare Workers backend. Nothing is implemented yet.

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

Not set up yet. P0.2 must replace this section with the exact build, test, lint and run commands for the iOS app and the backend.
