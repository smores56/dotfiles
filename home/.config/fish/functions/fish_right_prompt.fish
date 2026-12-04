function fish_right_prompt --description 'how far the dotfiles checkout is behind'
    # Fish 4.1 asks for a simplified prompt for scrollback; a check does not
    # belong in the line that is already history.
    contains -- --final-rendering $argv; and return
    # The hourly fetch keeps the upstream ref fresh, so this needs no network.
    set -l checkout (path resolve ~/.config/mise/..)
    set -l behind (git -C $checkout rev-list --count 'HEAD..@{u}' 2>/dev/null)
    string match -rq '^\d+$' -- "$behind"; or return
    test "$behind" -gt 0; or return
    set_color yellow
    echo -n "dotfiles ↑$behind"
    set_color normal
end
