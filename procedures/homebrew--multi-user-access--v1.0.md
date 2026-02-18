---
title: "Multi-user Homebrew (generic procedure)"
category: homebrew
version: 1.0
author: "Sysbook Maintainer"
os: macos
tags: [homebrew, macos, permissions, multi-user, ops-procedure]
scope: system
---

# Multi-user Homebrew (generic procedure)

## Description
Allow multiple local users to run `brew` (install/update) without permission errors and with predictable file ownership.

## Prerequisites
- Homebrew installed (typical path: `/opt/homebrew`).
- Administrator (sudo) access to run the initial commands.
- Users to grant access exist as local accounts.

## Variables
```bash
# current user (auto-detected)
CURRENT_USER="$(whoami)"

# space-separated list of additional users to grant access to (replace as needed)
OTHER_USERS="user_a user_b"

# group to create/use for Homebrew access
BREW_GROUP="brewusers"

# Homebrew prefix (adjust only if Homebrew is installed elsewhere)
HOMEBREW_PREFIX="/opt/homebrew"
```

## Procedure Steps

```bash
# 1. create group and add users
sudo dseditgroup -o create $BREW_GROUP 2>/dev/null || true
# add current user and additional users
sudo dseditgroup -o edit -a "$CURRENT_USER" -t user $BREW_GROUP
for u in $OTHER_USERS; do
  [ -z "$u" ] && continue
  sudo dseditgroup -o edit -a "$u" -t user $BREW_GROUP
done

# 2. set ownership and group permissions for Homebrew tree
# make CURRENT_USER owner and BREW_GROUP the group owner
sudo chown -R "$CURRENT_USER":"$BREW_GROUP" "$HOMEBREW_PREFIX"

# allow group write access
sudo chmod -R g+rw "$HOMEBREW_PREFIX"

# ensure directories inherit the group (setgid bit)
sudo find "$HOMEBREW_PREFIX" -type d -exec chmod g+s {} \;

# 3. repair Homebrew git state if there are repo issues
cd "$HOMEBREW_PREFIX" || exit 1
# show status (run as the brew owner)
sudo -u "$CURRENT_USER" git status --porcelain || true

# if there are unstaged changes you can stash or reset:
# sudo -u "$CURRENT_USER" git stash --include-untracked
# or (if you don't need local changes) reset hard to remote HEAD:
# sudo -u "$CURRENT_USER" git fetch --all && sudo -u "$CURRENT_USER" git reset --hard origin/HEAD

# 4. make sure Homebrew directories used for locks/caches are group-writable
sudo chmod -R g+rw "$HOMEBREW_PREFIX/var" || true
```

## Verification
Run these as each user (no `sudo`):

```bash
whoami                        # confirms user identity
id -Gn                        # shows groups (should include BREW_GROUP)
brew update
brew doctor
brew install --build-from-source wget   # small test install (replace package as desired)
```

Expected: commands complete without permission errors.

## Quick Revert
```bash
# remove users from group
for u in $OTHER_USERS; do sudo dseditgroup -o edit -d "$u" -t user $BREW_GROUP; done
sudo dseditgroup -o edit -d "$CURRENT_USER" -t user $BREW_GROUP
# optionally remove group
sudo dseditgroup -o delete $BREW_GROUP
```

## Notes / Best Practices
* Avoid using `sudo brew` — it creates root-owned files that break Homebrew for non-root users.
* If `sudo` was used earlier and files are root-owned, the chown step above fixes them (run once as admin).
* The setgid (`g+s`) on directories ensures new files inherit the group and remain writable by the group.
* Keep this template generic: set `CURRENT_USER` via `whoami`, list additional users in `OTHER_USERS`, and reuse for similar multi-user tooling problems.
* For automation, encode the variables at the top and run as an admin CI step that configures the machine once.

