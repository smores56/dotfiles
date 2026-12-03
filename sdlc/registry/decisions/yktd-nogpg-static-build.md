+++
id = "decision:yktd-nogpg-static-build"
title = "Build yubikey-touch-detector static without gpgme"
status = "accepted"
feature = "feature:yubikey-touch-notifications"
scope = ["dotfiles:scripts/yubikey-touch-detector-nogpg.patch", "dotfiles:scripts/build-yubikey-touch-detector.sh"]
evidence = [ { repo = "dotfiles", path = "scripts/yubikey-touch-detector-nogpg.patch", sha = "0c69bd35a941a3b32645c42443c69b94b3f0494a" }, { repo = "dotfiles", path = "scripts/build-yubikey-touch-detector.sh", sha = "5a35dca04cdc3f5e8ba74a5e11519f195e875608" } ]
+++
## Context

Upstream's official 1.15.0 Linux binary links `libgpgme.so.11`; Fedora 45 ships
gpgme 2.0 (`libgpgme.so.45`), and bootc cannot layer a package.

## Decision

Build the pinned source with `CGO_ENABLED=0` after build-tagging out the
gpgme-backed GPG detector and removing its init. The binary is static and
depends on nothing beyond glibc.

## Consequences

- gpgme's soname stops mattering, on this Fedora and the next.
- GPG/OpenPGP touch detection and the gpg-agent SSH proxy are dropped. Neither
  can occur here: there is no `~/.gnupg`, and the agent is always local.
- U2F, HMAC, and the notifier are upstream code unchanged.

## Alternatives

- `compat-gpgme124` plus `LD_LIBRARY_PATH`: Fedora-45-only runtime hack.
- Vendored prebuilt binary: no reproducible provenance.
- Python detector: no HMAC/age coverage.
