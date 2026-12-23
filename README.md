<p align="center">
  <a href="https://macloving.app/apps/clonewell"><img src="docs/icon.png" width="128" height="128" alt="Clonewell app icon"></a>
</p>

<h1 align="center">Clonewell for Mac</h1>

<p align="center"><strong>Keeps a complete, verified copy of your Mac on another disk, up to date on a schedule and simple to restore.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/clonewell"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/clonewell">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

A full copy of your Mac's accounts, apps, settings and files on another disk, checked against the original and easy to put back.

<!-- screenshot: docs/screenshot-light.png and docs/screenshot-dark.png go here once they exist -->

## What it does

Clonewell copies a volume or a folder to another disk, a folder or a disk image. The first run copies everything. Later runs copy only what changed, on a schedule you choose, and files that were replaced or removed are kept in a dated archive on the destination.

Before anything is written, Clonewell checks the destination and shows what it will copy, replace and remove. After copying it reads both sides again and compares them, so you know the copy matches. When you need it back, restore a single file, a folder, or a whole Mac with Migration Assistant.

Use it to:

- A complete copy of your accounts, apps, settings and files on another disk
- Copies that stay current on their own, hourly, daily, weekly or when the disk is connected
- Proof that the copy matches the original, file by file
- Older versions of changed and deleted files kept in a dated archive
- Files or a whole Mac put back without guesswork

## Features

- **Copies only what changed:** The first run copies everything. After that, Clonewell copies new and changed files and updates permissions and other details on anything whose status changed.
- **Checks before it writes:** Each run checks the destination's format, free space, ownership setting and any other backup data on it, then lists what will be copied, replaced and removed. Problems that would spoil the copy stop the run.
- **Verified with SHA-256:** After copying, or whenever you ask, both sides are read again from the disk and compared. Any file that doesn't match is listed.
- **Keeps every detail:** Permissions, owners, extended attributes, locked and hidden flags, creation and modification dates, hard links, clones and sparse files are copied as they are. Caches, the Trash and files you mark to skip are left out.
- **Safety archive:** Files that a run replaces or removes move into a dated archive folder on the destination. Archives are removed oldest first when space is needed, or after 30, 90 or 365 days if you choose.
- **Schedules that catch up:** Run a task hourly, daily, weekly, whenever the destination is connected, or before the Mac goes to sleep on its own. A missed run happens at the next chance.
- **A frozen source:** With the helper installed, Clonewell copies from a read-only snapshot of the source, so files that change during the run don't leave the copy half updated.
- **Simple restore:** Browse the copy and its archives and put files back where they were, or into a folder you choose. Files already in place are kept and renamed. A step-by-step guide covers restoring a whole Mac with Migration Assistant.
- **Safe when interrupted:** Each file is written under a temporary name and swapped into place, so a cancelled run, a full disk or an unplugged cable leaves every item at its old or its new version. The next run finishes the job.
- **Startable copy, for advanced use:** Clonewell can also make a startable copy of the whole system on an erased external disk, after you type the disk's name to confirm. It is clearly labelled with its limits and is never the main backup.

## Install

1. [Download Clonewell](https://macloving.app/download/clonewell) from macloving.app.
2. Open the disk image and drag Clonewell to Applications.
3. Open it. Clonewell checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon
- A second disk, a folder on another disk, or a disk image to copy to. APFS or Mac OS Extended is needed to keep permissions and owners; exFAT and FAT can't hold them.
- Clonewell must be in the Applications folder to install its helper.

### Permissions

| Permission | Why |
| --- | --- |
| Background helper (Login Items) | Asked when you choose Install Helper in onboarding or Settings. An administrator approves it in System Settings. It lets Clonewell read every file, copy from a frozen snapshot and run copies while the app is closed. Optional: without it, Clonewell copies what your account can read while it's open. |
| Full Disk Access | Lets Clonewell copy Mail, Messages, Safari and other folders macOS protects. Onboarding and Settings show the status and open the right System Settings pane. |
| Notifications | Asked only if you turn on notifications for failed runs. |

## Privacy

- **Network:** Clonewell only goes online to check for app updates. Your files are copied between your own disks and never uploaded.
- **Your data:** Tasks and history stay on your Mac. There is no telemetry, and logs never contain file names, paths or contents.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### Can I start my Mac from the copy?

A Mac with Apple silicon can't start from an external disk if its internal storage has failed, so Clonewell's main copy is everything that is yours: accounts, apps, settings and files. You restore it with Migration Assistant after reinstalling macOS, or file by file. A startable copy is offered as a separate, clearly labelled option.

### What happens to files I delete or change?

When a run replaces or removes a file on the copy, the old version moves into a dated archive on the destination. You can restore from those archives until they are pruned to make space or reach the age limit you set.

### Do I need to install the helper?

No. Without it, Clonewell copies the files your account can read, while the app is open. With it, Clonewell can read every file, copy from a frozen snapshot and run on schedule when the app is closed.

### What if a copy is interrupted?

Nothing is left half written. Every item stays at its old or its new version, and the next run picks up where it stopped.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/Clonewell.git
cd Clonewell
open Clonewell.xcodeproj
```

Pick the **Clonewell** scheme, choose your own team under Signing & Capabilities, and press Run.

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) explains how the code is laid out and tested.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/Clonewell/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [BrowserPick](https://github.com/maclovingapp-org/BrowserPick): The right browser for every link.
- [Crossmount](https://github.com/maclovingapp-org/Crossmount): Read and write Windows and Linux disks on your Mac, right in Finder.
- [Edgehop](https://github.com/maclovingapp-org/Edgehop): Use one keyboard and mouse for your Mac and the PC beside it, moving the pointer across the shared screen edge.
- [Farscreen](https://github.com/maclovingapp-org/Farscreen): See and use your other Macs, Windows PCs and Linux computers from this Mac.

See [all apps](https://macloving.app/apps).

## License

Clonewell is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and Clonewell names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
