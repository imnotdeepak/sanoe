# ADR 0005: Backup and restore policy (P0.4)

- **Status:** Accepted by the owner on 2026-11-29, including both owner decisions (§4 device backup, §6 passphrase) as proposed. §4 still needs App Review confirmation before release. The restore prototype waits for the P0.3 store choice.
- **Owner:** Product owner (LycheeCorp)
- **Date:** 2026-11-29
- **Blueprint:** §14 (backup and restore, storage split), §12 (two stores), §13 (restore without entitlement; no copy protection), §8 (sync identifiers), §9 (App Group), §17 (P0.4)

## Context

§14 makes an encrypted, user-initiated backup archive and restore a launch requirement. It must work on a new install and for lapsed users. P0.4 must decide data classes, storage directories, Data Protection, device-backup inclusion and exclusion flags, device-transfer behavior, export destinations and the archive format, and prototype conflict, migration and recovery handling.

## 1. Data classes

| Class | Lives in | Device backup | In the Sanoe archive |
|---|---|---|---|
| Sanoe-entered records, goals and revisions, settled scores, Energy ledger, achievements, preferences, HealthKit export links | Primary store | Included (proposed; see §4 below) | Yes |
| Derived summaries (daily, weekly and monthly summaries, baselines, insight caches) | Primary store | Included with the store | No; rebuilt after restore |
| HealthKit-derived data (imported samples, HealthKit-sourced aggregates, import checkpoints) | HealthKit cache store | **Excluded** | No; reimported from HealthKit |
| Meal photos (only if the user keeps them) | Photo directory | Follows primary-store policy | Only if the user opts in per archive |
| Widget snapshots | App Group | **Excluded** | No; republished on launch |
| Pending widget commands (if P0.7 chooses a command inbox) | App Group | Included | No: the archive drains and reconciles them first |
| Entitlement, scan quota, device credentials, attestation keys, scheduled notification requests, HealthKit and notification authorization | StoreKit, server, Keychain, system | System-defined | **Never**. Notifications are rescheduled from restored rules; permissions are requested again on the new device |

## 2. Directories and exclusion flags

- `Application Support/Sanoe/Primary/` holds the primary store. If P0.7 picks direct shared-store writes, it goes in the App Group container under the same name instead.
- `Application Support/Sanoe/HealthKitCache/` holds the HealthKit cache store, with `isExcludedFromBackup` set on **the directory**. Each store gets its own directory so SQLite sidecars (`-wal`, `-shm`) and any files the framework creates inherit the flag.
- `Application Support/Sanoe/Photos/` holds meal photos as files, not database blobs (§12).
- `<App Group>/Snapshots/` holds widget snapshots, excluded from backup.
- Never use `Caches/`: iOS may purge it under storage pressure, which would force full HealthKit reimports at random times.
- Re-apply every exclusion flag at each launch, before opening the stores. A flag can be lost when files are copied or restored.

## 3. Data Protection

| Location | Class | Why |
|---|---|---|
| Primary store, HealthKit cache, App Group (snapshots and commands) | `completeUntilFirstUserAuthentication` | HealthKit background delivery and widget writes happen while the phone is locked. `complete` would make those writes fail. P0.6 and P0.7 verify this on a device |
| Photos, archive staging files | `complete` | Only read while the app is in use |

The tradeoff: after the first unlock, data in the first row is readable while the device is locked. It stays encrypted at rest before the first unlock.

## 4. Device backup and transfer (owner accepted 2026-11-29; App Review confirmation required)

**Decision:** keep the primary store **included** in the device's iCloud or computer backup. That is the only automatic recovery path when someone moves to a new iPhone. iOS backups are controlled by the user and encrypted by Apple, and with Advanced Data Protection iCloud Backup is end-to-end encrypted. Sanoe itself never writes personal data to iCloud or CloudKit (§14).

**Risk:** App Review Guideline 5.1.3(ii) is quoted as saying apps "may not store personal health information in iCloud". Its scope for user-controlled device backups is unclear; developers have asked about it publicly without an official answer. Before release (P11), ask App Review through App Review contact or Developer Technical Support whether (a) including the primary store in device backups and (b) letting the user save the archive to iCloud Drive themselves comply.

**Fallback if the answer is no:** exclude the primary store from backup as well, and make the archive the only recovery path, with a stronger backup reminder. That is a worse experience, so it isn't the default.

**Device-to-device transfer:** the working assumption is that `isExcludedFromBackup` files are also skipped by Quick Start transfer. That comes from a developer report, not Apple documentation. Either way the HealthKit cache is rebuilt by reimport. Verify on two physical devices.

## 5. Export destinations

- The full archive is exported only through the system file exporter (`fileExporter` / document picker). The user picks the place: On My iPhone, iCloud Drive or another file provider, AirDrop, or a computer.
- The app never uploads, schedules uploads or writes to iCloud itself.
- Warn that a copy kept only on the device does not survive losing the device. Offer an opt-in backup reminder, monthly by default.
- A separate human-readable JSON or CSV export is unencrypted and carries an explicit privacy warning.

## 6. Archive format

- **Envelope:** Apple Encrypted Archive (AEA) with the `hkdf_sha256_aesctr_hmac__scrypt__none` profile: scrypt password key derivation, AES-CTR encryption, HMAC-SHA256 authentication, LZFSE compression. This is reviewed platform crypto, with no custom scheme (§14). Alternatives considered:
  - CryptoKit AES-GCM with CommonCrypto PBKDF2: would need a home-made chunked streaming construction.
  - The age format: needs a third-party scrypt implementation, which is a new dependency.
- **Contents:** an Apple Archive (`.aar`) containing:
  - `manifest.json`: format version, schema version, algorithm versions, app version, creation time, local day and time zone, per-entity record counts, a SHA-256 for each file, and whether photos are included;
  - one NDJSON file per entity, holding stable IDs, revisions and canonical units;
  - an optional `photos/` folder.
- **File:** extension `.sanoebackup`, with an exported UTType `com.lycheecorp.sanoe.backup` conforming to `public.data`.
- **Integrity:** AEA authenticates every segment, so tampering, corruption and truncation are rejected (measured, below). The manifest hashes add a check after extraction. As §13 requires, the archive does not try to stop its owner from editing it.
- **Passphrase (owner accepted 2026-11-29):**
  - AEA's scrypt profile accepts **20–256 UTF-8 bytes**. Shorter passwords are rejected, and the limit is undocumented (measured, below).
  - Offer a generated passphrase of 5–6 words by default, and allow the user's own passphrase only if it is at least 20 characters.
  - Normalize the passphrase to Unicode NFC so the same passphrase typed on different keyboards still matches.
  - The passphrase is never stored or sent anywhere. Losing it means the archive cannot be recovered, and the UI must say so.
- **Open security item:** the Swift API doesn't expose the scrypt cost, and the 8 MiB timing suggests the default cost is modest. A security review must judge the cost against offline guessing, and the timing must be measured on a device before launch.

## 7. Restore

1. Open and authenticate the archive with the passphrase. A wrong passphrase or a damaged file changes nothing.
2. Validate the manifest version, schema version, total and per-entity size limits, and paths (reject absolute paths, `..` and symlinks) **before** touching any store.
3. Show a preview: counts per entity, conflicts, and the date range covered.
4. Restore into a **staged copy** of the primary store, then swap it in atomically. Keep the pre-restore store until the user confirms, or for 7 days, so the restore can be rolled back.
5. Merge by stable ID and revision by default:
   - The higher revision wins.
   - A record with the same revision but different content counts as a conflict and is shown to the user.
   - Ledger and achievement entries are idempotent by their settlement or unlock IDs, so no award is duplicated.
   - "Replace everything" needs explicit confirmation and keeps the pre-restore copy.
6. Rebuild derived summaries. Relink HealthKit export references through the sync identifier and version metadata (§8) without re-exporting or importing twice. Reschedule notifications from the restored reminder rules.
7. Restore works without an active subscription (§13).

## Evidence so far

Envelope spike: `ios/Sanoe/Core/Backup/EncryptedArchive.swift` and `ios/Tests/Unit/EncryptedArchiveTests.swift`. The report is `docs/test-reports/2026-11-29-p0.4-archive-envelope.md`. Results:
- the round trip returns identical bytes, with no plaintext in the file;
- a wrong password, a flipped byte, a truncated file and a non-archive file are all rejected;
- the password range is 20–256 bytes;
- an 8 MiB payload took 0.07 s to write and 0.06 s to read on the simulator.

## Remaining for P0.4

- **Waits for P0.3:**
  - the conflict, migration and recovery prototype (staged restore, swap, rollback and merge on the chosen store);
  - an archive round trip of real-shaped synthetic fixtures;
  - restoring an archive from schema v1 into v2.
- **Needs physical devices:**
  - Data Protection behavior while locked (with P0.6 and P0.7);
  - the backup-exclusion flags surviving a real iCloud backup and restore;
  - Quick Start transfer;
  - restore onto a new phone;
  - an interrupted restore (app killed mid-restore).
- **Before release:** the App Review confirmation in §4 and a security review of the scrypt cost.

## Sources

- App Review Guidelines: https://developer.apple.com/app-store/review/guidelines/
- Developer questions on 5.1.3(ii) scope: https://developer.apple.com/forums/thread/844150
- AEA scrypt profile: https://developer.apple.com/documentation/applearchive/archiveencryptioncontext/profile-swift.struct/hkdf_sha256_aesctr_hmac__scrypt__none
- `setPassword(_:)`: https://developer.apple.com/documentation/applearchive/archiveencryptioncontext/setpassword(_:)
- Exclusion and device migration (developer report): https://developer.apple.com/forums/thread/749467
