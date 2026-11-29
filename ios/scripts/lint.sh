#!/usr/bin/env bash
# Lint Swift sources with the swift-format bundled in the Xcode toolchain (config: ios/.swift-format).
#
# Usage: ios/scripts/lint.sh          check only; fails on any finding
#        ios/scripts/lint.sh --fix    rewrite files in place, then check
set -euo pipefail

cd "$(dirname "$0")/.."

sources=(Sanoe Shared Tests Widgets)

if [[ "${1:-}" == "--fix" ]]; then
  xcrun swift-format format --in-place --parallel --recursive "${sources[@]}"
fi

xcrun swift-format lint --strict --parallel --recursive "${sources[@]}"
