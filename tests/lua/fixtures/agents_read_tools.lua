-- Generated from home/.local/bin/agents-mcp TOOLS by
-- tests/agents-mcp/read_tools_fixture.py; do not edit by hand.
return {
  {
    name = "session_info",
    description = "Summarize the bound Zellij session: clients, tabs with attention, pane counts, and attention totals.",
    schema = {
      type = "object",
      properties = {},
      additionalProperties = false
    }
  },
  {
    name = "pane_list",
    description = "List terminal panes with stable pane id, tab, title, running command, cwd, attention status, and phase. Plugin panes are hidden unless include_plugins is true.",
    schema = {
      type = "object",
      properties = {
        tab = {
          type = "integer",
          description = "Only panes in this tab id."
        },
        include_plugins = {
          type = "boolean",
          description = "Include plugin panes such as bars and the session manager."
        }
      },
      additionalProperties = false
    }
  },
  {
    name = "pane_read",
    description = "Read a pane's screen with dump-screen. Returns the last N lines (default 80, max 400), newest at the end. Works for background tabs and for any TUI, not just agents.",
    schema = {
      type = "object",
      properties = {
        pane = {
          type = "string",
          description = "Pane id such as terminal_3, plugin_2, or 3."
        },
        lines = {
          type = "integer",
          description = "Maximum lines to return, from the end. Default 80, max 400."
        },
        scrollback = {
          type = "boolean",
          description = "Include scrollback above the viewport. Default true."
        }
      },
      required = {
        "pane"
      },
      additionalProperties = false
    }
  },
  {
    name = "attention_list",
    description = "List panes that need attention, ordered NeedsYou, Failed, Working, Done. Done is hidden unless include_done is true. Use this instead of scanning every pane.",
    schema = {
      type = "object",
      properties = {
        include_done = {
          type = "boolean",
          description = "Include panes whose last turn finished. Default false."
        }
      },
      additionalProperties = false
    }
  },
  {
    name = "tab_list",
    description = "List tabs with stable tab id, name, active flag, and attention counts.",
    schema = {
      type = "object",
      properties = {},
      additionalProperties = false
    }
  },
}
