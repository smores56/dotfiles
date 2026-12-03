function dotfiles-sync --description 'pull the dotfiles, then apply what the pull changed; --check only reports'
    argparse --name dotfiles-sync 'check' -- $argv
    or return 2

    if set -q _flag_check
        __dotfiles_sync_check
        return
    end

    __dotfiles_sync_apply
    set -l result $status
    # A completed sync leaves nothing for the prompt to report.
    test $result -eq 0; and rm -f (__dotfiles_sync_cache)
    return $result
end

function __dotfiles_sync_apply --description 'the pull and the bootstrap it selects'
    set -l repo ~/.dotfiles
    set -l before (git -C $repo rev-parse --verify HEAD)
    test -n "$before"; or return 1
    # pull.rebase is on; --no-rebase keeps this a fast-forward or nothing, and
    # --autostash carries an uncommitted edit across the update.
    git -C $repo pull --ff-only --no-rebase --autostash; or return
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

function __dotfiles_sync_check --description 'print what a sync would change, from a TTL-cached probe'
    set -l repo ~/.dotfiles
    git -C $repo rev-parse --git-dir >/dev/null 2>&1; or return 0

    set -l cache (__dotfiles_sync_cache)
    # The prompt paints this often, and the fetch is the expensive part: reuse a
    # result younger than the TTL so a pane opening never waits on the network.
    set -l ttl (set -q DOTFILES_CHECK_TTL; and echo $DOTFILES_CHECK_TTL; or echo 300)
    string match -rq '^\d+$' -- $ttl; or set ttl 300

    set -l behind
    set -l drift
    set -l fresh false
    if test -r $cache
        set -l mtime (stat -c %Y $cache 2>/dev/null)
        test -n "$mtime"; or set mtime (stat -f %m $cache 2>/dev/null)
        if test -n "$mtime"; and test (math (date +%s) - $mtime) -lt $ttl
            read behind drift <$cache
            if string match -rq '^\d+$' -- $behind; and string match -rq '^\d+$' -- $drift
                set fresh true
            end
        end
    end

    if not $fresh
        # A failed fetch keeps the last known count instead of guessing. macOS
        # has no timeout(1), so the guard is optional there.
        set -l guard
        command -q timeout; and set guard timeout 5
        if git -C $repo rev-parse --verify --quiet origin/main >/dev/null 2>&1
            env GIT_TERMINAL_PROMPT=0 $guard git -C $repo -c gc.auto=0 -c maintenance.auto=false \
                fetch --quiet --no-tags --no-auto-gc origin 2>/dev/null
        end
        set behind 0
        set -l count (git -C $repo rev-list --count HEAD..origin/main 2>/dev/null)
        string match -rq '^\d+$' -- "$count"; and set behind $count

        # Status renders trusted templates, so it only speaks for the checkout
        # the sync itself would apply. A failure here means unknown, not clean.
        set drift 0
        if command -q mise
            for line in (mise -C $repo bootstrap status 2>/dev/null)
                string match -rq '^(dotfiles|repos)\s+\S' -- $line; or continue
                string match -rq '\s(applied|current)\s*$' -- $line; and continue
                set drift (math $drift + 1)
            end
        end

        mkdir -p (path dirname $cache) 2>/dev/null
        set -l part $cache.$fish_pid
        printf '%s %s\n' $behind $drift >$part 2>/dev/null; and mv -f $part $cache 2>/dev/null
    end

    if test "$behind" -gt 0; or test "$drift" -gt 0
        set -l message dotfiles
        test "$behind" -gt 0; and set message $message "↑$behind"
        test "$drift" -gt 0; and set message $message '!'
        # Red when the apply is behind, yellow when only the pull is.
        if test "$drift" -gt 0
            set_color brred
        else
            set_color yellow
        end
        echo -n (string join ' ' -- $message)
        set_color normal
    end
end

function __dotfiles_sync_cache --description 'the path the check result is cached at'
    set -l base $HOME/.cache
    set -q XDG_CACHE_HOME; and set base $XDG_CACHE_HOME
    echo $base/dotfiles/status
end
