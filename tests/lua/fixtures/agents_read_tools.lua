-- Generated from common/.local/bin/agents-mcp TOOLS by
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
    name = "pane_spawn",
    description = "Open a pane running a command in the bound session. Returns the created pane id. Prefer no_focus=true so the human is not yanked. stacked adds it to a pane stack; floating/pinned create an overlay.",
    schema = {
      type = "object",
      properties = {
        command = {
          type = "string",
          description = "Executable to run, e.g. maki, claude, hx, or sh. Passed directly, never through a shell."
        },
        args = {
          type = "array",
          items = {
            type = "string"
          },
          description = "Arguments passed to command."
        },
        tab = {
          type = "integer",
          description = "Target tab id. Default: the active tab."
        },
        cwd = {
          type = "string",
          description = "Working directory for the pane."
        },
        direction = {
          type = "string",
          enum = {
            "right",
            "down"
          },
          description = "Split direction for a tiled pane."
        },
        stacked = {
          type = "boolean",
          description = "Open into the tab's pane stack. Conflicts with floating and direction."
        },
        floating = {
          type = "boolean",
          description = "Open as a floating pane."
        },
        pinned = {
          type = "boolean",
          description = "Keep a floating pane visible when floats are toggled. Requires floating."
        },
        name = {
          type = "string",
          description = "Pane title shown in the frame and stack."
        },
        no_focus = {
          type = "boolean",
          description = "Open without changing any client's focus."
        },
        close_on_exit = {
          type = "boolean",
          description = "Close the pane as soon as the command exits."
        }
      },
      required = {
        "command"
      },
      additionalProperties = false
    }
  },
  {
    name = "pane_focus",
    description = "Focus a pane by id, switching tab if needed.",
    schema = {
      type = "object",
      properties = {
        pane = {
          type = "string",
          description = "Pane id such as terminal_3 or 3."
        }
      },
      required = {
        "pane"
      },
      additionalProperties = false
    }
  },
  {
    name = "pane_close",
    description = "Close a pane. Refuses when the pane has unseen NeedsYou or Failed attention unless force=true.",
    schema = {
      type = "object",
      properties = {
        pane = {
          type = "string",
          description = "Pane id."
        },
        force = {
          type = "boolean",
          description = "Close despite unseen attention."
        }
      },
      required = {
        "pane"
      },
      additionalProperties = false
    }
  },
  {
    name = "pane_rename",
    description = "Rename a pane. Titles are for humans; keep using the pane id for addressing.",
    schema = {
      type = "object",
      properties = {
        pane = {
          type = "string",
          description = "Pane id."
        },
        name = {
          type = "string",
          description = "New pane title."
        }
      },
      required = {
        "pane",
        "name"
      },
      additionalProperties = false
    }
  },
  {
    name = "panes_stack",
    description = "Stack two or more existing panes into one pane stack, showing their titles in a list with one expanded.",
    schema = {
      type = "object",
      properties = {
        panes = {
          type = "array",
          items = {
            type = "string"
          },
          description = "Pane ids to stack, at least two."
        }
      },
      required = {
        "panes"
      },
      additionalProperties = false
    }
  },
  {
    name = "run_collect",
    description = "Run the delegation verdict for a task directory: re-runs its gate in the recorded worktree and returns verdict.json. Blocks until the gate finishes (up to 30 minutes).",
    schema = {
      type = "object",
      properties = {
        task_dir = {
          type = "string",
          description = "A task directory under ~/.local/state/agents/runs."
        }
      },
      required = {
        "task_dir"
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
  {
    name = "tab_focus",
    description = "Focus a tab by stable id or by name.",
    schema = {
      type = "object",
      properties = {
        id = {
          type = "integer",
          description = "Stable tab id."
        },
        name = {
          type = "string",
          description = "Tab name."
        }
      },
      additionalProperties = false
    }
  },
  {
    name = "tab_close",
    description = "Close a tab by stable id. Refuses when its panes have unseen NeedsYou or Failed attention unless force=true.",
    schema = {
      type = "object",
      properties = {
        id = {
          type = "integer",
          description = "Stable tab id."
        },
        force = {
          type = "boolean",
          description = "Close despite unseen attention."
        }
      },
      required = {
        "id"
      },
      additionalProperties = false
    }
  },
  {
    name = "doc_open",
    description = "Open a file in the docs tab: helix at path:line:col, or bat for a read-only render. Focuses the pane by default. Creates the docs tab if needed and stacks subsequent docs.",
    schema = {
      type = "object",
      properties = {
        path = {
          type = "string",
          description = "File path relative to the server root."
        },
        line = {
          type = "integer",
          description = "1-based line to open at."
        },
        col = {
          type = "integer",
          description = "1-based column to open at."
        },
        mode = {
          type = "string",
          enum = {
            "helix",
            "render"
          },
          description = "helix (default) for editing, render for a read-only bat view."
        },
        focus = {
          type = "boolean",
          description = "Focus the doc pane after opening. Default true."
        },
        tab = {
          type = "string",
          description = "Docs tab name. Default: docs."
        }
      },
      required = {
        "path"
      },
      additionalProperties = false
    }
  },
  {
    name = "doc_reveal",
    description = "Focus an already-open doc, or open it at a line. With no line, reuses an existing 'doc: <name>' pane; with a line, opens a new pane at that line so unsaved edits are not lost.",
    schema = {
      type = "object",
      properties = {
        path = {
          type = "string",
          description = "File path relative to the server root."
        },
        line = {
          type = "integer",
          description = "1-based line to reveal."
        },
        col = {
          type = "integer",
          description = "1-based column."
        },
        tab = {
          type = "string",
          description = "Docs tab name. Default: docs."
        }
      },
      required = {
        "path"
      },
      additionalProperties = false
    }
  },
  {
    name = "doc_update",
    description = "Atomically write a file under the server root. Refuses to overwrite an existing file it has not written in this process, or one changed since its last write, unless force=true. Helix reloads an unmodified buffer when its pane next gains focus.",
    schema = {
      type = "object",
      properties = {
        path = {
          type = "string",
          description = "File path relative to the server root."
        },
        content = {
          type = "string",
          description = "Full new file content."
        },
        force = {
          type = "boolean",
          description = "Overwrite despite a conflict."
        },
        expected_sha256 = {
          type = "string",
          description = "Write only if the current file has this hash."
        },
        pane = {
          type = "string",
          description = "Helix pane id to send :reload to after writing."
        }
      },
      required = {
        "path",
        "content"
      },
      additionalProperties = false
    }
  },
  {
    name = "doc_reload",
    description = "Send :reload to a helix pane after the file changed on disk. Prefer passing pane to doc_update; use this when the write happened elsewhere.",
    schema = {
      type = "object",
      properties = {
        pane = {
          type = "string",
          description = "Helix pane id."
        }
      },
      required = {
        "pane"
      },
      additionalProperties = false
    }
  },
  {
    name = "doc_focus",
    description = "Focus an existing doc pane.",
    schema = {
      type = "object",
      properties = {
        pane = {
          type = "string",
          description = "Pane id."
        }
      },
      required = {
        "pane"
      },
      additionalProperties = false
    }
  },
  {
    name = "doc_close",
    description = "Close a doc pane. Refuses unseen NeedsYou or Failed attention unless force=true.",
    schema = {
      type = "object",
      properties = {
        pane = {
          type = "string",
          description = "Pane id."
        },
        force = {
          type = "boolean",
          description = "Close despite unseen attention."
        }
      },
      required = {
        "pane"
      },
      additionalProperties = false
    }
  },
}
