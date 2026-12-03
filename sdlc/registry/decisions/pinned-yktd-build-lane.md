+++
id = "decision:pinned-yktd-build-lane"
title = "Build the detector from pinned source in the build lane"
status = "accepted"
feature = "feature:yubikey-touch-notifications"
scope = ["dotfiles:scripts/build-yubikey-touch-detector.sh", "dotfiles:mise.build.toml"]
evidence = [ { repo = "dotfiles", path = "scripts/build-yubikey-touch-detector.sh", sha = "5a35dca04cdc3f5e8ba74a5e11519f195e875608" }, { repo = "dotfiles", path = "mise.build.toml", sha = "bc8b4d58d01f9c695a994a62af724e7f8e60e123" } ]
+++
## Context

The host is bootc, so the detector cannot come from a package. Dotfiles already
builds cbonsai from pinned upstream source in the `MISE_ENV=build` lane.

## Decision

Fetch the 1.15.0 vendored tarball by sha256, verify it, apply a pinned patch,
and build with the build lane's Go pin. Install atomically to
`~/.local/bin/yubikey-touch-detector` behind a pedigree stamp, and make
`tasks.bootstrap` depend on the build task.

## Consequences

- Reproducible after one fetch; no binary in git.
- Bootstrap needs network; a version bump touches the source sha, the patch and
  its sha, and the Go pin.
- The binary lives in `~/.local/bin` beside the other built artifacts.

## Alternatives

- Commit the binary: no provenance.
- GitHub release CI: a second pipeline for one artifact.
- Distro package: bootc forbids layering it.
