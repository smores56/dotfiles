# Keybinds

One grammar for Umbriel + Noctalia on Linux and AeroSpace on macOS. The configs
are the source of truth; this page is the contract they must keep.

## Modifier grammar

| Symbol | Linux (Umbriel) | macOS (AeroSpace) |
| --- | --- | --- |
| **Nav** | `Mod` = Super | `Ctrl` |
| **Act** | `Mod` = Super | `Cmd+Ctrl` |
| **Shift** | movement or paired escalation | same |

- **Nav** is only for the movement keys: arrows, PageUp/PageDown, Home/End,
  and the switcher's Tab.
- **Act** is for anything printed: letters, punctuation, Space. On macOS it is
  `Cmd+Ctrl` because `Ctrl+letter` belongs to readline and the apps, `Ctrl+[`
  is Esc, and `Ctrl+Space` cycles input sources.
- **Shift** pairs movement with focus (focus → move) and turns width into
  height or maximize into native fullscreen. The logged exceptions below are
  the only ones, and it never hides a destructive action.
- Plain **Cmd** stays macOS's: `Cmd+Space` (Spotlight), `Cmd+Tab` (switcher),
  `Cmd+W` (close window).
- Linux-only **Mod+Alt** is the utility layer; Linux-only **Mod+Ctrl** is the
  scrolling-layout extras layer. Neither is part of the shared core.

## Workspaces

`primary` and `secondary` are the only workspaces, one per monitor: primary
prefers the external display, secondary the built-in panel. On a single monitor
both live there and the chords still work.

`PageUp` focuses `primary`, `PageDown` focuses `secondary`; the chord for the
already-focused workspace is a no-op. `Shift+Page` sends the focused
window/column to that workspace and follows it. Each output carries a static
one-workspace inventory, so there is no spare dynamic workspace: the stock
numeric chords clamp to the sole workspace instead of creating one.

## Movement

| Action | Linux | macOS |
| --- | --- | --- |
| focus ←/→/↑/↓ | `Mod+Left/Right/Up/Down` | `ctrl-left/right/up/down` |
| move window/column ←/→/↑/↓ | `Mod+Shift+Left/Right/Up/Down` | `ctrl-shift-left/right/up/down` |
| focus `primary` / `secondary` | `Mod+Page_Up` / `Mod+Page_Down` | `ctrl-pageUp` / `ctrl-pageDown` |
| send + follow | `Mod+Shift+Page_Up` / `Mod+Shift+Page_Down` | `ctrl-shift-pageUp` / `ctrl-shift-pageDown` |
| first/last column | `Mod+Home` / `Mod+End` | — |
| move first/last | `Mod+Shift+Home` / `Mod+Shift+End` | — |
| width −/+ | `Mod+Minus` / `Mod+Equal` | `cmd-ctrl-minus` / `cmd-ctrl-equal` |
| height −/+ | `Mod+Shift+Minus` / `Mod+Shift+Equal` | `cmd-ctrl-shift-minus` / `cmd-ctrl-shift-equal` |

On Umbriel the wheel follows the same grammar: `Mod+WheelUp/Down` focuses
`primary`/`secondary`, `Mod+Shift+WheelUp/Down` sends and follows,
`Mod+WheelLeft/Right` focuses a window, and `Mod+Shift+WheelLeft/Right` moves
one.

## Windows, apps, shell

| Action | Linux | macOS |
| --- | --- | --- |
| tiles / flat | `Mod+D` | `cmd-ctrl-d` |
| tabbed | `Mod+W` | `cmd-ctrl-w` |
| toggle floating | `Mod+V` | `cmd-ctrl-v` |
| maximize | `Mod+F` | `cmd-ctrl-f` |
| native fullscreen | `Mod+Shift+F` | `cmd-ctrl-shift-f` |
| close | `Mod+Q` | `cmd-q` |
| switcher | `Mod+Tab` | `Cmd+Tab` (native) |
| terminal | `Mod+T` | `cmd-ctrl-t` |
| inbox | `Mod+I` | `cmd-ctrl-i` |
| opencode / Claude | `Mod+A` | `cmd-ctrl-a` |
| browser | `Mod+B` | `cmd-ctrl-b` |
| browser tabs | `Mod+Alt+Page_Up` / `Mod+Alt+Page_Down` | — |
| calendar | `Mod+C` | `cmd-ctrl-c` |
| files | `Mod+O` | `cmd-ctrl-o` |
| email | `Mod+E` | `cmd-ctrl-e` |
| launcher | `Mod+Space` | `Cmd+Space` (native) |
| settings | `Mod+Comma` | `cmd-ctrl-comma` |
| lock | `Mod+L` | `Cmd+Ctrl+Q` (native) |
| screenshot region / monitor / window | `Print` / `Ctrl+Print` / `Alt+Print` | `f13` / `ctrl-f13` / `alt-f13` |
| session menu | `Mod+Escape` | — |

`Mod+B` opens the native Waterfox the image installs; the same profile and
1Password extension carry over from the old Flatpak. `cmd-ctrl-b` opens Firefox
Developer Edition. `Mod+C` runs native Thunderbird with `-calendar`, which opens
or switches to its Calendar tab; `cmd-ctrl-c` opens Calendar.app.
`Mod+A` opens the OpenCode desktop app from its self-updating AppImage.
`cmd-ctrl-a` opens the Claude desktop app.
`Mod+O` opens native Dolphin, whose previews and Space Quick Look come from the
runtime extension.
`Mod+Alt+Page_Up` / `Mod+Alt+Page_Down` cycle the focused group's tabs.

## Terminal window

`Mod+T` and the app-menu Zellij entry run `zellij-terminal main`: it attaches
the machine's one session, whose window the desktop app reuses, or creates it
when it is absent. `Mod+I` runs `zellij-inbox`: it toggles the inbox panel over
that session and maximizes it when the toggle opened it. Ghostty is the
fallback: its desktop entry is the `x-terminal-emulator` and
`x-scheme-handler/terminal` handler, so a program that asks for a terminal gets
a standalone Ghostty window with Zellij's palette, font and opacity. Zellij
remains the `Mod+T` session.

Closing a window keeps the session running; the tray or `zellij terminal
--sessions` reopens it. `Ctrl Alt i` toggles the same panel from inside a pane.
`Ctrl Alt A` runs `agents-focus-orchestrator`: it raises the machine's session,
shows the `agents` tab, launches the orchestrator only when no pane is live, and
stacks the tab's other maki sessions under it.
A remote `zellij-remote` window is a separate session and is left alone. The
app-menu entry keeps the `-e` command contract, and
`terminal_requests "existing_session"` lands such a command as a tab in the
focused session.

## macOS-only

`cmd-ctrl-s` opens Slack on the self-DM, so a stray Enter reaches no one.

`cmd-ctrl-l` runs `aerospace-layout`, which launches whichever of those apps has
no window, then rebuilds the standing layout from each app's first window: Zellij left of Firefox Developer Edition on `primary`, and Mail over
Calendar left of Slack on `secondary`. Other windows stay, to the right.

## Linux-only

`Mod+Alt`: `V` clipboard history, `C` control center, `S` Orca, `O` overview,
`P` power off monitors, `Slash` hotkey cheatsheet, `Escape` keyboard inhibit,
`Page_Up`/`Page_Down` the focused group's tabs.

`Mod+Shift+Space` opens the native 1Password app's Quick Access through its
`--quick-access` flag. It deliberately overrides Umbriel's packaged
`window-move-to-scratchpad` default on this chord.

`Mod+Ctrl`: `R` previous width preset, `F` expand column, `V` floating/tiling
focus, `C` center column. Bare `Mod+R` is the next width preset, `Mod+M` maximize-to-edges, `Mod+BracketLeft/Right` consume/expel. `Ctrl+Alt+Delete` quits
the session.

## Screenshots

`Print` opens Noctalia's region screenshot, `Ctrl+Print` captures the focused
monitor, and `Alt+Print` the focused window. Captures save to
`~/Pictures/Screenshots` as `Screenshot from <date> <time>-<mode>.png` (mode
`region`, `desktop` or `window`) and copy to the clipboard. Neither platform
defaults to that folder (Noctalia's is `~/Pictures`, macOS's `~/Desktop`), so
both set it. Umbriel exposes no screenshot action, so these spawn Noctalia's
IPC instead of a compositor one.

On macOS a PC keyboard's `Print` key arrives as F13, and AeroSpace binds the
same three chords to `screenshot region|monitor|window`, which wraps
`screencapture` with the same folder, name and clipboard copy. The built-in
keyboard has no F13, so there `Shift+Cmd+3/4/5` stay macOS's own; they save
to the same folder under macOS's own name, without the clipboard copy.

## Deliberate exceptions

- `Cmd+Q` is AeroSpace's `close --quit-if-last-window`, not app Quit; `Cmd+W`
  keeps the app's own close. Quit is the app menu or Dock.
- `Cmd+Ctrl+V` (floating) shadows paste-and-match-style in apps that use it.
- `Cmd+Ctrl+F` (maximize) shadows Enter Full Screen; both mean fullscreen.
- `Cmd+Ctrl+D` is free again: files is `Cmd+Ctrl+O`, so Dictionary lookup works.
- `Ctrl+arrows` and `Ctrl+Shift+arrows` displace terminal word-jump and
  word-wise text selection; `Ctrl+PageUp/PageDown` displace browser tab
  cycling. Mission Control's chords are disabled in `mise.desktop-macos.toml`, so this
  is the deliberate cost of a Super-like primary modifier on macOS.
- Media, brightness and the app switcher are native on macOS.
- `ctrl-f13` is the one Ctrl chord off the movement keys: it mirrors
  `Ctrl+Print`, and F13 has no readline or app meaning to displace.
- Umbriel merges `[keybinds]` over its built-in set, so chords this grammar
  does not name stay: `Mod+h/j/k` focus and `Mod+Shift+h/j/k/L` move (the vim
  `Mod+L` is lock here), `Mod+F1` next window, `Mod+Period` consume right,
  `Mod+Ctrl+Comma/Period` consume from the neighbour, `Mod+P` pin,
  `Mod+Shift+R` previous width preset, and the stock `Mod+1..9` /
  `Mod+Shift+1..9` workspace positions. The output inventories hold one
  workspace each, so positions past the first clamp to it and do nothing.
  They are extras, not part of the shared contract.

## Implementation notes

- Umbriel's `column-move-to-workspace` already follows the moved window, so a
  send-and-follow is one action; AeroSpace uses
  `move-node-to-workspace --focus-follows-window …`.
- The workspace names are pinned with a static inventory per connector
  (`[output.DP-1] workspaces = ["primary"]`, `[output.eDP-1] workspaces =
  ["secondary"]`) plus the matching `[[workspace]] name = …` rules. Names
  resolve globally, so `Mod+Page_*` reaches the other monitor; numeric
  positions past the sole workspace clamp to it. Update the connectors if the
  monitor moves to a different port.
- `zellij-inbox` decides from the focused window, because the toggle is one
  call: Umbriel reports `dev.zellij.Zellij` for the session and the panel alike,
  so the title (`.zj-panel`, `Inbox`, `Zellij`) says which one has the focus, and
  only a focused panel is widened to extent 1.0. The AeroSpace branch uses
  `list-windows --focused --format '%{app-name} %{window-title}'` and then
  `fullscreen on --no-outer-gaps`; the command forms are verified against the
  AeroSpace docs, but whether the macOS app imports the panel as a window is
  still untested on the Mac.
- `tests/statics/keybinds.bats` checks the invariants: named workspaces, no old
  `Mod+Ctrl` move layer, Shift only on movement/escalation keys, no bare
  `ctrl+letter` on macOS, the shared action letters, the `Cmd+Q` exception, the
  Noctalia-backed screenshot chords and save policy, and the absence of the two
  niri-only chords (layout presets, centre-visible-columns).
