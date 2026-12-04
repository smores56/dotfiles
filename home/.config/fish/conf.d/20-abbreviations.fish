# Abbreviations for every machine; the lane files later in conf.d add to them
# or replace one.
status is-interactive; or return

abbr -a e hx
abbr -a f yazi
abbr -a g lazygit
abbr -a l eza --icons --group-directories-first -lh
abbr -a m mkdir -p
# The todo list is one file on the Syncthing file plane; tuxedo takes the path.
abbr -a td tuxedo /srv/files/todos/todo.txt
abbr -a a maki
abbr -a s 'sdlc tui'
# The dotfiles are global mise config, so applying them needs no checkout; the
# hourly fetch keeps the checkout current. --prune drops links to files the
# checkout no longer has; it removes only links that still point at it.
abbr -a d 'mise dot apply --prune'
# ~/.config/mise links into the checkout; path resolve follows the link, where a
# lexical ".." would stay inside the link.
abbr -a dc 'c (path resolve ~/.config/mise/..)'
abbr -a gw git worktree
# r jumps to a personal checkout; /srv/git is <host>/<owner>/<repo>.
abbr -a r 'printf "%s\n" /srv/git/*/*/* | string replace /srv/git/ "" | fzf | read -l f; and cd /srv/git/$f'
abbr -a sm ssh smortress -t fish
abbr -a sn ssh root@smoresnet -t fish
# fish's own clipboard functions: copy also sends OSC 52, so it works over SSH
# and through zellij; paste reads pbpaste or wl-paste locally.
abbr -a copy fish_clipboard_copy
abbr -a paste fish_clipboard_paste

# Pickers. Cancelling fzf prints nothing, so read fails and nothing runs.
abbr -a ef 'fd -t f | fzf | read f; and hx $f'
abbr -a et 'rg -n . | fzf -d : --nth 3.. | string replace -r \'^([^:]+:\d+):.*\' \'$1\' | read f; and hx $f'
# Worktrees live under .worktrees; the current checkout is offered as "root".
abbr -a w 'printf "%s\n" root (path basename .worktrees/* 2>/dev/null) | fzf | read -l w; and c (test "$w" = root; and echo .; or echo .worktrees/$w)'
