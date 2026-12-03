+++
id = "decision:umbriel-session-config-stays-in-the-sysext"
title = "The fallback Umbriel config and greetd session stay in the runtime extension behind /etc symlinks"
status = "proposed"
scope = ["homelab-platform:hosts/laptop/sysext/", "homelab-platform:hosts/laptop/rootfs/etc/"]
+++
## Context

The image ships `/etc/niri/config.kdl` and `/etc/greetd/config.toml` as symlinks to the signed sysext, so the session contract change needs no image rebuild. The new compositor's paths differ but the ownership question is the same.

## Decision

The sysext ships `/usr/share/umbriel/config.toml` and `/usr/share/greetd/config.toml`; the image ships `/etc/umbriel/config.toml` and `/etc/greetd/config.toml` as symlinks to them. The user config in dotfiles wins through XDG lookup, exactly as it does now. The payload rows, the boundary check and the baseline DDI follow the renamed path.

## Consequences

- Config and session-command edits are a sysext release, not an image release.
- A first boot with no network still has a working fallback session.
- The payload's new basename (`config.toml`) collides with greetd's; the boundary check only compares against Containerfile instruction lines, which must never name it.

## Alternatives considered

- Ship the fallback in the image: makes every keybind tweak an image rebuild.
- One config for both image and user: the image cannot know the user's checkout or chords.
