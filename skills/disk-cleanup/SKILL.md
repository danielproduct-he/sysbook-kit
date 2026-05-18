---
name: disk-cleanup
description: macOS disk space recovery — inventory, prune caches/dev junk, archive apps/SDKs to external drive. Trigger when the user asks to "clean up space", "free disk", "make room", or shows a near-full disk.
title: "macOS disk cleanup (inventory, prune, archive to external)"
category: disk-cleanup
version: 1.0
author: "Sysbook Maintainer"
os: macos
tags: [macos, cleanup, disk-space, xcode, caches, archive, sudoers, ops-procedure]
scope: system
---

# macOS disk cleanup (inventory, prune, archive to external)

## Description
Recover disk space on macOS without losing user data. Covers: inventory of space hogs, cache-class deletions that auto-regenerate, archiving large apps to an external drive, relocating an SDK system-wide, and cleaning another user's account via a scoped sudoers entry.

## Prerequisites
- Administrator (sudo) access.
- An external drive (e.g. `/Volumes/LaCie`) if archiving apps or SDKs off the internal disk.
- For another-user cleanup: ability to edit `/etc/sudoers.d/`.

## Variables
```bash
EXTERNAL="/Volumes/LaCie"
ARCHIVE_DIR="$EXTERNAL/Applications-Archive"
SDK_DIR="$EXTERNAL/Development"
OTHER_USER="otheraccount"           # only if cleaning another local account
```

## Procedure Steps

### 1. Inventory
```bash
df -h /
du -sh ~/* 2>/dev/null | sort -h | tail -20
du -sh ~/Library/* 2>/dev/null | sort -h | tail -15
du -sh ~/Library/Application\ Support/* 2>/dev/null | sort -h | tail -15
du -sh ~/Library/Caches/* 2>/dev/null | sort -h | tail -15

# APFS local snapshots can hold deleted space until pressure-purged
tmutil listlocalsnapshots /
diskutil apfs listSnapshots /
```

### 2. Safe automatic deletions (regenerate on next use)
```bash
# Browser caches (close the browser first)
pgrep -l "Google Chrome|firefox"
rm -rf ~/Library/Caches/Google ~/Library/Caches/Firefox

# Build / dev tool caches
npm cache clean --force
pnpm store prune
rm -rf ~/Library/Caches/{go-build,CocoaPods,pip,pnpm,Homebrew,node-gyp,ms-playwright,ms-playwright-go}

# Apple system caches
rm -rf ~/Library/Caches/SiriTTS ~/Library/Caches/GeoServices

# Xcode (often biggest dev win)
rm -rf ~/Library/Developer/Xcode/DerivedData
rm -rf ~/Library/Developer/Xcode/iOS\ DeviceSupport
rm -rf ~/Library/Developer/CoreSimulator
# KEEP ~/Library/Developer/Xcode/Archives — release builds

# macOS wallpaper aerial videos
rm -rf ~/Library/Application\ Support/com.apple.wallpaper/aerials

# Claude Desktop (only if app closed)
rm -f  ~/Library/Application\ Support/Claude/state.vscdb.backup
rm -rf ~/Library/Application\ Support/Claude/vm_bundles
```

### 3. Items requiring explicit confirmation
Always ask before these — they cause re-login, data loss, or unexpected side-effects:
- `~/Library/Application Support/Notion/Partitions` — re-login, loses offline content
- `~/Library/Application Support/<app>/Partitions` (other Electron apps)
- `~/.Trash` — empty Trash
- `~/Library/Application Support/Cursor` — local chat/session state
- Uninstalled-app leftovers (digikam, GarageBand, Logic content) — verify the app is truly gone
- `node_modules` — list with last-modified date, propose only dirs ≥60 days dormant:
  ```bash
  find ~/Coding -name node_modules -type d -prune 2>/dev/null | while read d; do
    parent=$(dirname "$d")
    mtime=$(stat -f "%Sm" -t "%Y-%m-%d" "$parent")
    size=$(du -sh "$d" | cut -f1)
    echo "$mtime  $size  $parent"
  done | sort
  ```

### 4. Archive a large app to external drive
```bash
APP="Ableton Live 12 Suite"   # change this
mkdir -p "$ARCHIVE_DIR"

ditto -c -k --sequesterRsrc --keepParent \
  "/Applications/$APP.app" \
  "$ARCHIVE_DIR/$APP.zip"

unzip -tq "$ARCHIVE_DIR/$APP.zip" && echo "archive OK"
sudo rm -rf "/Applications/$APP.app"
```

Restore script (drop into the archive dir once):
```bash
cat >"$ARCHIVE_DIR/restore.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
ARCHIVE_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET_DIR="${2:-/Applications}"

if [ -n "${1:-}" ]; then
    ARCHIVE="$1"
else
    echo "Available archives in $ARCHIVE_DIR:"
    select f in "$ARCHIVE_DIR"/*.zip; do
        [ -n "$f" ] && ARCHIVE="$(basename "$f")" && break
    done
fi
ARCHIVE_PATH="$ARCHIVE_DIR/$ARCHIVE"
APP_NAME="${ARCHIVE%.zip}.app"
DEST="$TARGET_DIR/$APP_NAME"
[ -e "$DEST" ] && rm -rf "$DEST"
ditto -x -k "$ARCHIVE_PATH" "$TARGET_DIR"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
echo "Restored: $DEST"
EOF
chmod +x "$ARCHIVE_DIR/restore.sh"
```

### 5. Relocate an SDK to the external drive, system-wide
Example: Flutter. Works for any SDK that's a self-contained directory + `bin/`.

```bash
SDK_NAME="flutter"
SDK_SRC="/path/to/$SDK_NAME"

sudo mv "$SDK_SRC" "$SDK_DIR/$SDK_NAME"
sudo chown -R root:wheel "$SDK_DIR/$SDK_NAME"
sudo chmod -R a+rX        "$SDK_DIR/$SDK_NAME"
echo "$SDK_DIR/$SDK_NAME/bin" | sudo tee /etc/paths.d/$SDK_NAME
```

For tool caches that need to be writable by any user (e.g. `PUB_CACHE` for Dart):
```bash
CACHE_VAR="PUB_CACHE"
CACHE_DIR="$SDK_DIR/.pub-cache"

sudo mkdir -p "$CACHE_DIR"
sudo chmod 1777 "$CACHE_DIR"     # sticky like /tmp
echo "export $CACHE_VAR=\"$CACHE_DIR\"" | sudo tee -a /etc/zshenv
```

`/etc/zshenv` loads in **every** zsh session (login + non-login). `/etc/paths.d/` is read by `path_helper`. Both system-wide. Open a new terminal to pick them up.

### 6. Cleaning another user's account
Even with `sudo`, automation tools may refuse cross-account writes. Two approaches:

**A — User runs the one-liner themselves** (recommended for app data):
```bash
sudo rm -rf "/Users/$OTHER_USER/Library/Application Support/<app>/Partitions"
```

**B — Scoped NOPASSWD sudoers entry** (for read-only inventory + safe caches):
```bash
sudo tee /etc/sudoers.d/cleanup-scope <<EOF
$(whoami) ALL=(ALL) NOPASSWD: /usr/bin/du, /bin/ls, /bin/rm, /bin/cat
EOF
sudo chmod 440 /etc/sudoers.d/cleanup-scope
```
Then `sudo -n du …`, `sudo -n ls …`, `sudo -n rm -rf …` work without password.
Remove the file when finished:
```bash
sudo rm /etc/sudoers.d/cleanup-scope
```

### 7. Verify the result
```bash
df -h /
diskutil info / | grep -iE "purg|free|avail"
```

## Pitfalls
- **Cross-volume `mv`** is `cp+rm` — sockets/special files don't copy; warnings on stderr are usually harmless.
- **APFS snapshots** named `com.apple.os.update-*` purge under pressure. Don't force-delete them.
- **SQLite over USB**: never symlink an active SQLite DB (e.g. `state.vscdb`) to an external drive — disconnect = corruption. Snapshot-copy only.
- **Never touch** `~/.claude/projects/` — those are Claude Code session transcripts.
- **`du -sh` silently truncates** on permission-denied subdirs; for another user's home, run via `sudo`.
- **A broad `Bash(sudo:*)` permission rule** in an agent should always be paired with a narrow `sudoers.d` entry, so OS-level privilege is bounded even if the agent abstraction is permissive.
