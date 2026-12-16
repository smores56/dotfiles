# async-prompt runs each prompt function in a non-interactive fish, so the
# plugins' functions must autoload there too; only their conf.d is interactive.
for plugin in ~/.local/share/fish-plugins/{pure,async-prompt,done}
    test -d $plugin/functions
    and set fish_function_path $fish_function_path[1] $plugin/functions $fish_function_path[2..]
end

# Interactive fish. The environment came from conf.d/00-env.fish and the
# abbreviations from the other conf.d files; mise owns config.fish and activates
# there, after this file.
status is-interactive; or return

# Settings the plugins read when they load.
set -g async_prompt_functions _pure_prompt_git fish_right_prompt
# pure probes /proc/1/cgroup for containers, which hidepid hides on smortress.
set -g pure_enable_container_detection false
set -g __done_min_cmd_duration 10000
set -g __done_exclude '^(hx|lazygit|yazi|zellij|claude|bat)\b' '^git (?!push|pull|fetch)'

# Pinned clones from mise.toml [bootstrap.repos], in load order: async-prompt
# wraps pure's prompt functions, so pure comes first. No plugin manager.
for plugin in ~/.local/share/fish-plugins/{pure,async-prompt,done}
    for f in $plugin/conf.d/*.fish
        source $f
    end
end

# pure's fish_title prepends the full path and repeats the command. Zellij shows
# this as the tab name: the command alone at 30 columns while one runs, and the
# abbreviated path (pure's window-title shortening) whenever the pane is idle.
set -g pure_shorten_window_title_current_directory_length 1

# The title text without touching the outer terminal: the running command
# while one runs, otherwise the abbreviated directory.
function __zellij_title
    if set -q argv[1]
        string shorten -m 30 -- $argv[1]
        return
    end
    fish_prompt_pwd_dir_length=$pure_shorten_window_title_current_directory_length prompt_pwd
end

function fish_title
    # The status bar carries the current title, and the outer macOS window
    # decoration must not repeat it (or churn per command). Leave its title
    # empty inside Zellij.
    if set -q ZELLIJ_PANE_ID; or set -q ZELLIJ_SESSION_NAME; or set -q ZELLIJ
        return
    end
    __zellij_title $argv
end

# Keep the tab named after this pane's title: the command while one runs and
# the folder at the prompt. With fish_title empty inside Zellij, the tab name is
# what the status bar shows; the helper leaves a name the person chose alone
# and replaces its own previous auto-name.
function __zellij_set_tab_title
    if not set -q ZELLIJ_PANE_ID; and not set -q ZELLIJ_SESSION_NAME; and not set -q ZELLIJ
        return
    end
    command -q zellij-tab-name; or return
    set -l name (__zellij_title $argv)
    test -n "$name"; or set name (prompt_pwd)
    if set -q __zellij_tab_name; and test "$__zellij_tab_name" = "$name"
        return
    end
    set -l previous
    set -q __zellij_tab_name; and set previous "$__zellij_tab_name"
    set -g __zellij_tab_name "$name"
    zellij-tab-name "$name" "$previous"
end

function __zellij_name_tab --on-event fish_prompt
    __zellij_set_tab_title
end

function __zellij_title_tab --on-event fish_preexec
    __zellij_set_tab_title $argv[1]
end

command -q zoxide; and zoxide init fish --cmd c | source

function fish_greeting
    command -q pfetch; and pfetch
end
