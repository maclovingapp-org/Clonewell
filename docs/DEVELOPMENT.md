# Working on Clonewell

## What it does

- **Tasks** copy a volume or a folder to a volume, a folder or a disk image. The first run copies
  everything; later runs copy only what changed (size or modification time), and refresh the
  permissions, owner, flags and extended attributes of anything whose status changed.
- **Before each run** Clonewell checks the destination (format, read-only, ownership, encryption,
  free space, another backup app's or Time Machine's data, overlap with the source) and shows what
  will be copied, replaced and removed. Blocking problems stop the run; a disk that holds another
  backup needs an explicit tick.
- **A point-in-time source**: with the helper, Clonewell makes a local snapshot
  (`tmutil localsnapshot`), mounts it read-only (`mount_apfs -s`) and copies from it, then removes it.
- **Everything is kept**: permissions, owners, ACLs, extended attributes and resource forks, BSD
  flags (locked, hidden), creation and modification dates to the nanosecond, hard links, clones
  (recreated as clones on APFS), sparse files and compressed files. Apple's backup exclusions
  (caches, swap, Trash, Spotlight, other volumes) and "exclude from backups" marks are respected.
- **Safety archive**: replaced and removed files move to `.Clonewell/Archive/<date>/` on the
  destination. Archives are kept until a run needs the space, oldest first, and optionally for at most
  30, 90 or 365 days. Archives → Prune Now removes them by hand.
- **Verification**: after copying (the copied files, or every file) or on demand, both sides are
  re-read with the cache bypassed and compared with SHA-256. Mismatches are listed.
- **Schedules**: hourly, daily, weekly, when the destination is connected, and before the Mac sleeps
  on its own. Missed runs happen at the next chance (wake, or the disk appearing).
- **Restore**: browse the copy and its archives and put files back where they were (anything
  already there is kept, renamed "before restore") or into a folder you choose. "Restore a whole Mac"
  explains Migration Assistant step by step.
- **Startable copy (advanced)**: Apple's `asr` replicates the whole system onto an erased external
  disk, after you type its name. Clearly labelled with its limits; never the main backup.
- **History** in plain language, **notifications** on failure (when turned on), and a **disk health
  check** (the disk's own report, a read-only file-system check, a timed write and read).

### Honest about Apple silicon

A Mac with Apple silicon can't start from an external disk if its internal storage has failed, and
Apple doesn't support third-party copies of the sealed system volume. So Clonewell's main product is
a complete copy of everything that is yours (the Data volume: accounts, apps, settings, files),
restorable with Migration Assistant after reinstalling macOS, or file by file. A startable copy is
offered as a clearly labelled extra.

## Architecture

```
ClonewellCore (Swift package, Foundation/Darwin only, no UI)
  Model/      BackupTask, Endpoint, Schedule, RunRecord, ScheduleCalculator, PlainLanguage
  Engine/     TreeSync (merge walk + copy), CopyRunner (a run: lock, state, space, archive),
              SafetyArchive, Verifier (SHA-256), Restorer, Metadata, Exclusions
  System/     VolumeFacts (statfs), Disks (DiskArbitration), DiskImage (hdiutil),
              SnapshotProvider (tmutil + mount_apfs), HealthCheck, StartableCopy (asr)
  Store/      TaskStore, HistoryStore (versioned JSON, atomic writes, damaged files set aside)
  Service/    BackupService (actor: requests, runs, preflight, scheduling), SystemEvents
              (disk mounts, sleep and wake), EndpointResolver
  XPC/        The helper's one-method XPC protocol and its listener
ClonewellHelper   The launch daemon (root): an XPC listener around BackupService
Clonewell.app     SwiftUI/AppKit interface; talks to the helper over XPC, or runs a BackupService
                  in its own process (with the person's rights) until the helper is approved
clonewell-cli     The engine from the command line, for tests and headless runs (not shipped)
```

How a copy works: the source and destination trees are walked in step, one directory at a time,
names sorted by their bytes, so memory stays small however big the disk. New and changed files are
written to `.clonewell-tmp-*` beside their final name and swapped into place (`renamex_np` with
`RENAME_SWAP`); the old version then moves into the archive. A run that stops (cancelled, crash,
disk pulled, disk full) leaves every item at its old or its new version; the next run deletes any
leftover temporary files and finishes the job. `.Clonewell/state.json` remembers the last complete
run. Destination APFS snapshots would be better versioning, but need Apple's
`com.apple.developer.vfs.snapshot` entitlement; the archive is built so snapshots can replace it.

## Permissions

| Capability | Mechanism | When it's asked for |
|---|---|---|
| Read every file, freeze the source, run while closed | Privileged helper (launch daemon via `SMAppService`); an administrator approves it in Login Items | When you choose Install Helper (onboarding or Settings) |
| Copy Mail, Messages, Safari and other protected folders | Full Disk Access (TCC) for Clonewell | Onboarding and Settings show the status and open the right pane |
| Notifications on failure | User notifications | Only when you turn the setting on |
| Open at login | `SMAppService.mainApp` | Off by default |

No sandbox (the job is reading a whole disk), Hardened Runtime on. No network use except Sparkle
updates through MaclovingKit. No telemetry. Logs never contain file names, paths or contents.
`docs/Permissions.md` has the details.

## Data locations

- Without the helper: `~/Library/Application Support/Clonewell/` (`tasks.json`, `History/`).
- With the helper: `/Library/Application Support/Clonewell/`, owned by root; tasks made before the
  helper was installed are moved over to it.
- On every destination: `.Clonewell/state.json`, `.Clonewell/lock`, `.Clonewell/Archive/`.
- Debug fixture mode: `~/Library/Application Support/Clonewell-Fixtures/` (disk images in `Images/`).

## Troubleshooting

- **"Helper not installed"**: Settings › Helper and access › Install Helper…, then turn on Clonewell
  in System Settings › General › Login Items. Clonewell must be in the Applications folder.
- **Files are skipped as unreadable**: grant Full Disk Access, or install the helper.
- **"The destination ignores ownership"**: Finder › Get Info on the disk › turn off "Ignore ownership
  on this volume".
- **A run says the destination is full**: Archives › Prune Now, or a bigger disk. Nothing is
  half-copied.
- **A destination formatted exFAT or FAT**: erase it as APFS in Disk Utility; those formats can't hold
  a Mac's permissions, owners, links or extended attributes.
- Logs: `log stream --predicate 'subsystem == "com.macloving.clonewell"'`.

## Development
