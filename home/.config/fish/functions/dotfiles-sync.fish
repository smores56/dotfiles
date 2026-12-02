function dotfiles-sync --description 'pull the dotfiles, then apply what the pull changed'
    set -l repo ~/.dotfiles
    set -l before (git -C $repo rev-parse --verify HEAD)
    test -n "$before"; or return 1
    # --ff-only overrides pull.rebase: a fast-forward or nothing.
    git -C $repo pull --ff-only; or return
    set -l after (git -C $repo rev-parse --verify HEAD)
    test -n "$after"; or return 1
    # A clean tree and an up-to-date pull have nothing to apply. An uncommitted
    # edit is still work the old command did, so it takes the full path.
    if test "$before" = "$after"
        test -z "$(git -C $repo status --porcelain)"; and return 0
        mise -C $repo bootstrap --prune-dotfiles
        return
    end
    # Tools and the pinned repos move with the mise config, including the global
    # config ~/.config/mise links to; their checks are most of a bootstrap.
    if git -C $repo diff --name-only $before $after | string match -qr '^(mise[^/]*\.(toml|lock)|global/)'
        mise -C $repo bootstrap --prune-dotfiles
    else
        mise -C $repo bootstrap --prune-dotfiles --skip repos,tools
    end
end
