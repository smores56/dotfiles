+++
id = "feature:yubikey-touch-notifications"
title = "Desktop notifications when a YubiKey touch is requested"
status = "in-progress"
repos = ["dotfiles"]
+++
## Problem

Local and SSH touch requests block silently until the key is touched.

## Design

See smores56/sdlc#1247 for the approved design and plan. Decisions:
`decision:hidraw-touch-detection`, `decision:yktd-nogpg-static-build`,
`decision:pinned-yktd-build-lane`.
