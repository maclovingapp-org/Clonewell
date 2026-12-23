# Permissions

Clonewell asks for what its job needs, when the feature that needs it is turned on. This table
matches the real entitlements and Info.plist keys.

| Capability | Mechanism | Entitlement / key | Asked when | Without it |
|---|---|---|---|---|
| Read every file on a volume, freeze the source with a snapshot, run copies while the app is closed | Privileged helper: a launch daemon (`Contents/Library/LaunchDaemons/com.macloving.clonewell.helper.plist`) registered with `SMAppService.daemon`. macOS asks an administrator to approve it in System Settings › General › Login Items | None (SMAppService needs no entitlement). The helper is signed by your team with Hardened Runtime | Install Helper (onboarding page 2, Settings, the notice on a task page) | The app copies with the person's own rights, while it's open (menu bar), from the live disk. It says so on every task page and in each run's details |
| Protected user folders (Mail, Messages, Safari…) | Full Disk Access (TCC), granted by the person | None | Onboarding page 3 and Settings show the live status and open Privacy › Full Disk Access | Those items are reported as unreadable, never silently skipped |
| Notify when a copy fails or doesn't verify | `UNUserNotificationCenter` | None | When the person turns on "Tell me when a copy fails" (Settings or the task editor) | No notifications; failures still show in the index and History |
| Open at login | `SMAppService.mainApp` | None | Settings › Open Clonewell at login (off by default) | — |
| Updates | Sparkle through MaclovingKit, network to macloving.app only | None (not sandboxed) | Automatic checks per Sparkle defaults | — |

Not used: App Sandbox (a disk backup must read the whole disk), Accessibility, Input Monitoring,
Screen Recording, camera, microphone, location, contacts, iCloud, App Groups, network servers.
No kernel extension, no change to SIP or system security settings, no private API, no edits to the
TCC database.

## Entitlements

- `Config/Clonewell.entitlements`: empty (Hardened Runtime is a build setting).
- `Config/ClonewellHelper.entitlements`: empty.

## The helper's XPC surface

One method, `perform(_ request: Data, withReply:)`, carrying a JSON `ServiceRequest`. The listener
sets `setCodeSigningRequirement` to `identifier "com.macloving.clonewell" and anchor apple generic and
certificate leaf[subject.OU] = "YOURTEAMID"`, so only the Clonewell app signed by Macloving's team can
connect. The app in turn requires the helper's identifier and team. Requests that take paths are
checked: browse and restore paths can't leave the copy or its archive (`..` is refused) and restores
never write into `/System`, `/usr`, `/bin`, `/sbin` or `/private/var/db`. Erasing for a startable copy
re-checks the target (external, not a disk image, not the startup disk, same UUID as chosen, the
typed name equal to the volume's name, no Time Machine backups on it) inside the helper.

## Root operations the helper runs

`tmutil localsnapshot`, `tmutil listlocalsnapshots`, `tmutil deletelocalsnapshots <date>` (only the
snapshot it made), `mount_apfs -s <snapshot> -o rdonly,nobrowse`, `umount`, `hdiutil attach/detach`
(disk image destinations), `diskutil info`, `diskutil verifyVolume` (read-only), and `asr restore
--erase` for the startable copy after the typed confirmation.
