+++
id = "decision:umbriel-packages-come-from-terra"
title = "The laptop image installs Umbriel and its portal from the Terra repository, enabled"
status = "proposed"
scope = ["homelab-platform:hosts/laptop/Containerfile"]
+++
## Context

Umbriel is not in Fedora, Flatpak, or a COPR that tracks releases usefully: Terra ships `umbriel-nightly` and `xdg-desktop-portal-umbriel-nightly` for F45, and the COPR rebuilds git snapshots every 15 minutes. The image's doctrine allows distribution packages plus documented exceptions.

## Decision

The Containerfile adds Terra's repository and installs both packages by name. The repository stays enabled; a nightly needs updates, and pinning individual RPM URLs from a moving bucket is not a stable artifact. Terra joins Brave Origin, NymVPN and Zellij as a documented exception, and the build keeps its manifest so a deployment records what it shipped.

## Consequences

- Updates arrive through the image's normal bootc refresh; no refresh job is added.
- A Terra outage or a broken nightly is discovered at image build or at the trial, and the previous deployment is the rollback.
- The portal is installed explicitly: it is not a dependency of the compositor.

## Alternatives considered

- Pin exact RPMs and disable the repository: nightly URLs are not stable artifacts.
- COPR `umbriel-git`: rebuilt every 15 minutes, less curated.
- Build from source: a C++23 toolchain and build dependencies in the image.
- Wait for a stable package: upstream has no tags or releases.
