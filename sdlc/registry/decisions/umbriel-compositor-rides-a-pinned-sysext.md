+++
id = "decision:umbriel-compositor-rides-a-pinned-sysext"
title = "The Umbriel compositor and its library stack ship in a pinned per-image session sysext, and the image keeps a startable fallback session"
status = "proposed"
scope = [
  "homelab-platform:hosts/laptop/sysext/",
  "homelab-platform:hosts/laptop/Containerfile",
  "homelab-platform:hosts/laptop/rootfs/etc/greetd/",
  "homelab-platform:lib/sysext/",
  "homelab-platform:scripts/sysext-update.sh",
]
+++
## Context

The image installs `umbriel-nightly` and `xdg-desktop-portal-umbriel-nightly`
from Terra (`decision:umbriel-packages-come-from-terra`), and greetd autologins
`start-umbriel` (`decision:umbriel-replaces-niri-as-the-single-session`). A
compositor update is therefore a bootc image change: build, publish, stage, and a
reboot. The runtime extension already carries the session config
(`decision:umbriel-session-config-stays-in-the-sysext`) and has an updater that
fetches, verifies, merges and applies a DDI without a reboot
(`scripts/sysext-update.sh`, `smorespro-sysext-update.timer`), so the open
question is whether the compositor binary, its libraries and its portal may ride
that same plane.

systemd's semantics bound the answer (Daniel Cosenza, "systemd-sysext and
confext: Reversible Runtime Extensions for Immutable Linux", 2026-10-13):

- an extension merges additively under `/usr` and `/opt`; overriding a base file
  is discouraged because the package database then describes a different file
  than the one running;
- there is no dependency resolver: the extension carries what it needs except
  libraries intentionally supplied by the exact base image;
- `systemd-sysext refresh` unmounts the old overlay before the new one appears,
  and boot activation has no per-image enable state;
- extension files are read-only, and mutability modes are not a data-retention
  story.

Today the laptop payload is config-only: two rows, both repository sources. A
compositor payload is a different kind of row -- a `/usr` tree extracted from
pinned RPMs (binary, libraries, portal, `start-umbriel`, portal config) and made
reproducible by recording the NEVRAs and digests that produced it.

## Decision

1. The image stops installing `umbriel-nightly` and
   `xdg-desktop-portal-umbriel-nightly`. The Terra repository stays enabled, but
   the sysext build resolves and pins exact RPMs by NEVRA and sha256, so a
   published DDI names the versions it carries.
2. `lib/sysext/` gains a payload kind that stages an extracted RPM tree beside
   the repository-source rows. `hosts/laptop/sysext/payload.tsv` names the
   session payload; SELinux labels come from the target tree's own
   `file_contexts` via `lib/sysext/label.sh`, as for every other row.
3. `extension-release.laptop` carries `ID`, `VERSION_ID` and `ARCHITECTURE` so
   the merge refuses a DDI built for another base or architecture. It is built
   per image and rebuilt whenever the base changes a library the compositor
   links.
4. The image keeps a startable fallback session without the extension: an
   image-owned greetd config and `start-session` wrapper exec `start-umbriel`
   when the merged tree provides it and otherwise start the text login
   (`agreety`/a VT shell). greetd never depends on the extension to log in.
5. The image's baseline DDI already carries this host's payload; it now carries
   the pinned compositor too, so a first boot with no network still has a
   session. The runtime DDI replaces it on the timer's first night.
6. `smorespro-sysext-update` applies the session DDI through the existing fetch,
   sha256, verity, `refresh`, `daemon-reload` and start passes. When the merge
   replaced the image, its apply hook restarts greetd/session; a live compositor
   is never upgraded underneath itself.
7. `lib/sysext/check-boundary.sh` stays the guard: the image must not also
   install a row the extension ships, so there is exactly one copy of the
   compositor on the host.

## Consequences

- A compositor update becomes: publish the session DDI, the timer merges it, the
  session restarts. No image build and no machine reboot.
- A base change that moves a shared library, systemd itself, or the kernel is
  still a bootc deployment and a reboot; `extension-release` makes a mismatched
  DDI refuse the merge instead of running against the wrong libraries.
- Running applications in the session end when the session restarts; the refresh
  window itself temporarily removes the compositor's files.
- The image grows by the baseline DDI's compositor payload, which is the price
  of a first boot that works without the network.
- Rollback is now two-tier: the previous DDI (`.prev`, one generation deep) for
  the compositor, the previous bootc deployment for the base.
- The DDI is pinned, not floating: a nightly upstream must be resolved to an
  exact NEVRA at release time, and an unbuilt base change leaves the pin stale
  until it is republished.

## Rollback story

- **A bad DDI that still merges.** The timer kept the previous image as
  `laptop.sysext.raw.prev`. Roll back with
  `cp -a /var/lib/extensions/laptop.sysext.raw.prev /var/lib/extensions/laptop.sysext.raw`
  and `systemd-sysext refresh --image-policy=root=verity+signed`, then restart
  greetd (or the session). No bootc action.
- **A DDI that fails verification or merge at boot.** The extension is not
  merged; the image's fallback session starts, so the operator logs in on a VT,
  installs the previous file, refreshes, and restarts the session.
- **A compositor that crashes its session.** greetd's wrapper falls back to the
  text login after the session exits; the operator rolls the DDI back from
  there. The machine never needs a reboot to recover.
- **A base/library change that breaks the pin.** That is a bootc deployment and
  its rollback is the previous deployment (`bootc rollback`), not the DDI.

## Alternatives considered

- Keep the packages in the image (status quo): every compositor update is an
  image, a staged deployment and a reboot.
- Ship the compositor as a Flatpak: a compositor cannot be one.
- Use a portable service: it manages a daemon with a sandbox profile, not a
  login session.
- Let the DDI override image files: `check-boundary.sh` refuses it, and the
  article names the untracked version split it creates.
- Keep a second bootc deployment for the compositor: still a reboot, plus a
  second copy of the session.
