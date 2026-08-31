---
title: "Block a hostname/IP in and out, all ports and protocols (macOS)"
category: network
version: 1.0
author: "Sysbook Maintainer"
os: macos
tags: [network, macos, pf, firewall, hosts, dns, block, ops-procedure]
scope: system
---

# Block a hostname/IP in and out, all ports and protocols (macOS)

## Description
Prevent the local machine from communicating with a given hostname or IP, in **both** directions, on **all** ports and **all** protocols (TCP, UDP, ICMP, QUIC…). Ships as `scripts/blockhost.sh` (`block` / `unblock` / `status`).

A firewall filters on **IP**, DNS maps **name → IP**, and those IPs can change or be shared. So a single "block this name" switch is never bulletproof. This procedure combines two complementary layers:

- **`/etc/hosts`** — nulls the name resolution (`0.0.0.0` / `::`). Kills the name for anything using the system resolver. Applies to hostnames only.
- **`pf`** — packet filter on the resolved IPs, in and out. Rules carry no `proto` and no `port`, so they match **every** IP protocol and port. This is the layer that actually blocks IPs (and the only useful layer for a raw IP/CIDR).

The script also runs `pfctl -k` on each blocked IP to purge **already-established** connections; without it `pf` keeps existing state entries alive and only blocks new traffic.

## Prerequisites
- macOS.
- Administrator (sudo) access — `block`/`unblock` edit `/etc/pf.conf` + `/etc/hosts` and reload `pf`.
- Built-in `pf` (present on all macOS). No third-party tool required.

## Variables
```bash
# Arguments passed to the script. Mix hostnames, IPv4/IPv6 and CIDR freely.
#   hostname   -> added to /etc/hosts (kills resolution) AND to the pf table
#   IP / CIDR  -> added to the pf table only (hosts only understands names)
TARGETS="homeexchange.mdm.getprimo.com 1.2.3.4 10.0.0.0/24"
```

## Procedure Steps

```bash
# 1. install the utility on PATH (once)
sudo install -m 755 scripts/blockhost.sh /usr/local/bin/blockhost

# 2. block one or more targets (re-run any time to refresh IPs after a DNS change)
sudo blockhost block homeexchange.mdm.getprimo.com
# mixed example:
# sudo blockhost block homeexchange.mdm.getprimo.com 1.2.3.4 10.0.0.0/24

# 3. see the state — targets are numbered (index) here
sudo blockhost status   # (status also works without sudo, read-only)

# 4. see what is really happening for a given target (by index from `status`)
sudo blockhost inspect 1

# 5. remove everything this tool added
sudo blockhost unblock
```

The `pf` rules loaded into the `blockhost` anchor are, deliberately, unqualified so they match all protocols and ports in both directions. `log` mirrors every dropped packet to `pflog0` so `inspect` can show blocked attempts live:

```
block drop log quick from any to <blockhost>
block drop log quick from <blockhost> to any
```

`inspect <N>` resolves target #N (index shown by `status`) and prints its current IPs, whether they are in the `pf` table, cumulative blocked-packet counters, open sockets to those IPs (`lsof`), then tails blocked attempts in real time from `pflog0` (`tcpdump`). Note: logging requires the `log` rules, so after upgrading re-run `block` once to reload them.

## Verification

```bash
# Rules + resolved IPs + pf status
sudo blockhost status

# A NEW connection to a blocked IP must fail/timeout (not connect):
nc -G 3 -vz <BLOCKED_IP> 443 ; echo "exit=$?"     # expect non-zero / timeout

# Non-TCP is covered too — ICMP must be 100% loss (only conclusive if the host
# normally answers ping; the absence of `proto` in the rule is the formal proof):
ping -c 3 -t 3 <BLOCKED_IP> ; echo "exit=$?"

# Already-established sockets are network-dead after `block`, but the kernel keeps
# them ESTABLISHED until TCP timeout. To confirm they are gone, restart the process
# holding them, then check it cannot re-establish:
lsof -nP -iTCP -sTCP:ESTABLISHED | grep -Ei '<process-name>' || echo "no established connection"
```

Expected: rules present with the 3-column table populated, new connections refused, and no re-established sockets to the blocked IPs.

## Quick Revert
```bash
sudo blockhost unblock          # strips /etc/hosts markers + pf anchor, reloads pf, flushes DNS
# (optional) remove the installed binary:
sudo rm -f /usr/local/bin/blockhost
```

## Notes / Best Practices
* **hostname vs IP.** A hostname goes to both layers; a raw IP/CIDR goes to `pf` only (`/etc/hosts` maps names, not IPs). The script auto-detects which is which.
* **Subdomains do not inherit.** Blocking `sub.example.com` does **not** block `example.com` by name (`/etc/hosts` is exact-match, no wildcard). But `pf` blocks the **resolved IPs** — if the subdomain and parent share an IP (CDN, shared/wildcard hosting) the parent is blocked too as collateral. Check first: compare `dig +short sub.example.com` vs `dig +short example.com`.
* **pf resolves hostnames at load time only.** If the target's IPs change, re-run `blockhost block …` to re-resolve.
* **Established connections.** `block` purges existing `pf` state (`pfctl -k`), but a socket opened *before* `pf` was enabled has no state to kill and simply hangs until TCP timeout; restart the owning process to drop it immediately.
* **All protocols/ports.** The rules omit `proto` and `port` on purpose — TCP, UDP, ICMP and QUIC (UDP/443) are all covered, both directions.
* **Inspecting.** `inspect <N>` is the observability path: the `log` keyword feeds `pflog0`, and `tcpdump -i pflog0 host <ip>` shows exactly which process/port is being blocked, live. The cumulative table counters (`pfctl -T show -v`) show how much has been dropped so far.
* **Complementary tooling.** For outbound blocking that follows DNS changes continuously and filters per-process, an application-layer firewall (LuLu, Little Snitch) is a better fit than static `pf` rules.
* Do not commit real internal hostnames/IPs you want kept private; the examples here are placeholders.
