#!/usr/bin/env bats
# OpenCode Desktop: the static desktop integration, then the launcher's install
# and mount paths. The AppImage is a small fixture that records its argv, so
# nothing here launches the app or reaches the network.
load helpers

setup() {
    [ "$(uname -s)" = Linux ] || skip "the launcher is Linux-only"
    case $(uname -m) in
        x86_64) arch=x86_64 ;;
        aarch64 | arm64) arch=arm64 ;;
        *) skip "no AppImage for $(uname -m)" ;;
    esac
    home=$BATS_TEST_TMPDIR/home
    bin=$BATS_TEST_TMPDIR/bin
    record=$BATS_TEST_TMPDIR/record
    wrapper=$dotfiles_root/desktop-linux/.local/bin/opencode-desktop
    mkdir -p "$home/Applications" "$bin"
    printf '#!/bin/sh\nexit 0\n' >"$bin/notify-send"
    chmod +x "$bin/notify-send"
    # The seed is off on the server itself, so a fixture host is not smortress.
    fake_host
    # The seed runs python3 under the fixture HOME. The mise shim would read
    # that HOME's untrusted config and fail, so point it at the interpreter the
    # test itself resolved.
    real_python=$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null || true)
    [ -n "$real_python" ] && ln -sf "$real_python" "$bin/python3"
    appimage=$home/Applications/opencode-desktop-linux-$arch.AppImage
    cat >"$appimage" <<'APP'
#!/bin/sh
printf '%s\n' "$@" >"$RECORD.args"
printf 'tmp=%s\nextract=%s\n' "${TMPDIR:-}" "${APPIMAGE_EXTRACT_AND_RUN:-}" >"$RECORD.env"
APP
    chmod +x "$appimage"
}

# launch [args...]: the launcher against the fixture HOME. A FUSE 2 library the
# test does not name is absent, so the fallback is the default.
launch() {
    run env HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_CACHE_HOME="$home/.cache" \
        RECORD="$record" PATH="$bin:$PATH" OPENCODE_DESKTOP_ALLOW=1 \
        OPENCODE_FUSE_LIB="${fuse_lib:-$BATS_TEST_TMPDIR/no-fuse}" \
        OPENCODE_REMOTE_URL="${remote_url:-}" \
        OPENCODE_ASSISTANT_REMOTE_URL="${assistant_remote_url:-}" \
        sh "$wrapper" "$@"
}

require_python() {
    [ -n "${real_python:-}" ] || skip "python3 is not installed"
}

seed_password() {
    mkdir -p "$home/.config/opencode"
    printf 'secret\n' >"$home/.config/opencode/remote-password"
}

seed_assistant_password() {
    mkdir -p "$home/.config/opencode"
    printf 'assistant-secret\n' >"$home/.config/opencode/assistant-password"
}

fake_host() {
    cat >"$bin/uname" <<EOF
#!/bin/sh
case \$1 in
    -n) printf 'testhost\n' ;;
    -m) printf '%s\n' '$arch' ;;
    *) /usr/bin/uname "\$@" ;;
esac
EOF
    chmod +x "$bin/uname"
}

fake_smortress() {
    cat >"$bin/uname" <<EOF
#!/bin/sh
case \$1 in
    -n) printf 'smortress\n' ;;
    -m) printf '%s\n' '$arch' ;;
    *) /usr/bin/uname "\$@" ;;
esac
EOF
    chmod +x "$bin/uname"
}

# curl_stub: serve the feed fixture and write a recording AppImage for any
# other URL. The real checksum is stubbed in the test that installs.
curl_stub() {
    cat >"$bin/curl" <<'EOF'
#!/bin/sh
out=
url=
while [ $# -gt 0 ]; do
    case $1 in
        -o) shift; out=$1 ;;
        -*) ;;
        *) url=$1 ;;
    esac
    shift
done
case $url in
    *latest-linux.yml) cat "$FEED" ;;
    *)
        cat >"$out" <<'APP'
#!/bin/sh
printf 'installed\n' >"$RECORD.args"
printf 'tmp=%s\nextract=%s\n' "${TMPDIR:-}" "${APPIMAGE_EXTRACT_AND_RUN:-}" >"$RECORD.env"
APP
        ;;
esac
EOF
    chmod +x "$bin/curl"
}

@test "the desktop entry, icons, and scheme default come from the desktop-linux group" {
    entry=$dotfiles_root/desktop-linux/.local/share/applications/ai.opencode.desktop
    for line in 'Exec=opencode-rune %U' 'TryExec=opencode-rune' 'Icon=ai.opencode' \
        'MimeType=x-scheme-handler/opencode;'; do
        run grep -qxF "$line" "$entry" || break
    done
    assert_success
    run test -x "$wrapper"
    assert_success
    for size in 32 64 128; do
        run test -f "$dotfiles_root/desktop-linux/.local/share/icons/hicolor/${size}x${size}/apps/ai.opencode.png" || break
    done
    assert_success
    run grep -qx 'x-scheme-handler/opencode=ai.opencode.desktop' \
        "$dotfiles_root/desktop-linux/.config/mimeapps.list"
    assert_success
}

@test "the default launcher hands off to the Rune wrapper" {
    run env HOME="$home" XDG_CONFIG_HOME="$home/.config" PATH="$bin:$PATH" sh "$wrapper"
    assert_failure
    assert_output --partial 'use opencode-rune'
    assert_output --partial 'no AppImage'
}

@test "the launcher execs the AppImage when FUSE 2 is present" {
    fuse_lib=$BATS_TEST_TMPDIR/libfuse.so.2
    : >"$fuse_lib"
    printf '#!/bin/sh\nexit 0\n' >"$bin/fusermount"
    chmod +x "$bin/fusermount"
    launch --user-data-dir=/tmp/profile https://example.invalid/link
    assert_success
    run cat "$record.args"
    assert_output "--no-sandbox
--user-data-dir=/tmp/profile
https://example.invalid/link"
    run grep -qx 'extract=' "$record.env"
    assert_success
}

@test "the launcher extracts into the cache when FUSE 2 is absent" {
    launch
    assert_success
    run grep -qx 'extract=1' "$record.env"
    assert_success
    run grep -qx "tmp=$home/.cache/opencode-desktop" "$record.env"
    assert_success
}

@test "a missing AppImage is installed from the feed after its checksum matches" {
    rm -f "$appimage"
    feed=$BATS_TEST_TMPDIR/feed.yml
    sha=$(printf fake-digest | base64 | tr -d '\n')
    cat >"$feed" <<EOF
files:
  - url: https://example.invalid/opencode-desktop-linux-$arch.AppImage
    sha512: $sha
    size: 1
version: 9.9.9
EOF
    curl_stub
    printf '#!/bin/sh\nprintf fake-digest\n' >"$bin/openssl"
    chmod +x "$bin/openssl"
    fuse_lib=$BATS_TEST_TMPDIR/libfuse.so.2
    : >"$fuse_lib"
    printf '#!/bin/sh\nexit 0\n' >"$bin/fusermount"
    chmod +x "$bin/fusermount"

    run env HOME="$home" XDG_CACHE_HOME="$home/.cache" RECORD="$record" FEED="$feed" \
        PATH="$bin:$PATH" OPENCODE_FUSE_LIB="$fuse_lib" OPENCODE_DESKTOP_ALLOW=1 sh "$wrapper"
    assert_success
    run test -x "$appimage"
    assert_success
    run cat "$record.args"
    assert_output "installed"
}

@test "a checksum mismatch installs nothing" {
    rm -f "$appimage"
    feed=$BATS_TEST_TMPDIR/feed.yml
    cat >"$feed" <<EOF
files:
  - url: https://example.invalid/opencode-desktop-linux-$arch.AppImage
    sha512: AAAA
    size: 1
version: 9.9.9
EOF
    curl_stub
    printf '#!/bin/sh\nprintf fake-digest\n' >"$bin/openssl"
    chmod +x "$bin/openssl"

    run env HOME="$home" XDG_CACHE_HOME="$home/.cache" RECORD="$record" FEED="$feed" \
        PATH="$bin:$PATH" OPENCODE_DESKTOP_ALLOW=1 sh "$wrapper"
    assert_failure
    assert_output --partial 'checksum mismatch'
    run test -e "$appimage"
    assert_failure
}

@test "the launcher seeds the remote server into a fresh desktop store" {
    require_python
    seed_password
    remote_url=https://example.test
    launch
    assert_success

    db=$home/.config/ai.opencode.desktop/drafts.sqlite
    run python3 - "$db" "$home" <<'PY'
import hashlib, json, os, sqlite3, sys

con = sqlite3.connect(sys.argv[1])

def get(key):
    row = con.execute(
        "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = ?", (key,)
    ).fetchone()
    return json.loads(row[0])

server = get("server")
layout = get("layout")
assert len(server["list"]) == 1, server
entry = server["list"][0]
assert entry["http"]["url"] == "https://example.test", entry
assert entry["http"]["password"] == "secret", entry
assert layout["home"]["selection"]["server"] == "https://example.test", layout
project = hashlib.sha1(("directory:" + os.path.realpath(sys.argv[2])).encode()).hexdigest()
assert server["usedProjectIDs"]["https://example.test"] == [project], server
assert server["lastProjectID"]["https://example.test"] == project, server
assert con.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'state'").fetchone()
assert "20260906234220_state" in [row[0] for row in con.execute("SELECT id FROM migration")]
PY
    assert_success

    run stat -c '%a' "$home/.config/ai.opencode.desktop" "$db"
    assert_output "700
600"
    run cat "$record.args"
    assert_output "--no-sandbox"
}

@test "the seed keeps a selected home directory and clears a stale one" {
    require_python
    seed_password
    remote_url=https://example.test
    launch
    assert_success

    db=$home/.config/ai.opencode.desktop/drafts.sqlite
    python3 - "$db" "$home" <<'PY'
import json, os, sqlite3, sys

con = sqlite3.connect(sys.argv[1])
row = con.execute(
    "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = 'layout'"
).fetchone()[0]
layout = json.loads(row)
layout["home"]["selection"] = {"server": "https://example.test", "directory": os.path.realpath(sys.argv[2])}
con.execute(
    "UPDATE state SET value = ? WHERE name = 'opencode.global.dat' AND key = 'layout'",
    (json.dumps(layout),),
)
con.commit()
PY

    launch
    assert_success
    run python3 - "$db" "$home" <<'PY'
import json, os, sqlite3, sys

con = sqlite3.connect(sys.argv[1])
row = con.execute(
    "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = 'layout'"
).fetchone()[0]
selection = json.loads(row)["home"]["selection"]
assert selection == {"server": "https://example.test", "directory": os.path.realpath(sys.argv[2])}, selection
PY
    assert_success

    python3 - "$db" <<'PY'
import json, sqlite3, sys

con = sqlite3.connect(sys.argv[1])
row = con.execute(
    "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = 'layout'"
).fetchone()[0]
layout = json.loads(row)
layout["home"]["selection"] = {"server": "https://example.test", "directory": "/stale/project"}
con.execute(
    "UPDATE state SET value = ? WHERE name = 'opencode.global.dat' AND key = 'layout'",
    (json.dumps(layout),),
)
con.commit()
PY

    launch
    assert_success
    run python3 - "$db" <<'PY'
import json, sqlite3, sys

con = sqlite3.connect(sys.argv[1])
row = con.execute(
    "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = 'layout'"
).fetchone()[0]
selection = json.loads(row)["home"]["selection"]
assert selection == {"server": "https://example.test"}, selection
PY
    assert_success
}

@test "the launcher seeds both servers from their password files and keeps the coding default" {
    require_python
    seed_password
    seed_assistant_password
    launch
    assert_success

    db=$home/.config/ai.opencode.desktop/drafts.sqlite
    run python3 - "$db" "$home" <<'PY'
import hashlib, json, os, sqlite3, sys

con = sqlite3.connect(sys.argv[1])

def get(key):
    row = con.execute(
        "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = ?", (key,)
    ).fetchone()
    return json.loads(row[0])

server = get("server")
layout = get("layout")
entries = {entry["http"]["url"]: entry for entry in server["list"]}
agent = "https://agent.stonecat-jazz.ts.net"
assistant = "https://assistant.stonecat-jazz.ts.net"
assert list(entries) == [agent, assistant], server
assert entries[agent]["http"]["password"] == "secret", entries
assert entries[agent]["displayName"] == "smortress", entries
assert entries[assistant]["http"]["password"] == "assistant-secret", entries
assert entries[assistant]["displayName"] == "assistant", entries
assert layout["home"]["selection"]["server"] == agent, layout
agent_project = hashlib.sha1(("directory:" + os.path.realpath(sys.argv[2])).encode()).hexdigest()
assistant_project = hashlib.sha1(b"directory:/opt/data").hexdigest()
assert server["usedProjectIDs"][agent] == [agent_project], server
assert server["usedProjectIDs"][assistant] == [assistant_project], server
assert server["lastProjectID"][agent] == agent_project, server
assert server["lastProjectID"][assistant] == assistant_project, server
PY
    assert_success
}

@test "an assistant password alone seeds and selects the assistant" {
    require_python
    seed_assistant_password
    launch
    assert_success

    db=$home/.config/ai.opencode.desktop/drafts.sqlite
    run python3 - "$db" <<'PY'
import json, sqlite3, sys

con = sqlite3.connect(sys.argv[1])

def get(key):
    row = con.execute(
        "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = ?", (key,)
    ).fetchone()
    return json.loads(row[0])

server = get("server")
layout = get("layout")
assert len(server["list"]) == 1, server
entry = server["list"][0]
assert entry["http"]["url"] == "https://assistant.stonecat-jazz.ts.net", entry
assert entry["http"]["password"] == "assistant-secret", entry
assert layout["home"]["selection"]["server"] == "https://assistant.stonecat-jazz.ts.net", layout
PY
    assert_success
}

@test "the seed restores the remote default after a local choice and follows a password rotation" {
    require_python
    seed_password
    remote_url=https://example.test
    launch
    assert_success

    db=$home/.config/ai.opencode.desktop/drafts.sqlite
    python3 - "$db" <<'PY'
import json, sqlite3, sys

con = sqlite3.connect(sys.argv[1])
row = con.execute(
    "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = 'layout'"
).fetchone()[0]
layout = json.loads(row)
layout["home"]["selection"]["server"] = "sidecar"
con.execute(
    "UPDATE state SET value = ? WHERE name = 'opencode.global.dat' AND key = 'layout'",
    (json.dumps(layout),),
)
con.commit()
PY
    printf 'rotated\n' >"$home/.config/opencode/remote-password"

    launch
    assert_success

    run python3 - "$db" <<'PY'
import json, sqlite3, sys

con = sqlite3.connect(sys.argv[1])

def get(key):
    row = con.execute(
        "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = ?", (key,)
    ).fetchone()
    return json.loads(row[0])

server = get("server")
layout = get("layout")
assert len(server["list"]) == 1, server
assert server["list"][0]["http"]["password"] == "rotated", server
assert layout["home"]["selection"]["server"] == "https://example.test", layout
PY
    assert_success
}

@test "the seed leaves another remote the user selected alone" {
    require_python
    seed_password
    remote_url=https://example.test
    launch
    assert_success

    db=$home/.config/ai.opencode.desktop/drafts.sqlite
    python3 - "$db" <<'PY'
import json, sqlite3, sys

con = sqlite3.connect(sys.argv[1])
row = con.execute(
    "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = 'server'"
).fetchone()[0]
server = json.loads(row)
server["list"].append({"type": "http", "http": {"url": "https://other.test"}})
con.execute(
    "UPDATE state SET value = ? WHERE name = 'opencode.global.dat' AND key = 'server'",
    (json.dumps(server),),
)
row = con.execute(
    "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = 'layout'"
).fetchone()[0]
layout = json.loads(row)
layout["home"]["selection"]["server"] = "https://other.test"
con.execute(
    "UPDATE state SET value = ? WHERE name = 'opencode.global.dat' AND key = 'layout'",
    (json.dumps(layout),),
)
con.commit()
PY

    launch
    assert_success

    run python3 - "$db" <<'PY'
import json, sqlite3, sys

con = sqlite3.connect(sys.argv[1])

def get(key):
    row = con.execute(
        "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = ?", (key,)
    ).fetchone()
    return json.loads(row[0])

server = get("server")
layout = get("layout")
assert [entry["http"]["url"] for entry in server["list"]] == [
    "https://example.test",
    "https://other.test",
], server
assert layout["home"]["selection"]["server"] == "https://other.test", layout
PY
    assert_success
}

@test "the seed supersedes the retired opencode server url" {
    require_python
    seed_password
    remote_url=https://opencode.stonecat-jazz.ts.net
    launch
    assert_success

    db=$home/.config/ai.opencode.desktop/drafts.sqlite
    remote_url=https://agent.stonecat-jazz.ts.net
    launch
    assert_success

    run python3 - "$db" <<'PY'
import json, sqlite3, sys

con = sqlite3.connect(sys.argv[1])

def get(key):
    row = con.execute(
        "SELECT value FROM state WHERE name = 'opencode.global.dat' AND key = ?", (key,)
    ).fetchone()
    return json.loads(row[0])

server = get("server")
layout = get("layout")
assert [entry["http"]["url"] for entry in server["list"]] == [
    "https://agent.stonecat-jazz.ts.net",
], server
assert server["list"][0]["http"]["password"] == "secret", server
assert layout["home"]["selection"]["server"] == "https://agent.stonecat-jazz.ts.net", layout
PY
    assert_success
}

@test "the launcher does not seed a store a running app holds" {
    require_python
    seed_password
    mkdir -p "$home/.config/ai.opencode.desktop"
    ln -s "host-$$" "$home/.config/ai.opencode.desktop/SingletonLock"

    launch
    assert_success
    run test ! -e "$home/.config/ai.opencode.desktop/drafts.sqlite"
    assert_success
    run cat "$record.args"
    assert_output "--no-sandbox"
}

@test "no password leaves the desktop store alone" {
    remote_url=https://example.test
    launch
    assert_success
    run test ! -e "$home/.config/ai.opencode.desktop/drafts.sqlite"
    assert_success
}

@test "the server hostname and a legacy store both skip the seed" {
    require_python
    seed_password
    remote_url=https://example.test

    fake_smortress
    launch
    assert_success
    run test ! -e "$home/.config/ai.opencode.desktop/drafts.sqlite"
    assert_success
    fake_host

    mkdir -p "$home/.config/ai.opencode.desktop"
    : >"$home/.config/ai.opencode.desktop/opencode.global.dat"
    launch
    assert_success
    run test ! -e "$home/.config/ai.opencode.desktop/drafts.sqlite"
    assert_success
}

@test "the launcher leaves the CLI database alone" {
    require_python
    seed_password
    data=$home/.config/ai.opencode.desktop
    mkdir -p "$data"
    python3 - "$data/drafts.sqlite" <<'PY'
import sqlite3, sys

con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE session (id text)")
con.commit()
PY

    launch
    assert_success
    run python3 - "$data/drafts.sqlite" <<'PY'
import sqlite3, sys

con = sqlite3.connect(sys.argv[1])
assert con.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'session'").fetchone()
assert not con.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'state'").fetchone()
PY
    assert_success
}

@test "the desktop launcher and seed create owner-only state" {
    run grep -qxF 'umask 077' "$dotfiles_root/desktop-linux/.local/bin/opencode-desktop"
    assert_success
    run grep -qxF 'os.umask(0o077)' "$dotfiles_root/desktop-linux/.local/bin/opencode-desktop-seed"
    assert_success
}
