# ADR 0006: Goal safety and validation policy, water and quantity rules (P0.11, P0-A part)

- **Status:** Accepted by the owner on 2026-11-29, including the owner decisions (default target, default role, fluid-restriction setting) as proposed. The numeric limits in §3 and §5 stay provisional: a qualified reviewer must approve them before P1 ships.
- **Owner:** Product owner (LycheeCorp)
- **Date:** 2026-11-29
- **Blueprint:** §4 (goal types, roles, safety validation), §5 (score caps), §3 (water tracker), §10 (pacing reminders), §12 (goal revisions), §17 (P0.11, P0-A scope)

## Context

§17 puts only the water and quantity part of P0.11 in stage P0-A, because P1 builds the water feature end to end. §4 requires:
- a central validation engine that returns valid, warning or non-scoreable/invalid, with a reason and a policy version;
- validating records separately from targets;
- never rejecting valid observations because they are undesirable;
- warnings that cannot be bypassed to earn unsafe progression;
- for water, capping scoring at a validated target, with an evidence-reviewed policy for excessive targets and no encouragement to overdrink;
- no invented universal clinical thresholds.

This ADR does not cover the rest of P0.11: nutrition, cold exposure, exercise, medication, sensitive outcome goals, range and reduction goals, and the full role policy. That work belongs to stage P0-B.

## Decision

### 1. Validation contract (all goal types)

- `GoalValidation` has four outcomes:
  - **valid**: stored and scoreable;
  - **warning**: stored and scoreable, with reasons shown to the user;
  - **non-scoreable**: stored only as an observation or logging goal, so it never earns score, Energy or streaks;
  - **invalid**: rejected and not stored.
- Every result carries reason codes and a policy version string. Each goal revision stores the policy version it was checked against (§12 `GoalRevision`, safety policy version).
- Targets and entries are validated separately. An entry is only rejected when it is impossible: no volume unit, a non-finite value, or a value of zero or less. Unusually large entries ask for confirmation and are never refused. Undo and corrections edit or delete an entry (§4), so negative entries are never needed.
- Being non-scoreable cannot be bypassed. Completion for a non-scoreable target is *no contribution*, not zero and not 100%, so the goal adds nothing to the score or to the coverage denominator. The user can still log, chart and keep the goal as an observation.
- When a policy version changes, existing goal revisions keep their original result for the days already settled. Future days are checked again under the new version, and if a goal changes category, the user is told before the next local day.

### 2. Water units

- Millilitres are canonical. The supported units are ml, L and US fl oz (29.5735295625 ml exactly).
- Imperial fl oz (28.4130625 ml) is **not** supported yet. Canada mostly uses metric, but HealthKit and some users use imperial ounces. Decide it in P0.12 (markets and units).
- Validation always runs on the canonical value, so the same target gets the same result in any unit (tested).

### 3. Water target limits (provisional policy `water-1`)

| Daily target | Result | Behavior |
|---|---|---|
| Not finite, ≤ 0, or not a volume | Invalid | Rejected |
| > 0 to 4,000 ml | Valid | Scored; completion is `clamp(observed / target, 0, 1)` |
| > 4,000 to 6,000 ml | Warning | Scored. Show a calm, non-alarming note: needs vary with body size, heat and activity, most fluid needs are met by drinking to thirst, and anyone told to limit fluids should follow that advice |
| > 6,000 ml | Non-scoreable | Kept as an observation or logging goal, with no score, Energy or streak credit and no pacing reminders. The user is told why, and can lower the target to make it scoreable |

Why these numbers (sources below):
- **4,000 ml:** reference intakes for healthy adults are *total* water from all drinks and food. The US National Academies set 3.7 L (men) and 2.7 L (women); EFSA set 2.5 L and 2.0 L, with a 95th percentile of 4.0 L for men. A drinks-only target above 4 L is above the usual range for most people. It is not unsafe in itself, since heat and heavy exercise raise needs, so it only gets a warning.
- **6,000 ml:** no tolerable upper intake level exists for water, because healthy kidneys excrete excess water. That excretion is limited: in a controlled study, healthy adults' urine output peaked at about 0.78 L per hour. Water intoxication comes from drinking faster than the kidneys can clear it. A daily target is not a clinical cutoff. The 6 L line is a **product guardrail**: Sanoe will not award progress for very high intake, so its game mechanics never reward overdrinking. It sits 50% above the high reference value.
- These are **not** medical thresholds and must not be described as safe or unsafe intake. **Gate:** a qualified clinician or dietitian reviews both numbers and the warning copy before P1 ships, and the decision log records the result. A change after review ships as `water-2`.

### 4. Water entry check

- A single entry above 2,000 ml asks "Log 2.5 L?" to catch typos such as 2,500 typed instead of 250. It is a data-entry check, not a health limit, and the entry is saved once confirmed.
- No warnings or limits on the *logged daily total*: §4 forbids rejecting observations, and Sanoe doesn't diagnose.

### 5. Scoring and reminders (rules P1 must follow)

- Completion stops at 100%; there's no credit above the target (§5). A met target earns the same as any other met primary goal.
- Water is never automatically promoted to a primary goal (§4). Setup offers water as a primary goal, but the user chooses (owner accepted 2026-11-29).
- **Default target (owner accepted 2026-11-29):** setup must not present a number as a recommendation. It shows an editable starting value of 2,000 ml (about 68 fl oz), labeled "starting point, change it to suit you", with no clinical wording.
- **Pacing reminders (§10):**
  - never suggest drinking more than 500 ml in one reminder, or catching up on the day's shortfall all at once;
  - no reminders in the last hour before the user's set bedtime or quiet hours;
  - never send pacing reminders for a non-scoreable target.
  - The 500 ml figure is well below the measured peak of about 0.78 L per hour. It has the same review gate as §3.

### 6. Age and contraindications

- Sanoe collects no age, sex, weight or medical conditions for water goals, and the limits do not vary by person. Personalized targets would need data and review that V1 doesn't have.
- Owner accepted 2026-11-29: add a setting "I've been told to limit fluids" that turns off water warnings and pacing reminders, makes water goals logging-only by default, and keeps the user's target as an observation. It stores nothing beyond the flag, which stays on the device and is included in the backup archive.
- Age eligibility comes from P0.12 (markets). EFSA treats people aged 14 and over as adults for water. Users under 14 are not supported unless P0.12 changes that.

## Implementation

`ios/Sanoe/Engines/Goals/` holds `Volume.swift` (units and conversion), `GoalValidation.swift` (the shared contract) and `WaterGoalPolicy.swift` (policy `water-1`). They are pure Swift value types with no UI or persistence imports (§11). Widgets and views must call this policy, never copy its numbers (AGENTS.md rule 3). Persisting the policy version waits for the P0.3 store choice.

Tests: `ios/Tests/Unit/WaterGoalPolicyTests.swift` covers the §4 cases required for this stage: excessive hydration targets, zero, negative and non-finite targets, unit conversions and round trips, the same result in every unit, the completion cap, and no completion for non-scoreable or invalid targets. The report is `docs/test-reports/2026-11-29-p0.11-water-goal-policy.md`.

## Not covered here (stage P0-B)

Nutrition (including the 800 kcal ceiling test), cold exposure, exercise caps, medication and supplements, outcome goals (weight, heart, mood, symptoms, cycle), range and reduction goals, the full role policy, and how other trackers handle age or contraindications.

## Sources

- National Academies, *Dietary Reference Intakes for Water, Potassium, Sodium, Chloride, and Sulfate* (2004/2005), adequate intake and no upper limit: https://www.nationalacademies.org/news/report-sets-dietary-intake-levels-for-water-salt-and-potassium-to-maintain-health-and-reduce-chronic-disease-risk
- EFSA, Scientific Opinion on Dietary Reference Values for water (2010): https://www.efsa.europa.eu/en/topics/topic/drv
- Peak rates of diuresis in healthy humans during oral fluid overload (about 0.78 L per hour): https://pubmed.ncbi.nlm.nih.gov/11732457/
