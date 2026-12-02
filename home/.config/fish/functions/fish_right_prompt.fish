function fish_right_prompt --description 'what the next dotfiles sync would change'
    # Fish 4.1 asks for a simplified prompt for scrollback; a check does not
    # belong in the line that is already history.
    contains -- --final-rendering $argv; and return
    dotfiles-sync --check
end
