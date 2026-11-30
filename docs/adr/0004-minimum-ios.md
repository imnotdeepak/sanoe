# ADR 0004: Minimum iOS version (P0.10)

- **Status:** Accepted by the owner on 2026-11-29.
- **Owner:** Product owner (LycheeCorp)
- **Date:** 2026-11-29
- **Blueprint:** §11 (minimum OS open; no dual visual implementation without an ADR), §8 (HealthKit types), §9 (widgets), §15 (oldest-device baseline), §17 (P0.10)

## Context

§11 leaves the minimum OS open and asks P0 to compare iOS 18+ reach and support burden against iOS 26+ native design and API availability. ADR 0002 set iOS 18.0 as a provisional deployment target so scaffolding could start. Today is 2026-11-29; iOS 27 shipped in September 2026, and Sanoe will not launch before P11, which realistically means 2027, when iOS 28 will also exist.

## Findings

**Devices.** iOS 26 dropped only the iPhone XS, XS Max and XR (2018, A12). iOS 26 and iOS 27 both run on iPhone 11 and later, including iPhone SE (2nd and 3rd generation). So iOS 18+ reaches exactly three extra models, all from 2018.

**Adoption** (Apple's figures count iPhones that transacted on the App Store; not a census):

| Date | iOS 26, all iPhones | iOS 26, iPhones from the last four years |
|---|---|---|
| 2026-02-12 | 66% | 74% |
| 2026-06-07 | 79% | 86% |

For comparison, iOS 18 was at 82% in June 2025, so iOS 26 adoption was slower than usual. Apple had published no iOS 27 figures as of early November 2026, so the current iOS 26-or-later share is **unknown**. It is at least the June figure plus later upgraders, and it will keep rising before launch. Users still on iOS 18 include the three dropped models and people on capable devices who have not updated.

**APIs Sanoe would use that need iOS 26**

| Area | iOS 26-only capability | Blueprint relevance |
|---|---|---|
| HealthKit | Medications API (`HKUserAnnotatedMedication`, dose events), iOS 26.0+ | §8 medications import; without it, medications stay local-only on iOS 18 |
| Design | Liquid Glass system design; apps built with the iOS 26 SDK adopt it on iOS 26+ but keep the old look on iOS 18 | §11 forbids a dual visual implementation without an ADR. Supporting iOS 18 means two looks in testing and screenshots, plus availability guards around glass APIs |
| Widgets | Clear and tinted (accented) glass presentation on iOS 26 | §9 widgets must look right in each rendering mode |
| SwiftData | Model inheritance, iOS 26 | Only matters if P0.3 picks SwiftData and inheritance helps the tracker model; early releases had reported bugs |

What Sanoe needs is all available on iOS 18 as well: the `Tab` API, `@Observable`, interactive App Intents widgets, `HKStateOfMind`, and SwiftData `#Index`/`#Unique` and history tracking. So iOS 18 is technically feasible. The cost is guarding the iOS 26-only items above and testing two OS lines.

**Support and testing burden**

- GitHub's `xcode-27` CI image ships only iOS 27 simulator runtimes (ADR 0002). Testing iOS 18 needs an extra simulator runtime in CI and locally, plus an iOS 18 device for §15 and P0.6/P0.7 checks.
- §15 requires a baseline on the oldest supported physical device: an iPhone XR (A12, 3 GB) for iOS 18+, versus an iPhone 11 or SE (2nd gen) (A13) for iOS 26+.
- At a 2027 launch, iOS 26+ covers the current release and the two before it. iOS 18+ would cover four major versions.

## Options

1. **iOS 18.0+.** Adds three 2018 models and users who haven't updated. Costs: two visual systems, guarded medications import, an extra test matrix and an older baseline device. The reach gain shrinks every month until launch.
2. **iOS 26.0+ (recommended).** One visual system, Medications API available, CI matches the shipped image, and the oldest baseline device is A13. Loses the three 2018 models and users who stay on iOS 18.
3. **iOS 27.0+.** Rejected for now: it is only two months old, no adoption data exists, and it adds nothing the blueprint needs. Revisit only if launch slips past iOS 28.

## Decision

Set the minimum to **iOS 26.0** for the app and widget. Before release (P11), re-check Apple's latest adoption figures. Keep iOS 26.0 unless the iOS 26-or-later share among recent iPhones is clearly below the usual level for a launch.

Follow-up work:
- Done: `IPHONEOS_DEPLOYMENT_TARGET` changed from 18.0 to 26.0 on all four targets after the P0.3 branch merged, and ADR 0002 updated. The code had no `#available` or `@available` guards to remove.
- Run the §15 oldest-device baseline (P0.15) on an iPhone 11 or iPhone SE (2nd gen) on iOS 26.

## Not verified

- Simulator only: after the target change, lint and `ios/scripts/test.sh -parallel-testing-enabled NO` passed on 2026-11-29 on an iPhone 17 Pro iOS 26.5 simulator and an iPhone 17 iOS 27.0 simulator. Each run had 37 tests: 32 passed, 4 benchmark tests skipped (they run only on request) and 1 expected failure (the SwiftData cross-process race recorded in ADR 0003). No iOS 26.0 simulator runtime is installed, so 26.0 itself is untested, and no device run has happened.
- The current iOS 26+ share is unknown.
- The Medications API's third-party authorization flow, and whether it covers §3 medication needs, is a P0.6 or P5 question.
- Market skew is unknown: whether Sanoe's US/Canada audience uses older iPhones more than average.

## Sources

- Apple adoption figures: [MacRumors, 2026-06-09](https://www.macrumors.com/2026/06/09/ios-26-adoption-stats-wwdc/), [MacRumors, 2026-02-17](https://www.macrumors.com/2026/02/17/how-popular-is-ios-26/), [AppleInsider, 2026-06-10](https://appleinsider.com/articles/26/06/10/fewer-iphone-users-are-updating-to-ios-26-than-they-did-with-ios-18)
- No iOS 27 figures yet: [Daring Fireball, 2026-10-08](https://daringfireball.net/linked/2026/10/08/apple-is-slow-rolling-ios-27-adoption-so-far)
- Devices: [MacRumors, iOS 26 supports iPhone 11 and newer](https://www.macrumors.com/2025/06/09/ios-26-supports-iphone-11-and-newer/), [AppleInsider, iOS 27 keeps iPhone 11 and newer](https://appleinsider.com/articles/26/06/08/ios-27-keeps-iphone-11-and-newer-compatibility)
- HealthKit Medications API: [HKUserAnnotatedMedication](https://developer.apple.com/documentation/healthkit/hkuserannotatedmedication), [WWDC25 session 321](https://developer.apple.com/videos/play/wwdc2025/321/)
- SwiftData inheritance: [WWDC25 session 291](https://developer.apple.com/videos/play/wwdc2025/291/)
