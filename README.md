# dotfiles

My setup for three machines, managed entirely by mise: tools, dotfiles,
desktop apps, and the bootstrap.

The human-interaction-only rule holds this repository together: it is the
human-interactive environment, and a script or a config here is something a
person runs or edits by hand, never something a machine depends on. Machine
configuration is `homelab-platform`, it never depends on a checkout here, and
[its conventions page](https://github.com/smores56/homelab-platform/blob/main/docs/conventions.md)
is the boundary between the two.

One exception: the hourly fetch job may run `mise dot apply --prune`
unattended after it fast-forwards the checkout. It cannot answer a prompt, so
it refuses rather than overwrites, and a failure shows in the prompt.

| Machine | What it is | Environments |
| --- | --- | --- |
| `smortress` | Fedora CoreOS server | `identity` |
| `smorespro` | Fedora bootc desktop (Umbriel + Noctalia) | `desktop,identity` |
| `smoreswork` | macOS work laptop | `desktop,work` |

## Set up a machine

You need `curl`, `git`, `tar` and `gzip`. On macOS, also install the Command
Line Tools and run `scripts/install-homebrew.sh` once.

On a personal Linux machine, one command does everything. It asks for sudo once
to create `/srv/git` when the machine layer has not: on `smortress` that path is
the `raw/git` dataset created and owned by the image, so no prompt appears and
the bootstrap never takes the tree over.

```sh
curl -fsSL https://bootstrap.sammohr.dev | sh
mise bootstrap --only user   # sets the login shell; asks for your password
```

The checkout is `/srv/git/github.com/smores56/dotfiles`. The only link into it is
`~/.config/mise`, which points at its `global/` directory, so the machine config
is mise's global config and every `mise` command works from any directory.

On the work Mac, clone this repository to `~/.local/state/dotfiles` and run
`~/.local/state/dotfiles/scripts/install-mise.sh`. Four things there are the operator's,
because they need a hand, a password or a token that no repository may hold:

- copy the SOPS identity from another machine or the offline kit to
  `~/.config/sops/fido2-identity.txt` (or `keys.age`) **before** the bootstrap.
  Without it `scripts/decrypt-secrets.sh` says `no usable SOPS identity`, writes no
  `~/.config/gh/token` and no `~/.ssh/id_smortress`, and the bootstrap still
  succeeds -- `gh` and `ssh smortress` would simply have nothing to use. An
  identity that cannot decrypt (the YubiKey unplugged or untouched) fails the
  bootstrap after its other steps, so "bootstrap needed" stays until a rerun
  decrypts
- `scripts/install-homebrew.sh` is the one step that asks for an admin password
  (it writes `/opt/homebrew`); everything else runs as the user
- the tailnet login is
  `tailscale --socket=$HOME/.local/state/tailscale/tailscaled.sock up`, a
  browser auth against the tailnet; the daemon must be up before any
  `ssh smortress`
- plug each YubiKey and fetch its resident sudo handle with
  `cd ~/.ssh && ssh-keygen -K`, rename `id_ed25519_sk*` to
  `id_smortress_sudo_<n>` (and its `.pub`), then re-run the bootstrap so the
  agent loads them; without them every `sudo` on smortress costs the account
  password

The environments are picked from the machine (see the table above); set
`DOTFILES_ENVS` to override them. `scripts/detect-envs.sh --save` records the set
twice, in the checkout's `global/` (the gitignored files the link exposes):
`miserc.local.toml` holds the environments, because mise loads `mise.<env>.toml`
only while `MISE_ENV` names it and a shell or shim never sees `-E`, and
`config.local.toml` holds the dotfile groups, `home`, `sdlc` and one per
environment that has a directory here. mise applies every declared group when
none is selected, so a bootstrap or `d` whose active environments do not match
that list deploys nothing and says to run `sh scripts/detect-envs.sh --save`.
`install-mise.sh` does it for you; to change the set later, delete
`~/.config/mise/miserc.local.toml` and run
`DOTFILES_ENVS=<set> sh scripts/detect-envs.sh --save`.

| If it fails with | Do this |
| --- | --- |
| `macOS keeps its clone under ~/.local/state` | run `~/.local/state/dotfiles/scripts/install-mise.sh` instead |
| `has no dotfile_groups` or `selects [...] but the environments need [...]` | run `sh scripts/detect-envs.sh --save` from the checkout, then re-run |
| `conflicting dotfile declarations` | run `sh scripts/detect-envs.sh --save` from the checkout, then re-run |
| `not a plain clone` | remove the old checkout and re-run |
| mise refusing to replace a file | sort out the conflict by hand, then re-run |

## Day to day

```sh
d                    # apply the dotfiles (mise dot apply --prune)
dc                   # jump to the checkout
td                   # edit the shared todo list in tuxedo
mise dot diff        # preview what an apply would change
gc owner/repo        # clone a repository under /srv/git
```

`d` is `mise dot apply --prune`: the dotfiles are global mise config, so it
works from any directory and never fetches or bootstraps, and a file deleted
from the checkout loses its link. The hourly fetch keeps the
checkout current and applies what it fast-forwards; `dotfiles apply failed` in
the right prompt means it refused (see `~/.local/state/dotfiles-apply.failed`),
and a manual `d` clears it. `bootstrap needed` means the pull changed what `d` cannot deliver (scripts, tools, secrets, units); run `mise bootstrap`, which clears it. `git pull` there to take new commits, then `d`.
`mise bootstrap` is a deliberate repair, for a machine that no longer matches
its checkout: secrets, user units, and git maintenance are repairs, not
pulls.

Personal repositories are plain clones under `/srv/git/<host>/<owner>/<repo>`,
with the default branch checked out there; task worktrees live inside the repo
at `.worktrees/<slug>`. The root is the machine's on a host that provisions it,
and otherwise this repository creates it once, owned by the invoking user:

```sh
git -C <repo> worktree add .worktrees/<slug> -b smores/<slug> origin/main
```

`r` jumps to a repository's clone root, `w` to one of its worktrees. Work
repositories on the Mac are plain clones in `~/Blitzy`.

## What each environment adds

Everything builds on the base; each environment only adds.

| Environment | Adds |
| --- | --- |
| base | fish, helix, zellij, yazi, lazygit, gh, `sdlc`, the shared env, global mise config |
| `identity` | personal git identity and `gc`, the tailnet `smortress` SSH route, the `r` picker and `gc` clone helper |
| `desktop` | Zellij terminal settings, fonts, clipboard and trash helpers, Flatpaks or casks, wallpapers |
| `work` | work env and git identity, work remotes over https, the userspace `tailscale`, Claude Code (rules, settings, skills, `ccstatusline`), macOS defaults and casks |

fish is the interactive shell. Login shells stay the system's own (bash on
Fedora, zsh on macOS) and only load `~/.config/shell/env.sh`, which fish
imports too.

Git commits as `Sam Mohr <sam@sammohr.dev>` on personal checkouts and
`<smohr@blitzy.com>` on work ones; the work Mac is work everywhere. Each
machine has one GitHub token, used by git over https through `gh`: on personal
machines it is `~/.config/gh/token`, exported as `GH_TOKEN`; on the work Mac it
is set by hand with `gh auth login` and never comes from the cipher.

## Secrets

Secrets shared across machines live encrypted in `secrets/dotfiles.json`. Edit
them with `sops secrets/dotfiles.json` and commit; the next bootstrap decrypts
them into mode-600 files that only their one consumer reads.

| Key | What it is | Lands in |
| --- | --- | --- |
| `NEURALWATT_API_KEY`, `TINYFISH_API_KEY` | from Bitwarden | `~/.config/maki/.env`, read by Maki itself |
| `GITHUB_PERSONAL_PAT` | fine-grained: Contents read/write on my repos, Issues read/write on `smores56/sdlc` | `~/.config/gh/token` on personal machines |
| `SMORTRESS_SSH_KEY` | one ed25519 private key for `ssh smortress`; revoking a laptop is a tailnet change, rotating the key one sops edit | `~/.ssh/id_smortress`, mode 600 |
| `ZELLIJ_WEB_TOKEN` | the smortress web terminal's login token (`zellij web --create-token`); it never expires, so this file is the one credential a machine keeps | `~/.config/zellij/web-token`, mode 600, read by `zellij-remote` |

`ZELLIJ_WEB_TOKEN` is optional: a cipher without it leaves no token file and
`zellij-remote` says so, rather than failing a bootstrap for a machine that
never attaches to the terminal.

`NEURALWATT_API_KEY`, `TINYFISH_API_KEY` and `SMORTRESS_SSH_KEY` are required:
a cipher without one of them fails the run and leaves the files alone.

Decrypting uses any enrolled YubiKey (`~/.config/sops/fido2-identity.txt`): sops
asks the identity command for each stanza's recipient, so one matching key costs
one touch and no PIN. With no key attached the passphrase-protected admin key
(`~/.config/sops/keys.age`) is offered instead. Neither file is ever committed.

A touch is a bearer grant: with a token attached, the handle file is enough to
derive that key for as long as the attacker keeps it. Keep the tokens with you
and treat the handle file as sensitive metadata. It holds one block per key, a
`# public key: age1…` comment followed by its `AGE-PLUGIN-FIDO2-HMAC-1…` line.

`SOPS_CONFIG` points at `~/.config/sops/sops.yaml`, the one canonical reader set
(admin, the shared machine key, and the three YubiKeys). A repository needs no
`.sops.yaml` of its own; a copy there is only a fallback for a shell that does
not source the dotfiles env. `mise run check:sops` checks every tracked
ciphertext in the known checkouts against that file.

## Rebuild a machine

**Before wiping a disk**, back up the FIDO2 credential handles; they can't be
recovered afterwards. Copy them, `~/.ssh` and `~/.config/sops` somewhere
off the machine:

```sh
cp -a ~/.ssh ~/.config/sops /media/<usb>/
```

The credential-handle backup itself is the sequence in homelab-platform's
`docs/recovery-kit.md`; it needs the YubiKey that created the handle.

Then install the OS ([the laptop image switch
runbook](https://github.com/smores56/homelab-platform/blob/main/hosts/laptop/switch.md)
for the desktop), restore those two directories, and run the setup above.

On a new machine or after a YubiKey reset, add that key's block and re-encrypt.
Answer no to "require a PIN for decryption" and yes to "separate identity"; a
PIN-requiring credential prompts on every unwrap and shares the retry counter
with the login stack.

```sh
age-plugin-fido2-hmac -g >> ~/.config/sops/fido2-identity.txt
chmod 600 ~/.config/sops/fido2-identity.txt
grep '^# public key:' ~/.config/sops/fido2-identity.txt   # the recipients
# Put the new recipient in ~/.config/sops/sops.yaml in place of the reset key's
# &yk anchor; every repo picks it up through SOPS_CONFIG.
sops updatekeys secrets/dotfiles.json
```

With every key unplugged, this asks for the passphrase exactly once; with one
key attached, it asks for one touch and no PIN:

```sh
sops -d secrets/dotfiles.json >/dev/null && echo admin-ok
sops -d secrets/dotfiles.json >/dev/null && echo yubikey-ok   # touch the one key
```

A few things are set once per host, outside the repository:

- every Linux host: `sudo tailscale up`, with MagicDNS and HTTPS certificates on
- smorespro: `sudo tailscale set --operator=$USER` so the bar's Tailnet widget
  can manage the tailnet; the image also re-applies this at boot
- smortress: `sudo tailscale serve --bg --set-path /wallpapers /srv/wallpapers`
- smorespro: `noctalia msg color-scheme-set community "Rose Pine Moon"`, since
  Noctalia's GUI state overrides its config file
- the work Mac: no admin, so `tailscaled` is an unprivileged, userspace daemon
  from `~/Library/LaunchAgents/dev.sammohr.tailscaled.plist` (the bootstrap
  loads it), and the one login is
  `tailscale --socket=$HOME/.local/state/tailscale/tailscaled.sock up`
- `tailscale` and `tailscaled` are mise tools in `mise.work.toml`, and a mise
  shim resolves a version only from a cwd inside this checkout, which launchd
  (`/`) and ssh's ProxyCommand never have. The bootstrap therefore writes
  `~/.local/bin/tailscale` and `~/.local/bin/tailscaled`, each a wrapper that
  execs the binary `MISE_ENV=work mise which` resolved; the plist and the work
  `ProxyCommand` both exec those
- the work Mac runs an OpenSSH agent the same way:
  `~/Library/LaunchAgents/dev.sammohr.ssh-agent.plist` binds
  `~/.local/state/ssh/agent.sock`, the bootstrap loads it and adds every
  `~/.ssh/id_smortress_sudo*` handle — enrolment mints one per YubiKey
  (`_1`, `_2`, `_3`), and the agent must hold each, or a spare key's tap falls
  through to the password — and both shells export `SSH_AUTH_SOCK` to that
  socket. `ssh smortress` then forwards it, and `pam_rssh` signs the sudo tap
  through it. Both agents load the handles themselves at start-up — the Linux
  unit with `ExecStartPost`, the Mac's plist by exec'ing
  `scripts/ssh-agent-serve.sh` — so a reboot needs nothing. `ssh-add
  ~/.ssh/id_smortress_sudo_[0-9]*` is only for a host that has not bootstrapped
  since a handle was minted (the `_*` glob would also match the `.pub` halves
  and warn on each); loading asks for no touch, and the touch happens at the
  next `sudo`
- smortress authorizes root only for the keys pinned in homelab-platform's
  `hosts/server/rootfs/etc/ssh/sudo_authorized_keys`, and the bootstrap's
  `scripts/check-sudo-pins.sh` compares them with this machine's handles and
  with what its agent holds. A handle the image does not pin authenticates
  nothing, and a pin no handle answers leaves a retired key authorized, so
  drift is a bootstrap line naming the key: fetch a resident handle with
  `ssh-keygen -K` and rename it `id_smortress_sudo_<n>`, or pin or retire it in
  that file (fetch that checkout first). The work Mac has no homelab-platform
  checkout, so it says it cannot check and continues

## Maintenance

Tools are pinned and locked in `global/`; an unlocked tool won't install. Bump
one at a time, then relock:

```sh
mise lock --global --platform linux-x64,linux-arm64,macos-arm64
```

The work-only tools (the Go toolchain that builds `tailscale`, and `tailscale`
itself) are pinned in `mise.work.toml` and lock at the repository root, on the
Mac's platform alone:

```sh
MISE_ENV=work mise lock --platform macos-arm64
```

The `go:` backend builds from source, so its lock entries carry the version and
no checksum; the toolchain it builds with is the tool that does.

Maki installs the latest release from `tontinton/maki` into `~/.local/bin`; re-run
`scripts/install-maki.sh` to update it.

Run the gate with `mise run check` (every suite in parallel); `mise run check:changed`
narrows it to the suites the changed paths select, and `mise run test <suite>` runs one.

### Background git maintenance

Every checkout under a machine's repos root joins `git maintenance` when it is
cloned, through `~/.config/git/template/hooks/post-checkout`. A personal root is
`/srv/git` at three levels (`<host>/<owner>/<repo>`); the work Mac's is
`~/Blitzy` at one, and both come from the lane's `repos_root`/`repos_depth`.

`git maintenance` keeps the object store current, but its prefetch task writes
only `refs/prefetch/`, so no remote-tracking branch ever moves. That is why the
prefetch task is off (`maintenance.prefetch.enabled=false` in
`~/.config/git/local.inc`) and `~/.local/bin/git-fetch-all` runs hourly instead:
`git-fetch.timer` on Linux, `dev.sammohr.git-fetch` on the Mac. It fetches every
registered remote and prunes branches deleted upstream, then fast-forwards a
clean checkout sitting on its upstream — a dirty tree, a local commit or a merge
in progress is left alone. When it moved the dotfiles checkout it runs
`mise dot apply --prune` with no stdin, every askpass pointed at `false` and a
five-minute limit; a refusal or a timeout writes the marker the prompt shows.
A failed run is a failed unit or a line in
`~/Library/Logs/git-fetch.log`; a dead registration is skipped.
