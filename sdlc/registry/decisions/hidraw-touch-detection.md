+++
id = "decision:hidraw-touch-detection"
title = "Detect touch waits once at FIDO hidraw"
status = "accepted"
feature = "feature:yubikey-touch-notifications"
scope = ["dotfiles:desktop/.config/systemd/user/yubikey-touch-detector.service", "dotfiles:scripts/bootstrap-task.sh"]
+++
## Context

Four touch producers each block silently: local `pam_u2f` sudo, the lock screen,
`pam_rssh` on smortress through this laptop's forwarded agent, and age HMAC. A
per-consumer hook would miss the forwarded-agent case or duplicate four
integrations.

## Decision

One user daemon reads every FIDO `hidraw` device and watches for the CTAPHID
keepalive `UPNEEDED` and legacy `0x6985` replies, plus the HMAC
re-enumeration. It runs on the machine that owns the key, so no remote
component is needed: the forwarded agent signs locally.

## Consequences

- `pam_u2f`, sk-ssh through a local agent (including smortress sudo), and age
  HMAC all notify from one place.
- It depends on the `uaccess` ACL on the FIDO hidraw node.
- Notifications coalesce into one on/off state and do not name the requester.

## Alternatives

- Per-consumer hooks: `pam_u2f` `cue` is terminal-only, and an agent proxy
  misses local `pam_u2f`.
- A daemon on smortress: no key is attached there.
