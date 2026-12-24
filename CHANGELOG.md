# Changelog

## 1.0.1 — 2026-12-24

- Important fix: whole-disk copies left out folders named dev, net, Network, Volumes or cores. The next copy includes them, so it can be larger. Please update.
- An item whose name only changed its capitals is no longer dropped from the copy.
- Unplugging the disk stops the copy instead of writing to your Mac's own disk.
- The disks are checked again just before anything is written.
- Changing tasks and restoring with the helper now ask for an administrator.

## 1.0.0 — 2026-11-14

- First release of Clonewell.
- Copies only what changed: the first run copies everything.
- Checks before it writes.
- Verified with SHA-256.

## Unreleased (1.0.0)

- First version: a complete, verified copy of your Mac on another disk, kept up to date on a schedule.
- Shows what will be copied, replaced and removed before anything is written; old versions go to a dated archive.
- Checks the copy with checksums, browses it and its archives, and puts files back.
- Explains restoring a whole Mac with Migration Assistant; a startable copy is offered as an advanced extra.
