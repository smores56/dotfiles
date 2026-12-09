# shellcheck shell=bash
# Every shell script the tree ships, as "<dialect> <path>" lines: the dialect is
# the shebang's, or, for a sourced lib, the shellcheck directive on line one; a
# file with neither is POSIX sh.
# Shared by the syntax and shellcheck statics.

shell_scripts() {
    # shellcheck disable=SC2154 # dotfiles_root is tests/helpers.bash's
    for script in "$dotfiles_root"/home/.config/shell/env.sh "$dotfiles_root"/home/.config/shell/env.d/*.sh \
            "$dotfiles_root"/identity/.config/shell/env.d/*.sh \
            "$dotfiles_root"/desktop/.config/shell/env.d/*.sh \
            "$dotfiles_root"/home/.config/git/template/hooks/* \
            "$dotfiles_root"/work/.config/shell/env.d/*.sh \
            "$dotfiles_root"/home/.local/bin/* "$dotfiles_root"/desktop/.local/bin/* \
            "$dotfiles_root"/identity/.local/bin/* "$dotfiles_root"/work/.local/bin/aerospace-layout \
            "$dotfiles_root"/work/.local/bin/screenshot \
            "$dotfiles_root"/work/.local/share/gh/extensions/*/gh-* \
            "$dotfiles_root"/scripts/*.sh "$dotfiles_root"/tests/*.sh "$dotfiles_root"/tests/*.bash \
            "$dotfiles_root"/.githooks/*; do
        [ -f "$script" ] || continue
        case $(head -n 1 "$script") in
            *python*) ;;
            *bash*) printf 'bash %s\n' "$script" ;;
            *) printf 'sh %s\n' "$script" ;;
        esac
    done
}
