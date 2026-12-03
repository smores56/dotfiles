+++
id = "decision:zellij-build-keeps-its-name-and-gains-a-patch-line"
title = "zellij-build stays a binary repo that carries a patch; no plugin workspace and no rename"
status = "accepted"
feature = "feature:zellij-ipc-control-plane"
evidence = [ { repo = "zellij-build", path = "README.md", sha = "6dca5c35b790b008f89eae905b4fda5493e3fe50" } ]
scope = ["zellij-build:README.md", "zellij-build:patches/", "zellij-build:.github/workflows/build.yml"]
+++
## Context

The handoff decided to rename `smores56/zellij-build` to `zellij-extras`, grow a
Cargo workspace, and publish WASM artefacts under
`plugins-v<ver>-zellij-<sha7>`. That decision rested entirely on shipping a
control-plane plugin. The plugin is dropped, so the rename would move the mise
backend, `global/mise.lock`, `lib/pins.env`, both Containerfiles, and the
laptop check script for no artefact.

The repo does still need to change: the switch fix is a patch to the pinned
tree, which its README currently disclaims ("nothing here is a patch").

## Decision

Keep the name and the single purpose — pinned Zellij builds for consumers — and
add a small `patches/` series the build workflow applies before compiling.
Release the patched output as `zellij-<sha7>-p<n>`, leaving `zellij-<sha7>`
pristine for the day upstream 0.47.0 ships and the repo is deleted. No Cargo
workspace, no plugin workflow, no plugin tags, no rename.

## Consequences

- Consumers move one tag and one checksum; the mise backend, lock file and
  Containerfile URLs stay as they are.
- The repo now owes a per-pin rebase of a small patch, and its README has to say
  so.
- The "delete once 0.47.0 ships" exit becomes: if upstream ships its own fix, the
  patched line disappears with it.

## Alternatives considered

- Rename to `zellij-extras` with a plugin workspace: sized for artefacts that
  are no longer built.
- Keep the patches in dotfiles and build locally on every host: moves a
  multi-target compile onto laptops and bootc images.
- No patch at all (transport only): leaves the ~1.0 s close+spawn fallback.
