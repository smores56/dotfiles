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
| `smortress` | Fedora CoreOS server | `personal` |
| `smorespro` | Fedora bootc desktop (Umbriel + Noctalia) | `linux,personal` |
| `smoreswork` | macOS work laptop | `macos,work` |

## Set up a machine

You need `curl`, `git`, `tar` and `gzip`. On macOS, also install the Command
Line Tools and run `scripts/install-homebrew.sh` once.

On a personal Linux machine, one command does everything. It clones into
`~/Repos`. A machine that mounts its own datasets at `/srv/git` and
`/srv/files` (`smortress`'s `raw/git` and `raw/files`) gets `~/Repos` and
`~/Sync` as links to them instead, and the bootstrap never takes those trees
over. On macOS `~/Sync` links to Google Drive's folder under
`~/Library/CloudStorage`, and is absent when there is not exactly one.

```sh
curl -fsSL https://bootstrap.sammohr.dev | sh
mise bootstrap --only user   # sets the login shell; asks for your password
```

The checkout is `~/Repos/github.com/smores56/dotfiles`. The only link into it is
`~/.config/mise`, which points at its `global/` directory, so the machine config
is mise's global config and every `mise` command works from any directory.

On the work Mac, clone this repository to `~/Repos/github.com/smores56/dotfiles`
and run its `scripts/install-mise.sh`. `scripts/install-homebrew.sh`
is the one step that asks for an admin password (it writes `/opt/homebrew`);
everything else runs as the user. The work Mac installs none of the personal
credentials in `secrets/dotfiles.json` and has no SOPS identity, tailnet route
or YubiKey enrolment.

The environments are picked from the machine (see the table above); set
`DOTFILES_ENVS` to override them. `scripts/detect-envs.sh --save` records the set
twice, in the checkout's `global/` (the gitignored files the link exposes):
`miserc.local.toml` holds the environments, because mise loads `mise.<env>.toml`
only while `MISE_ENV` names it and a shell or shim never sees `-E`, and
`config.local.toml` holds the dotfile groups, `common` and one per
environment that has a directory here. mise applies every declared group when
none is selected, so a bootstrap or `d` whose active environments do not match
that list deploys nothing and says to run `sh scripts/detect-envs.sh --save`.
`install-mise.sh` does it for you; to change the set later, delete
`~/.config/mise/miserc.local.toml` and run
`DOTFILES_ENVS=<set> sh scripts/detect-envs.sh --save`.

| If it fails with | Do this |
| --- | --- |
| `on macOS, clone to ~/Repos/...` | run `~/Repos/github.com/smores56/dotfiles/scripts/install-mise.sh` instead |
| `unknown environment identity` (or `desktop`) | delete `~/.config/mise/miserc.local.toml`, run `sh scripts/detect-envs.sh --save`, then re-run |
| `has no dotfile_groups` or `selects [...] but the environments need [...]` | run `sh scripts/detect-envs.sh --save` from the checkout, then re-run |
| `conflicting dotfile declarations` | run `sh scripts/detect-envs.sh --save` from the checkout, then re-run |
| `not a plain clone` | remove the old checkout and re-run |
| mise refusing to replace a file | sort out the conflict by hand, then re-run |

## Day to day

```sh
d                    # converge the machine (mise bootstrap --prune-dotfiles --yes)
dc                   # jump to the checkout
td                   # edit the shared todo list in tuxedo (personal)
mise dot diff        # preview what an apply would change
gc owner/repo        # clone a repository under ~/Repos (personal)
```

`d` is `mise bootstrap --prune-dotfiles --yes`: bootstrap applies the dotfiles
with their pre and post hooks, so it also clears the failed-apply marker and
`bootstrap needed`, links the sdlc skills, and prunes links to files the
checkout no longer has. It never fetches the checkout, so `git pull` there
first. The hourly fetch still keeps the checkout current and applies what it
fast-forwards; `dotfiles apply failed` in the right prompt means it refused
(see `~/.local/state/dotfiles-apply.failed`), and `d` clears it.
The same command is the repair path: bootstrap also applies secrets, user
units, tools, repositories and the login shell, so a machine that drifted from
its checkout converges in one run.

Personal repositories are plain clones under `~/Repos/<host>/<owner>/<repo>`,
with the default branch checked out there; task worktrees live inside the repo
at `.worktrees/<slug>`. The root is the machine's on a host that provisions it,
and otherwise this repository creates it once, owned by the invoking user:

```sh
git -C <repo> worktree add .worktrees/<slug> -b smores/<slug> origin/main
```

`r` jumps to a repository's clone root, `w` to one of its worktrees. Work
repositories on the Mac are plain clones in `~/Blitzy`.

## What each environment adds

Everything builds on `common`; each environment only adds. Each one is a
directory of the same name, and no two machines' private groups overlap: work
and personal share only `common`.

| Environment | Machines | Adds |
| --- | --- | --- |
| `common` | all | fish, helix, mitos, zellij, yazi, lazygit, gh, maki, `sdlc`, the shared env, global mise config, the terminal fonts (deployed only with a desktop profile) |
| `personal` | smortress, smorespro | personal git identity, the tailnet `smortress` route, and the `r`/`gc`/`td`/`sm`/`sn` helpers |
| `linux` | smorespro | clipboard and trash helpers, Flatpaks, wallpapers, the Rosé Pine Moon GTK/KDE theme and the flatpak file manager with its Sushi preview |
| `macos` | smoreswork | AeroSpace, the screenshot helper, Zellij.app, macOS defaults, the zsh login shell and the non-work casks |
| `work` | smoreswork | work env and git identity, work remotes over https, Claude Code (rules, settings, skills, `ccstatusline`), Docker Desktop; no personal secrets |

A machine that saved its environments before these names (`identity`,
`desktop`) stops at the pre-dotfiles check with `unknown environment`; delete
`~/.config/mise/miserc.local.toml` and run `sh scripts/detect-envs.sh --save`.

fish is the interactive shell. Login shells stay the system's own (bash on
Fedora, zsh on macOS) and only load `~/.config/shell/env.sh`, which fish
imports too.

Git commits as `Sam Mohr <sam@sammohr.dev>` on personal checkouts and
`<smohr@blitzy.com>` on work ones; the work Mac is work everywhere except its
personal clones under `~/Repos`, which push with a hand-placed
`~/.config/gh/personal-pat`. Each
machine has one GitHub token, used by git over https through `gh`: on personal
machines it is `~/.config/gh/token`, exported as `GH_TOKEN`; on the work Mac it
is set by hand with `gh auth login` and never comes from the cipher.

## Secrets

Secrets shared across machines live encrypted in `secrets/dotfiles.json`. Edit
them with `sops secrets/dotfiles.json` and commit; the next bootstrap decrypts
them into mode-600 files that only their one consumer reads.

| Key | What it is | Lands in |
| --- | --- | --- |
| `NEURALWATT_API_KEY` | from 1Password | `~/.local/state/maki/auth/neuralwatt.json`, the same file `maki auth login neuralwatt` writes, and `~/.config/opencode/.env` |
| `TINYFISH_API_KEY` | from 1Password | `~/.config/maki/.env`, read by maki at startup, and `~/.config/opencode/.env` |
| `GITHUB_PERSONAL_PAT` | fine-grained: Contents read/write on my repos, Issues read/write on `smores56/ai-sdlc-state` | `~/.config/gh/token` on personal machines |
| `SMORTRESS_SSH_KEY` | one ECDSA P-384 private key for `ssh smortress` (the interim type until the fleet's sshd parses the ML-DSA hybrid); revoking a laptop is a tailnet change, rotating the key one sops edit | `~/.ssh/id_smortress`, mode 600 |
| `ZELLIJ_WEB_TOKEN` | the smortress web terminal's login token (`zellij web --create-token`); it never expires, so this file is the one credential a machine keeps | `~/.config/zellij/web-token`, mode 600, read by `zellij-remote` |
| `OPENCODE_SERVICE_PASSWORD` | the smortress OpenCode server password (the agent container's server password; currently its general UI password) | `~/.config/opencode/remote-password`, mode 600, read by the `opencode` remote shim |

`ZELLIJ_WEB_TOKEN` is optional: a cipher without it leaves no token file and
`zellij-remote` says so, rather than failing a bootstrap for a machine that
never attaches to the terminal.

On a personal machine, `NEURALWATT_API_KEY`, `TINYFISH_API_KEY` and
`SMORTRESS_SSH_KEY` are required: a cipher without one of them fails the run
and leaves the files alone. A work machine installs none of them, and
`decrypt-secrets.sh` removes any copy an older run left behind.

OpenCode gets both keys twice over: `~/.config/opencode/.env` (mode 600) is read
by `/shell/env.sh` for shells and one-off runs, and the shared background
service, which never inherits a shell, is given the same pair with
`opencode service set env` (see `opencode service get env`). Neuralwatt is a
built-in model provider and TinyFish a built-in web search provider, so
`common/.config/opencode/opencode.json` only names TinyFish as the search provider;
it sets no model, so `/models` picks one per session. Setting or unsetting the
service env stops the service, and its next start reads the new values. The TUI
settings live in `common/.config/opencode/cli.json` (theme, permissions, tabs); the
machine-private `service.json` and the decrypted `.env` sit beside it, unmanaged.

On a personal machine `opencode` is a shim in `~/.local/bin`: it runs the owner's
installed binary against `https://opencode.stonecat-jazz.ts.net` with the
password above. `smortress` runs its local service, and `OPENCODE_LOCAL=1` or
`opencode-local` keeps the local service on `smorespro`. The desktop app pairs
once from Settings → Servers → Add server; that state is the app's, not a
dotfile. The work Mac has no remote route.

OpenCode's browse MCP server is in the same `opencode.json`, but it never uses
the daily Waterfox profile: `opencode-browse connect` starts a **dedicated**
Waterfox profile with no extensions or logins, and `opencode-browse disconnect`
lets it go. The profile is browse's own state, not a dotfile. OpenCode and
Waterfox are both Flatpaks, so `opencode-browse mcp` runs the relay on the host
through `flatpak-spawn`; the first full bootstrap installs the self-updating
browse binary on a Linux desktop with the Waterfox Flatpak. The dedicated
profile is the boundary: browse drives only tabs it opens, and its screenshots
and recordings come from the browser's own page capture, so they never reach
the daily profile, other apps or the desktop. Umbriel puts both Waterfox app ids
in one tabbed `browsers` column: the daily browser opens it, and browse's
`opencode-browse` app id joins below without taking focus. The existing daily
window joins on its next open, not retroactively. The agent tab's title follows
its active page; a tiny local extension in the dedicated profile prefixes every
page title with `Agent — `, so the tab slot stays marked even while the daily
tab is in front. The same extension supplies a Rose Pine Moon start page for the
startup tab and every new tab, keeping the agent browser visually distinct from
the daily one. The agent window carries a rose border when shown and does not
reveal itself on activation. `Mod+Alt+B` toggles between the agent and daily
tabs; `Mod+Alt+Page Up/Down` cycle the focused group's tabs. Browse tabs are
opened with `keepVisible` so the agent's current page is the window title and
content.

Decrypting uses any enrolled YubiKey (`~/.config/sops/fido2-identity.txt`): sops
asks the identity command for each stanza's recipient, so one matching key costs
one touch and no PIN. With no key attached the passphrase-protected admin key
(`~/.config/sops/keys.age`) is offered instead. Neither file is ever committed.

A touch is a bearer grant: with a token attached, the handle file is enough to
derive that key for as long as the attacker keeps it. Keep the tokens with you
and treat the handle file as sensitive metadata. It holds one block per key, a
`# public key: age1…` comment followed by its `AGE-PLUGIN-FIDO2-HMAC-1…` line.

`SOPS_CONFIG` points at `~/.config/sops/sops.yaml` on personal machines, the one canonical reader set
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

The token's OTP application is off, so a stray touch types nothing: `sudo`, sops
and passkeys all use FIDO2, and the OTP interface is only a USB keyboard. That
state lives in the token, so `scripts/check-yubikey-interfaces.sh` is what makes
drift loud; its header carries the container recipe the host needs, since there
is no ykman or pcscd.

A few things are set once per host, outside the repository:

- every Linux host: `sudo tailscale up`, with MagicDNS and HTTPS certificates on
- smorespro: `sudo tailscale set --operator=$USER` so the bar's Tailnet widget
  can manage the tailnet; the image also re-applies this at boot
- smortress: `sudo tailscale serve --bg --set-path /wallpapers /srv/wallpapers`
- smorespro: `noctalia msg color-scheme-set community "Rose Pine Moon"`, since
  Noctalia's GUI state overrides its config file
- personal machines: `opencode service set env SHELL "$HOME/.local/share/mise/shims/fish"`
  makes OpenCode's interactive terminal tabs open fish; the agent's shell tool
  ignores `SHELL` and stays on the login shell, so agent commands keep POSIX
  syntax. Setting or unsetting the value stops the service, and its next start
  reads it
- smortress authorizes root only for the keys pinned in homelab-platform's
  `hosts/server/rootfs/etc/ssh/sudo_authorized_keys`, and the bootstrap's
  `scripts/check-sudo-pins.sh` compares them with this machine's handles and
  with what its agent holds. A handle the image does not pin authenticates
  nothing, and a pin no handle answers leaves a retired key authorized, so
  drift is a bootstrap line naming the key: fetch a resident handle with
  `ssh-keygen -K` and rename it `id_smortress_sudo_<n>`, or pin or retire it in
  that file (fetch that checkout first)

## Maintenance

Tools are pinned and locked in `global/`; an unlocked tool won't install. Bump
one at a time, then relock:

```sh
mise lock --global --platform linux-x64,linux-arm64,macos-arm64
```

The work-only tool (`ccstatusline`) is pinned in `mise.work.toml` and locks in
the global config on the Mac's platform alone:

```sh
MISE_ENV=work mise lock --global --platform macos-arm64
```

Maki installs the latest release from `tontinton/maki` into `~/.local/bin`; re-run
`scripts/install-maki.sh` to update it.

Run the gate with `mise run check` (every suite in parallel); `mise run check:changed`
narrows it to the suites the changed paths select, and `mise run test <suite>` runs one.

### Background git maintenance

Every checkout under a machine's repos root joins `git maintenance` when it is
cloned, through `~/.config/git/template/hooks/post-checkout`. A personal root is
`~/Repos` at three levels (`<host>/<owner>/<repo>`); the work Mac's is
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
