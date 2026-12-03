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
# The update itself is a function so it can skip a no-op pull; the abbreviation
# keeps the command legible.
abbr -a d dotfiles-sync
abbr -a gw git worktree
# r jumps to a personal checkout; /srv/git is <host>/<owner>/<repo>.
abbr -a r 'find /srv/git -mindepth 3 -maxdepth 3 -type d 2>/dev/null | string replace -r "^/srv/git/" "" | fzf | read -l f; and cd /srv/git/$f'
abbr -a sm ssh smortress -t fish
abbr -a sn ssh root@smoresnet -t fish
# fish's own clipboard functions: copy also sends OSC 52, so it works over SSH
# and through zellij; paste reads pbpaste or wl-paste locally.
abbr -a copy fish_clipboard_copy
abbr -a paste fish_clipboard_paste

# Pickers. Cancelling fzf prints nothing, so read fails and nothing runs.
abbr -a ef 'fd -t f | fzf | read f; and hx $f'
abbr -a et 'rg -n . | fzf -d : --nth 3.. | string replace -r \'^([^:]+:\d+):.*\' \'$1\' | read f; and hx $f'
# Worktrees live under the git root's .worktrees; the root checkout is "root".
abbr -a w 'set -l r (git rev-parse --path-format=absolute --git-common-dir 2>/dev/null | string replace -r "/\.git\$" ""); printf "%s\n" root (path basename $r/.worktrees/* 2>/dev/null) | fzf | read -l w; and c (test "$w" = root; and echo $r; or echo $r/.worktrees/$w)'
