#!/usr/bin/env bats
# The tree's own conventions: scripts/*.sh are kebab-case and verb-first with a
# same-named unit suite, the shellcheck enumeration covers every shell file the
# tree ships, and every mise.*.toml that pins tools has its lock beside it.
load ../helpers
load ../shell-scripts-lib

# The verbs scripts/ starts with. A new operation reuses one, so the same act
# reads the same in scripts/ and tests/; a new verb is a deliberate addition.
verbs='add bootstrap build check decrypt detect install link prune'

# The one name whose subject comes before its verb: the agent is what the
# generated units' ExecStartPost runs.
verb_last='ssh-agent-serve.sh'

# A script's suite is tests/<name>.bats. These are the declared exceptions: the
# suites that cover a script under another name, and the scripts another layer
# runs with no unit suite of their own. -g: bats runs a file's body in a
# function, so a plain declare is local.
declare -gA suite_of=(
    [bootstrap.sh]=bootstrap-script
    [install-mise.sh]=bootstrap-task
    [ssh-agent-serve.sh]=bootstrap-task
)
no_suite='build-cbonsai.sh check-sops-recipients.sh install-bats-libs.sh install-homebrew.sh'

# Every file in the tree, or about to be, that sh or bash runs: a .sh or .bash
# name, or a shell shebang.
# Anything printed here has to come out of shell_scripts too, or nothing ever
# shellchecks it.
shell_files() {
    git -C "$dotfiles_root" ls-files --cached --others --exclude-standard |
        while IFS= read -r file; do
            case $file in
                *.sh | *.bash) printf '%s/%s\n' "$dotfiles_root" "$file" ;;
                *)
                    case $(head -n 1 "$dotfiles_root/$file" 2>/dev/null) in
                        '#!'*'bash'* | '#!'*'/sh' | '#!'*'/sh '*) printf '%s/%s\n' "$dotfiles_root" "$file" ;;
                    esac
                    ;;
            esac
        done
}

# Each root mise config pairs with mise.<env>.lock, the base one with
# mise.lock; an unlocked tool cannot install.
lock_pairs() {
    python3 - "$dotfiles_root" <<'PY'
import pathlib, sys, tomllib
root = pathlib.Path(sys.argv[1])
missing = []
for config in sorted(root.glob("mise*.toml")):
    env = config.stem.removeprefix("mise").lstrip(".")
    lock_path = root / (f"mise.{env}.lock" if env else "mise.lock")
    if tomllib.loads(config.read_text()).get("tools") and not lock_path.exists():
        missing.append(f"{config.name} pins tools with no {lock_path.name}")
print("\n".join(missing))
sys.exit(1 if missing else 0)
PY
}

@test "every scripts/*.sh is kebab-case" {
    offenders=''
    for script in "$dotfiles_root"/scripts/*.sh; do
        name=$(basename "$script")
        printf '%s\n' "$name" | grep -qxE '[a-z0-9]+(-[a-z0-9]+)*\.sh' || offenders="$offenders $name"
    done
    assert_equal "$offenders" ""
}

@test "every scripts/*.sh starts with a verb" {
    offenders=''
    for script in "$dotfiles_root"/scripts/*.sh; do
        name=$(basename "$script")
        case " $verb_last " in *" $name "*) continue ;; esac
        head=${name%.sh}
        head=${head%%-*}
        case " $verbs " in
            *" $head "*) ;;
            *) offenders="$offenders $name" ;;
        esac
    done
    assert_equal "$offenders" ""
}

@test "every scripts/*.sh has a unit suite" {
    offenders=''
    for script in "$dotfiles_root"/scripts/*.sh; do
        name=$(basename "$script")
        case " $no_suite " in *" $name "*) continue ;; esac
        suite=${suite_of[$name]:-${name%.sh}}
        [ -f "$dotfiles_root/tests/$suite.bats" ] || offenders="$offenders $name (tests/$suite.bats)"
    done
    assert_equal "$offenders" ""
}

@test "the declared exceptions still hold" {
    offenders=''
    for name in $(printf '%s\n' "${!suite_of[@]}" | sort); do
        [ -f "$dotfiles_root/scripts/$name" ] || offenders="$offenders scripts/$name"
        [ -f "$dotfiles_root/tests/${suite_of[$name]}.bats" ] || offenders="$offenders tests/${suite_of[$name]}.bats"
    done
    for name in $no_suite $verb_last; do
        [ -f "$dotfiles_root/scripts/$name" ] || offenders="$offenders scripts/$name"
    done
    # The reverse: a script declared suite-free must not have gained one.
    for name in $no_suite; do
        [ ! -f "$dotfiles_root/tests/${name%.sh}.bats" ] || offenders="$offenders tests/${name%.sh}.bats"
    done
    assert_equal "$offenders" ""
}

@test "the shellcheck enumeration covers every shell file" {
    covered=$(shell_scripts | cut -d' ' -f2-)
    offenders=''
    while IFS= read -r file; do
        printf '%s\n' "$covered" | grep -qxF -- "$file" || offenders="$offenders ${file#"$dotfiles_root"/}"
    done < <(shell_files)
    assert_equal "$offenders" ""
}

@test "every mise.*.toml that pins tools has its lock" {
    python3 -c 'import tomllib' >/dev/null 2>&1 || skip "python3 tomllib missing"
    run lock_pairs
    assert_success
    assert_output ""
}
