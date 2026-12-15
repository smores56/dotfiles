# zellij-bar-controller

A shared Zellij controller that keeps every Zellij UI bar out of the terminal.
It does two jobs from one instance loaded through
`load_plugins { "file:bar-controller" }`:

- **Mode border**: when `mode_helper` is configured, it runs that helper with
  the lowercase input-mode name and a monotonic generation on every effective
  mode change (and on startup/disconnect). The desktop-linux helper,
  `zellij-mode-border`, turns Noctalia's generated mode palette into Umbriel's
  optional `zellij-mode.toml` window rule, painting the focused Zellij border.
  Other machines omit `mode_helper`, so no command is run there; the overlay
  still works.
- **Tab overlay**: the `minimal` layout mounts one borderless, pinned,
  unselectable floating pane per tab with the plugin role `tabs`. While there is
  only one tab every pane is suppressed. From the second tab on the controller
  shows them all in the top-right corner, sized to the tab names, highlighting
  the active tab (dimming the rest), and switching tabs when a row is clicked.
  A placeholder in the layout is tiny so there is no overlay flash on startup.

The local plugin location keeps Zellij's permission-cache key
(`bar-controller`) stable across releases. Zellij 0.46.1 never shows the
permission dialog for a plugin without a pane (upstream issue #4982), so the
installer pre-grants `ReadApplicationState`, `ChangeApplicationState` and
`RunCommands` in `~/.cache/zellij/permissions.kdl`. Delete the `bar-controller`
node there and restart Zellij to revoke them. Until the grant exists the
controller stays inert: the overlay stays hidden at its placeholder and the
window keeps its ordinary border.

`VERSION` is the release number, not the crate version. Pushing a change under
`zellij-bar-controller/` makes `.github/workflows/bar-controller.yml` test and
build the wasm and publish it as `bar-controller.wasm` under
`bar-controller-v<VERSION>`. Bump `VERSION` when the built inputs change: the
workflow refuses to overwrite an existing tag. The installer
`scripts/install-zellij-bar-controller.sh` pins the release URL and the
asset's sha256 and installs it into the Zellij plugin directory.
