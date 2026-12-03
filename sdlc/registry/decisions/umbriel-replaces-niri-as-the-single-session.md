+++
id = "decision:umbriel-replaces-niri-as-the-single-session"
title = "Umbriel replaces niri as the laptop's only session; niri is removed from the image"
status = "proposed"
scope = ["homelab-platform:hosts/laptop/", "dotfiles:desktop/.config/umbriel/"]
+++
## Context

The image advertises niri in `wayland-sessions`, greetd autologins `niri-session`, and `xwayland-satellite` exists only for niri's XWayland integration. Keeping both compositors doubles the fallback config and the check assertions.

## Decision

The image removes `niri` and `xwayland-satellite`, and greetd runs `start-umbriel` in both sessions. Umbriel starts Xwayland on demand, so `xorg-x11-server-Xwayland` is installed explicitly instead of relying on the satellite's dependency. Rollback is the previous bootc deployment, not a second session.

## Consequences

- One config, one set of checks, one session contract.
- The previous deployment is the only fallback; there is no per-login compositor choice.
- `xorg-x11-server-Xwayland` must be asserted in the build, because nothing else pulls it.

## Alternatives considered

- Keep niri as a second session: extra config and test surface for a compositor being replaced.
- Keep `xwayland-satellite` for both: Umbriel manages Xwayland itself; two owners would race.
