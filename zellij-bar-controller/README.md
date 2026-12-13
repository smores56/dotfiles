# zellij-bar-controller

A Zellij bar plugin that gives the compact bar back to the pane unless it has
something to say: the input mode differs from the base mode, or the session
has more than one tab.

It is a shared plugin mounted as a one-row pane in
`common/.config/zellij/layouts/minimal.kdl`, before the compact bar. The pane
exists so Zellij's permission dialog has a tab to render in: in 0.46.1 a
plugin without a pane never gets that dialog (upstream issue #4982), and a
shared plugin's `load` runs before any pane exists. The controller therefore
asks from `slot_added`, when it has a slot context. On the first session, the
bottom row asks for `ReadApplicationState` and `ChangeApplicationState`; click
that row (or enter Pane mode and move focus down to it) and press `y`. The
grant is cached in `~/.cache/zellij/permissions.kdl`, and the pane collapses
itself once the result arrives. Later sessions only see the collapse. If the
grant is denied, the row stays; restart Zellij to be asked again.

One instance serves every client in the session, so two attached clients
cannot fight over the session-wide bar. The bar itself is still Zellij's
built-in compact bar: this plugin only calls `show_bars` and `hide_bars`, so
clicks, tab reordering and the tooltip keep working.

`VERSION` is the release number, not the crate version. Pushing a change under
`zellij-bar-controller/` makes `.github/workflows/bar-controller.yml` test and
build the wasm and publish it as `bar-controller.wasm` under
`bar-controller-v<VERSION>`. Bump `VERSION` when the built inputs change: the
workflow refuses to overwrite an existing tag. The installer
`scripts/install-zellij-bar-controller.sh` pins the release URL and the
asset's sha256 and installs it into the Zellij plugin directory.
