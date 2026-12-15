use std::collections::{BTreeMap, BTreeSet};
use std::time::{SystemTime, UNIX_EPOCH};
use zellij_tile::prelude::*;

// Configuration keys passed to this shared plugin from config.kdl. The border
// helper is only set on desktop-linux, where Umbriel and Noctalia exist.
const MODE_HELPER_KEY: &str = "mode_helper";

// The floating tab overlay is a borderless pinned pane in the default layout.
// The plugin keeps its geometry in sync with the tab list instead of letting
// the layout decide, so it can sit in the top-right corner on either monitor.
const OVERLAY_ROLE: &str = "tabs";
const OVERLAY_MARGIN: usize = 1;
const OVERLAY_MIN_WIDTH: usize = 16;
const OVERLAY_MAX_WIDTH: usize = 36;
const OVERLAY_PADDING_ROWS: usize = 2;
const OVERLAY_RETRY_SECONDS: f64 = 0.05;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct View {
    mode: InputMode,
    base_mode: Option<InputMode>,
}

impl View {
    fn is_base(self) -> bool {
        self.mode == self.base_mode.unwrap_or(InputMode::Normal)
    }

    fn effective_mode(self) -> InputMode {
        if self.is_base() {
            self.base_mode.unwrap_or(InputMode::Normal)
        } else {
            self.mode
        }
    }

    fn is_active(self) -> bool {
        !self.is_base()
    }
}

/// A tab overlay placement and the window of tabs visible in it. The overlay
/// is sized for the tab names and placed one cell in from the top-right edge.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct OverlayGeometry {
    x: usize,
    y: usize,
    width: usize,
    height: usize,
    padding_rows: usize,
    first_visible: usize,
    visible_rows: usize,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct OverlayLine {
    text: String,
    active: bool,
    tab_position: Option<usize>,
}

#[derive(Default)]
struct Controller {
    views: BTreeMap<ClientId, View>,
    tabs: Vec<TabInfo>,
    slots: BTreeMap<SlotId, SlotKind>,
    hidden_overlays: BTreeSet<SlotId>,
    configured_overlays: BTreeSet<SlotId>,
    mode_helper: Option<String>,
    last_border_mode: Option<InputMode>,
    border_generation: u64,
    permitted: bool,
}

register_shared_plugin!(Controller);

impl ZellijSharedPlugin for Controller {
    fn load(&mut self, configuration: BTreeMap<String, String>) {
        self.mode_helper = configuration
            .get(MODE_HELPER_KEY)
            .filter(|helper| !helper.is_empty())
            .cloned();
        // The helper compares generations so a slow invocation cannot overwrite
        // a newer mode. Start above any generation left on disk by an earlier
        // Zellij process, whose counter began at one.
        self.border_generation = generation_base();
        subscribe(&[
            EventType::ModeUpdate,
            EventType::TabUpdate,
            EventType::PermissionRequestResult,
            EventType::Mouse,
            EventType::Timer,
        ]);
        // Zellij 0.46.1 never shows this dialog for a plugin with no pane
        // (upstream #4982), so the installer pre-grants these. Without the
        // grant the controller stays inert: the overlay stays hidden at its
        // placeholder geometry and the window keeps its normal border.
        let mut permissions = vec![
            PermissionType::ReadApplicationState,
            PermissionType::ChangeApplicationState,
        ];
        if self.mode_helper.is_some() {
            permissions.push(PermissionType::RunCommands);
        }
        request_permission(&permissions);
    }

    fn slot_added(&mut self, slot: Slot) {
        self.slots.insert(slot.id, slot.kind);
        self.configured_overlays.remove(&slot.id);
        if slot.kind == SlotKind::Pane
            && slot.configuration.get("role").map(String::as_str) == Some(OVERLAY_ROLE)
        {
            // A newly created layout pane is not in its tab yet when
            // slot_added runs. Reconcile again once the tab has placed it.
            set_timeout(OVERLAY_RETRY_SECONDS);
        }
        self.reconcile(false);
    }

    fn slot_removed(&mut self, slot_id: SlotId) {
        self.slots.remove(&slot_id);
        self.hidden_overlays.remove(&slot_id);
        self.configured_overlays.remove(&slot_id);
    }

    fn client_connected(&mut self, client_id: ClientId) {
        self.views.entry(client_id).or_default();
        self.reconcile(false);
    }

    fn client_disconnected(&mut self, client_id: ClientId) {
        self.views.remove(&client_id);
        self.reconcile(false);
    }

    fn update(&mut self, event: Event, context: EventContext) -> RenderResponse {
        let mut render_overlays = false;
        match event {
            Event::ModeUpdate(mode_info) => {
                if let Some(client_id) = context.client_id {
                    self.views.insert(
                        client_id,
                        View {
                            mode: mode_info.mode,
                            base_mode: mode_info.base_mode,
                        },
                    );
                }
            }
            Event::TabUpdate(tabs) => {
                self.tabs = tabs;
                render_overlays = true;
            }
            Event::PermissionRequestResult(status) => {
                self.permitted = status == PermissionStatus::Granted;
                render_overlays = self.permitted;
            }
            Event::Timer(_) => {
                render_overlays = self.needs_overlay_work();
            }
            Event::Mouse(Mouse::LeftClick(line, _column)) => {
                if let Some(slot_id) = context.slot_id {
                    if self.is_overlay(slot_id) {
                        if let Some(tab) = self.tab_at_overlay_row(line.max(0) as usize) {
                            switch_tab_to(tab.position as u32 + 1);
                        }
                    }
                }
                return RenderResponse::Nothing;
            }
            _ => return RenderResponse::Nothing,
        }
        self.reconcile(false);
        if render_overlays {
            self.overlay_render_response()
        } else {
            RenderResponse::Nothing
        }
    }

    fn render(&mut self, rows: usize, cols: usize, slot_id: SlotId, client_id: ClientId) {
        if !self.is_overlay(slot_id) {
            return;
        }
        if !self.permitted {
            return;
        }
        if self.tabs.len() <= 1 {
            self.hide_overlay(slot_id);
            return;
        }
        let geometry = self.overlay_geometry();
        // A slot_added placement can race the pane entering its tab. A render
        // with placeholder dimensions is proof the pane exists, so use it as
        // another chance to put the overlay in its final position. Comparing
        // the real dimensions stops this from looping once it has landed.
        if let Some(geometry) = geometry {
            if rows != geometry.height || cols != geometry.width {
                self.place_overlays();
            }
        }
        let lines = self.overlay_lines(geometry);
        for row in 0..rows {
            let line = lines.get(row).cloned().unwrap_or(OverlayLine {
                text: String::new(),
                active: false,
                tab_position: None,
            });
            // Every row uses the selected background so the overlay is an
            // opaque card over the terminal. The active tab stays bold while
            // the rest are dimmed, keeping the card readable without borrowing
            // another hard-coded palette.
            let text = Text::from(line.text).selected();
            let text = if line.active { text } else { text.dim_all() };
            print_text_with_coordinates(text, 0, row, Some(cols), None);
        }
        let _ = client_id;
    }
}

impl Controller {
    fn overlay_slots(&self) -> Vec<SlotId> {
        self.slots
            .iter()
            .filter_map(|(slot_id, kind)| matches!(kind, SlotKind::Pane).then_some(*slot_id))
            .collect()
    }

    fn is_overlay(&self, slot_id: SlotId) -> bool {
        self.slots
            .get(&slot_id)
            .map(|kind| matches!(kind, SlotKind::Pane))
            .unwrap_or(false)
    }

    fn overlay_render_response(&self) -> RenderResponse {
        let overlays = self.overlay_slots();
        if overlays.is_empty() {
            RenderResponse::Nothing
        } else {
            RenderResponse::Slots(overlays)
        }
    }

    fn border_mode(&self) -> InputMode {
        // Any attached client in an active mode owns the border, matching the
        // old bar rule. Otherwise the base mode (Normal or Locked) shows.
        if let Some(view) = self.views.values().find(|view| view.is_active()) {
            return view.effective_mode();
        }
        self.views
            .values()
            .next()
            .map(|view| view.effective_mode())
            .unwrap_or(InputMode::Normal)
    }

    fn reconcile(&mut self, include_overlay_work: bool) {
        if !self.permitted {
            return;
        }
        self.prepare_overlays();
        self.sync_border();
        if include_overlay_work || self.needs_overlay_work() {
            self.sync_overlays();
        }
    }

    fn prepare_overlays(&mut self) {
        for slot_id in self.overlay_slots() {
            // The overlay is presentation only. Never let it take keyboard
            // focus away from the terminal pane. Slot commands sent before
            // the permission grant are refused by Zellij, so this runs from
            // reconcile rather than slot_added.
            if self.configured_overlays.insert(slot_id) {
                let _ = set_selectable_slot(slot_id, false);
            }
        }
    }

    fn needs_overlay_work(&self) -> bool {
        let overlays = self.overlay_slots();
        if overlays.is_empty() {
            return false;
        }
        if self.tabs.len() <= 1 {
            return overlays
                .iter()
                .any(|slot_id| !self.hidden_overlays.contains(slot_id));
        }
        true
    }

    fn sync_border(&mut self) {
        let Some(helper) = self.mode_helper.clone() else {
            return;
        };
        if self.views.is_empty() {
            return;
        }
        let mode = self.border_mode();
        if self.last_border_mode == Some(mode) {
            return;
        }
        self.last_border_mode = Some(mode);
        self.border_generation = self.border_generation.wrapping_add(1);
        let mode_name = mode_key(mode);
        let generation = self.border_generation.to_string();
        run_command(
            &[helper.as_str(), mode_name, generation.as_str()],
            BTreeMap::new(),
        );
    }

    fn sync_overlays(&mut self) {
        if self.tabs.len() <= 1 {
            self.hide_overlays();
        } else {
            self.place_overlays();
        }
    }

    fn hide_overlays(&mut self) {
        for slot_id in self.overlay_slots() {
            self.hide_overlay(slot_id);
        }
    }

    fn hide_overlay(&mut self, slot_id: SlotId) {
        if self.hidden_overlays.insert(slot_id) {
            let _ = hide_slot(slot_id);
        }
    }

    fn place_overlays(&mut self) {
        let Some(geometry) = self.overlay_geometry() else {
            self.hide_overlays();
            return;
        };
        let overlays = self.overlay_slots();
        if overlays.is_empty() {
            return;
        }
        let mut coordinates = FloatingPaneCoordinates::default()
            .with_x_fixed(geometry.x)
            .with_y_fixed(geometry.y)
            .with_width_fixed(geometry.width)
            .with_height_fixed(geometry.height);
        coordinates.pinned = Some(true);
        coordinates.borderless = Some(true);
        let changes: Vec<(PaneId, FloatingPaneCoordinates)> = overlays
            .iter()
            .map(|slot_id| (PaneId::Plugin(*slot_id), coordinates.clone()))
            .collect();
        // Commanding new coordinates on a suppressed floating pane restores
        // it as a floating pane without focusing it.
        change_floating_panes_coordinates(changes);
        for slot_id in overlays {
            self.hidden_overlays.remove(&slot_id);
        }
    }

    fn viewport(&self) -> Option<(usize, usize)> {
        self.tabs
            .iter()
            .find(|tab| tab.active)
            .or_else(|| self.tabs.first())
            .map(|tab| (tab.viewport_columns, tab.viewport_rows))
            .filter(|(cols, rows)| *cols > 0 && *rows > 0)
    }

    fn overlay_geometry(&self) -> Option<OverlayGeometry> {
        if self.tabs.len() <= 1 {
            return None;
        }
        let (viewport_cols, viewport_rows) = self.viewport()?;
        let max_width = viewport_cols
            .saturating_sub(OVERLAY_MARGIN * 2)
            .max(1)
            .min(OVERLAY_MAX_WIDTH);
        let width = overlay_width(&self.tabs, max_width).min(viewport_cols);

        let max_height = viewport_rows.saturating_sub(OVERLAY_MARGIN * 2).max(1);
        let desired_height = self.tabs.len() + OVERLAY_PADDING_ROWS;
        let height = desired_height.min(max_height);
        let padding_rows = if height >= OVERLAY_PADDING_ROWS + 1 {
            1
        } else {
            0
        };
        let visible_rows = height.saturating_sub(padding_rows * 2).max(1);

        let active_index = self.tabs.iter().position(|tab| tab.active).unwrap_or(0);
        let first_visible = if self.tabs.len() <= visible_rows {
            0
        } else {
            let half = visible_rows / 2;
            active_index
                .saturating_sub(half)
                .min(self.tabs.len() - visible_rows)
        };

        let x = viewport_cols
            .saturating_sub(width + OVERLAY_MARGIN)
            .min(viewport_cols.saturating_sub(width));
        let y = OVERLAY_MARGIN.min(viewport_rows.saturating_sub(height));
        Some(OverlayGeometry {
            x,
            y,
            width,
            height,
            padding_rows,
            first_visible,
            visible_rows,
        })
    }

    fn overlay_lines(&self, geometry: Option<OverlayGeometry>) -> Vec<OverlayLine> {
        let Some(geometry) = geometry else {
            return Vec::new();
        };
        let mut lines = Vec::with_capacity(geometry.height);
        for _ in 0..geometry.padding_rows {
            lines.push(OverlayLine {
                text: String::new(),
                active: false,
                tab_position: None,
            });
        }
        let index_width = decimal_width(self.tabs.len().max(1));
        for offset in 0..geometry.visible_rows {
            let Some(tab) = self.tabs.get(geometry.first_visible + offset) else {
                lines.push(OverlayLine {
                    text: String::new(),
                    active: false,
                    tab_position: None,
                });
                continue;
            };
            lines.push(OverlayLine {
                text: overlay_tab_text(tab, index_width, geometry.width.saturating_sub(2)),
                active: tab.active,
                tab_position: Some(tab.position),
            });
        }
        while lines.len() < geometry.height {
            lines.push(OverlayLine {
                text: String::new(),
                active: false,
                tab_position: None,
            });
        }
        lines
    }

    fn tab_at_overlay_row(&self, row: usize) -> Option<TabInfo> {
        let geometry = self.overlay_geometry()?;
        if row < geometry.padding_rows {
            return None;
        }
        let offset = row - geometry.padding_rows;
        if offset >= geometry.visible_rows {
            return None;
        }
        let index = geometry.first_visible + offset;
        self.tabs.get(index).cloned()
    }
}

fn generation_base() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| u64::try_from(duration.as_millis()).unwrap_or(u64::MAX))
        .unwrap_or(0)
}

fn mode_key(mode: InputMode) -> &'static str {
    match mode {
        InputMode::Normal => "normal",
        InputMode::Locked => "locked",
        InputMode::Resize => "resize",
        InputMode::Pane => "pane",
        InputMode::Tab => "tab",
        InputMode::Scroll => "scroll",
        InputMode::EnterSearch => "enter_search",
        InputMode::Search => "search",
        InputMode::RenameTab => "rename_tab",
        InputMode::RenamePane => "rename_pane",
        InputMode::Session => "session",
        InputMode::Move => "move",
        InputMode::Prompt => "prompt",
        InputMode::Tmux => "tmux",
        InputMode::RenameSession => "rename_session",
    }
}

fn decimal_width(value: usize) -> usize {
    value.to_string().len()
}

fn overlay_width(tabs: &[TabInfo], max_width: usize) -> usize {
    let index_width = decimal_width(tabs.len().max(1));
    let longest_name = tabs
        .iter()
        .map(|tab| zellij_tile::graphemes::display_width(&overlay_name(tab)))
        .max()
        .unwrap_or(0);
    // left margin + marker + index + gap + name + right margin
    let wanted = 1 + 2 + index_width + 1 + longest_name + 1;
    wanted.clamp(OVERLAY_MIN_WIDTH.min(max_width), max_width)
}

fn overlay_name(tab: &TabInfo) -> String {
    let cleaned: String = tab
        .name
        .chars()
        .map(|ch| if ch.is_control() { ' ' } else { ch })
        .collect();
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        format!("Tab #{}", tab.position + 1)
    } else {
        trimmed.to_owned()
    }
}

fn overlay_tab_text(tab: &TabInfo, index_width: usize, max_width: usize) -> String {
    let marker = if tab.active { "▌ " } else { "  " };
    let index = format!("{:>width$}", tab.position + 1, width = index_width);
    let prefix = format!(" {marker}{index} ");
    let prefix_width = zellij_tile::graphemes::display_width(&prefix);
    let name_width = max_width.saturating_sub(prefix_width + 1);
    let name = if name_width == 0 {
        String::new()
    } else {
        let name = overlay_name(tab);
        zellij_tile::graphemes::truncate_end(&name, name_width, "…").into_owned()
    };
    format!("{prefix}{name}")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn view(mode: InputMode, base_mode: Option<InputMode>) -> View {
        View { mode, base_mode }
    }

    fn tab(position: usize, name: &str, active: bool) -> TabInfo {
        TabInfo {
            position,
            name: name.to_owned(),
            active,
            viewport_rows: 40,
            viewport_columns: 120,
            ..TabInfo::default()
        }
    }

    fn controller(mode: InputMode, tabs: Vec<TabInfo>) -> Controller {
        let mut controller = Controller {
            tabs,
            permitted: true,
            ..Controller::default()
        };
        controller.views.insert(1, view(mode, None));
        controller
    }

    #[test]
    fn base_modes_show_their_own_colour_and_active_modes_win() {
        assert_eq!(
            view(InputMode::Normal, None).effective_mode(),
            InputMode::Normal
        );
        assert_eq!(
            view(InputMode::Locked, Some(InputMode::Locked)).effective_mode(),
            InputMode::Locked
        );
        assert_eq!(
            view(InputMode::Pane, None).effective_mode(),
            InputMode::Pane
        );
        assert!(!view(InputMode::Locked, Some(InputMode::Locked)).is_active());
        assert!(view(InputMode::Pane, Some(InputMode::Locked)).is_active());
    }

    #[test]
    fn any_client_in_an_active_mode_owns_the_border() {
        let mut controller = controller(InputMode::Normal, vec![tab(0, "shell", true)]);
        controller.views.insert(2, view(InputMode::Pane, None));
        assert_eq!(controller.border_mode(), InputMode::Pane);
        controller.views.remove(&2);
        assert_eq!(controller.border_mode(), InputMode::Normal);
    }

    #[test]
    fn every_input_mode_has_a_palette_key() {
        let modes = [
            (InputMode::Normal, "normal"),
            (InputMode::Locked, "locked"),
            (InputMode::Resize, "resize"),
            (InputMode::Pane, "pane"),
            (InputMode::Tab, "tab"),
            (InputMode::Scroll, "scroll"),
            (InputMode::EnterSearch, "enter_search"),
            (InputMode::Search, "search"),
            (InputMode::RenameTab, "rename_tab"),
            (InputMode::RenamePane, "rename_pane"),
            (InputMode::Session, "session"),
            (InputMode::Move, "move"),
            (InputMode::Prompt, "prompt"),
            (InputMode::Tmux, "tmux"),
            (InputMode::RenameSession, "rename_session"),
        ];
        for (mode, key) in modes {
            assert_eq!(mode_key(mode), key);
        }
    }

    #[test]
    fn the_overlay_does_not_exist_for_one_tab() {
        let controller = controller(InputMode::Normal, vec![tab(0, "shell", true)]);
        assert_eq!(controller.overlay_geometry(), None);
        assert!(controller.overlay_lines(None).is_empty());
    }

    #[test]
    fn the_overlay_sits_in_the_top_right_and_sizes_to_the_tabs() {
        let controller = controller(
            InputMode::Normal,
            vec![tab(0, "shell", true), tab(1, "editor", false)],
        );
        let geometry = controller.overlay_geometry().unwrap();
        assert_eq!(geometry.y, 1);
        assert_eq!(geometry.x + geometry.width + 1, 120);
        assert_eq!(geometry.height, 4);
        assert_eq!(geometry.width, 16);
        let lines = controller.overlay_lines(Some(geometry));
        assert_eq!(lines.len(), 4);
        assert_eq!(lines[0].text, "");
        assert_eq!(lines[1].text, " ▌ 1 shell");
        assert!(lines[1].active);
        assert_eq!(lines[2].text, "   2 editor");
        assert!(!lines[2].active);
        assert_eq!(lines[3].text, "");
    }

    #[test]
    fn the_overlay_truncates_long_names_and_windows_many_tabs() {
        let mut tabs: Vec<TabInfo> = (0..8)
            .map(|i| {
                tab(
                    i,
                    if i == 4 {
                        "a-very-long-tab-name-that-needs-truncation"
                    } else {
                        "tab"
                    },
                    i == 4,
                )
            })
            .collect();
        for tab in &mut tabs {
            tab.viewport_rows = 5;
        }
        let controller = controller(InputMode::Normal, tabs);
        let geometry = controller.overlay_geometry().unwrap();
        assert!(geometry.width <= OVERLAY_MAX_WIDTH);
        assert!(geometry.visible_rows < 8);
        let lines = controller.overlay_lines(Some(geometry));
        let active = lines.iter().find(|line| line.active).unwrap();
        assert_eq!(active.tab_position, Some(4));
        assert!(active.text.contains('…'));
        assert_eq!(controller.tab_at_overlay_row(1).unwrap().position, 4);
    }

    #[test]
    fn clicking_a_row_maps_to_that_tab() {
        let controller = controller(
            InputMode::Normal,
            vec![tab(0, "one", true), tab(1, "two", false)],
        );
        assert_eq!(controller.tab_at_overlay_row(0), None);
        assert_eq!(controller.tab_at_overlay_row(1).unwrap().position, 0);
        assert_eq!(controller.tab_at_overlay_row(2).unwrap().position, 1);
        assert_eq!(controller.tab_at_overlay_row(3), None);
    }
}
