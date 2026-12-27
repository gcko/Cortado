#!/bin/bash
# ABOUTME: cortado setup, update, uninstall and help: setup points Claude Code at
# ABOUTME: the copy it runs from (the stable opt path on Homebrew), update runs the
# ABOUTME: installed copy's verified --update against a fake release, and uninstall
# ABOUTME: restores the previous statusLine. Run with: /bin/bash tests/test_cortado_lifecycle.sh

umask 077
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$REPO_ROOT/tests/lib/assert.sh" indented

TEST_BASE=$(mktemp -d) || exit 1
trap 'rm -rf "$TEST_BASE"' EXIT
TEST_BASE=$(cd "$TEST_BASE" && pwd -P) || exit 1
REPO_PHYS=$(cd "$REPO_ROOT" && pwd -P) || exit 1
BASE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
for tool in jq bc; do
    tool_path=$(command -v "$tool") || continue
    BASE_PATH="${tool_path%/*}:$BASE_PATH"
done
FAKE_BIN="$TEST_BASE/bin"
mkdir -p "$FAKE_BIN" || exit 1

# quoted <path>: the command text the installer writes for a path.
quoted() { jq -nr --arg path "$1" '$path | @sh'; }

# new_case: a fresh HOME and config directory (with spaces in their paths).
new_case() {
    root=$(mktemp -d "$TEST_BASE/case.XXXXXX") || exit 1
    home="$root/my home"
    cfg="$root/claude config"
    mkdir -p "$home" || exit 1
    settings="$cfg/settings.json"
    manifest="$cfg/.cortado-backup/manifest.json"
    cmd="$home/.local/bin/cortado"
    runtime="$cfg/cortado"
    : > "$root/curl-calls"
}

# run <script> <args...>: run a cortado script in the sandbox; stdin from $STDIN_TEXT.
# RUN_PATH replaces the PATH and RUN_FIXTURE the release the fake curl serves.
run() {
    local script="$1"
    shift
    out=$(printf '%b' "${STDIN_TEXT:-}" | HOME="$home" CLAUDE_CONFIG_DIR="$cfg" CACHE_DIR="$cfg/cortado-cache" \
        TMPDIR="$root" PATH="${RUN_PATH:-$FAKE_BIN:$BASE_PATH}" CURL_CALLS="$root/curl-calls" \
        FIXTURE="${RUN_FIXTURE:-$TEST_BASE/release}" /bin/bash "$script" "$@" 2>&1)
    status=$?
}

install_sandbox() {
    out=$(HOME="$home" CLAUDE_CONFIG_DIR="$cfg" CACHE_DIR="$cfg/cortado-cache" PATH="$BASE_PATH" \
        /bin/bash "$REPO_ROOT/install.sh" --minimal --skip-update-check --no-color --no-emoji 2>&1 < /dev/null)
    install_status=$?
}

others() { jq -cS 'del(.statusLine)' "$1" 2>/dev/null; }
link_text() { if [ -L "$1" ]; then readlink "$1"; else printf 'not a link'; fi; }
statusline() { jq -cS '.statusLine' "$1" 2>/dev/null; }
# tree_state <dir>: every path under <dir>, with link text and file checksums.
# Portable: GNU diff -r follows links and fails on dangling or looping ones.
tree_state() {
    (cd "$1" && find . | LC_ALL=C sort | while IFS= read -r p; do
        if [ -L "$p" ]; then printf '%s -> %s\n' "$p" "$(readlink "$p")"
        elif [ -f "$p" ]; then printf '%s %s\n' "$p" "$(cksum < "$p")"
        else printf '%s/\n' "$p"; fi
    done)
}
leftovers() { find "$cfg" -maxdepth 2 \( -name '.settings.*' -o -name 'snapshot.*' -o -name '*.backup.*' \
    -o -name '.cortado-runtime.*' -o -name '.cortado-previous.*' -o -name '.cortado-update.lock' \) 2>/dev/null; }

# A curl that records every call, serves one fake release, and never touches the network.
cat > "$FAKE_BIN/curl" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$CURL_CALLS"
while [ "$#" -gt 0 ]; do
    case "$1" in
        https://*) url="$1" ;;
        -o) output="$2"; shift ;;
    esac
    shift
done
case "$url" in
    https://api.github.com/*) printf '%s\n200\n' '{"tag_name":"v99.0.0"}' ;;
    */v99.0.0/SHA256SUMS) cp "$FIXTURE/SHA256SUMS" "$output" ;;
    */v99.0.0/Cortado-source.zip) cp "$FIXTURE/Cortado-source.zip" "$output" ;;
    *) exit 22 ;;
esac
STUB
chmod +x "$FAKE_BIN/curl"

echo "=== cortado setup ==="
SELF="$REPO_PHYS/cortado.sh"
SELF_CMD=$(quoted "$SELF")
ours="{\"command\":$(jq -n --arg c "$SELF_CMD" '$c'),\"type\":\"command\"}"

# --- a missing settings.json is created ----------------------------------------
new_case
run "$REPO_ROOT/cortado.sh" setup
assert_eq 'setup with no settings.json exits 0' 0 "$status"
assert_eq 'setup with no settings.json writes statusLine to this copy' "$ours" "$(statusline "$settings")"
assert_eq 'setup with no settings.json writes nothing else' '{}' "$(others "$settings")"
assert_match 'setup writes settings.json owner-only' '^-rw-------' "$(ls -l "$settings")"
assert_contains 'setup says what Claude Code now runs' "Claude Code now runs $SELF" "$out"
assert_rc 'setup with no previous statusLine writes no backup' 1 test -e "$manifest"
assert_empty 'setup leaves no staging files' "$(leftovers)"

# --- an empty object ------------------------------------------------------------
new_case
mkdir -p "$cfg" && printf '{}\n' > "$settings"
run "$REPO_ROOT/cortado.sh" setup
assert_eq 'setup with an empty settings.json exits 0' 0 "$status"
assert_eq 'setup with an empty settings.json adds statusLine' "$ours" "$(statusline "$settings")"
assert_eq 'setup with an empty settings.json adds nothing else' '{}' "$(others "$settings")"

# --- an existing settings.json: every other key kept, the old statusLine backed up
new_case
mkdir -p "$cfg"
previous='{"command":"echo previous line","padding":2,"type":"command"}'
printf '%s\n' "{\"model\":\"opus\",\"hooks\":{\"Stop\":[{\"x\":1}]},\"statusLine\":$previous,\"env\":{\"A\":\"b\"}}" > "$settings"
before_others=$(others "$settings")
run "$REPO_ROOT/cortado.sh" setup
assert_eq 'setup over an existing statusLine exits 0' 0 "$status"
assert_eq 'setup replaces statusLine' "$ours" "$(statusline "$settings")"
assert_eq 'setup preserves every other key' "$before_others" "$(others "$settings")"
assert_eq 'setup backs up the previous statusLine in the installer manifest' "$previous" \
    "$(jq -cS '.settings_statusline' "$manifest" 2>/dev/null)"
assert_eq 'the backup lists no files' '[]' "$(jq -c '.files' "$manifest" 2>/dev/null)"
assert_empty 'setup leaves no staging or snapshot files' "$(leftovers)"

# Twice: the second run changes nothing.
cp "$settings" "$root/settings.once"
cp "$manifest" "$root/manifest.once"
inode_once=$(ls -i "$settings" | awk '{print $1}')
run "$REPO_ROOT/cortado.sh" setup
assert_eq 'a second setup does not rewrite settings.json' "$inode_once" "$(ls -i "$settings" | awk '{print $1}')"
assert_eq 'a second setup exits 0' 0 "$status"
assert_rc 'a second setup leaves settings.json byte for byte' 0 cmp -s "$root/settings.once" "$settings"
assert_rc 'a second setup leaves the backup alone' 0 cmp -s "$root/manifest.once" "$manifest"
assert_contains 'a second setup says nothing changed' "Claude Code already runs $SELF" "$out"

# The installer's --uninstall restores the statusLine setup backed up.
STDIN_TEXT='1\nn\n' run "$REPO_ROOT/install.sh" --uninstall --no-color --no-emoji
assert_eq 'uninstall after setup exits 0' 0 "$status"
assert_eq 'uninstall after setup restores the previous statusLine' "$previous" "$(statusline "$settings")"
assert_eq 'uninstall after setup keeps every other key' "$before_others" "$(others "$settings")"

# A line set since the backup was made is the one to restore, as after a
# reinstall. The older backup stays, readable, beside it.
new_case
mkdir -p "$cfg/.cortado-backup"
printf '%s\n' '{"timestamp":"t","files":[],"settings_statusline":{"type":"command","command":"first"}}' > "$manifest"
printf '%s\n' '{"statusLine":{"type":"command","command":"second"}}' > "$settings"
cp "$manifest" "$root/manifest.before"
run "$REPO_ROOT/cortado.sh" setup
assert_eq 'setup with an existing backup exits 0' 0 "$status"
assert_eq 'setup backs up a line set since the last backup' second "$(jq -r .settings_statusline.command "$manifest")"
assert_rc 'setup keeps the older backup' 0 cmp -s "$root/manifest.before" "$cfg"/.cortado-backup/snapshot.*/earlier-manifest.json
assert_contains 'setup says where the older backup is' /earlier-manifest.json "$out"
assert_eq 'setup with an existing backup still points Claude Code here' "$ours" "$(statusline "$settings")"

# A line that runs Cortado, or one already backed up, leaves the backup alone. One
# of the user's own that calls Cortado is copied into the backup folder.
for line in /old/copy/cortado.sh first 'timeout 5 /old/copy/cortado.sh'; do
    printf '{"statusLine":{"type":"command","command":"%s"}}\n' "$line" > "$settings"
    cp "$root/manifest.before" "$manifest" && rm -rf "$cfg"/.cortado-backup/snapshot.* || exit 1
    run "$REPO_ROOT/cortado.sh" setup
    assert_eq "setup over '$line' exits 0" 0 "$status"
    assert_rc "setup over '$line' keeps the backup" 0 cmp -s "$root/manifest.before" "$manifest"
    kept=$(cat "$cfg"/.cortado-backup/snapshot.*/manifest.json 2>/dev/null | jq -r .settings_statusline.command)
    case "$line" in first) want="" ;; *) want="$line" ;; esac
    assert_eq "setup over '$line' copies only a line that is not saved yet" "$want" "$kept"
done

# The same with no backup yet: such a line is not the one to restore.
new_case
mkdir -p "$cfg" && printf '%s\n' '{"statusLine":{"type":"command","command":"timeout 5 /old/copy/cortado.sh"}}' > "$settings"
run "$REPO_ROOT/cortado.sh" setup
assert_rc 'setup over a line that calls Cortado makes no restore point' 1 test -e "$manifest"
assert_eq 'setup over a line that calls Cortado keeps a copy of it' 'timeout 5 /old/copy/cortado.sh' \
    "$(cat "$cfg"/.cortado-backup/snapshot.*/manifest.json 2>/dev/null | jq -r .settings_statusline.command)"

# A script of the user's own is not Cortado because of its name.
new_case
mkdir -p "$cfg" "$root/tools" && printf '#!/bin/sh\n' > "$root/tools/cortado.sh" || exit 1
jq -n --arg c "$(quoted "$root/tools/cortado.sh")" '{statusLine: {type: "command", command: $c}}' > "$settings"
run "$REPO_ROOT/cortado.sh" setup
assert_eq "setup backs up a line that runs the user's own cortado.sh" "$(quoted "$root/tools/cortado.sh")" \
    "$(jq -r .settings_statusline.command "$manifest" 2>/dev/null)"

# A settings.json that cannot be replaced puts the older backup back, or leaves
# none when there was none.
new_case
mkdir -p "$cfg/.cortado-backup"
printf '%s\n' '{"timestamp":"t","files":[],"settings_statusline":{"type":"command","command":"first"}}' > "$manifest"
printf '%s\n' '{"statusLine":{"type":"command","command":"third"}}' > "$settings"
cp -R "$cfg" "$root/cfg.before" || exit 1
mkdir "$root/mv-bin" || exit 1
cat > "$root/mv-bin/mv" <<'STUB'
#!/bin/bash
case "$*" in *'/.settings.'*) exit 1 ;; esac
exec /bin/mv "$@"
STUB
chmod +x "$root/mv-bin/mv"
RUN_PATH="$root/mv-bin:$BASE_PATH" run "$REPO_ROOT/cortado.sh" setup
assert_eq 'setup that cannot write settings.json exits 1' 1 "$status"
assert_rc 'setup that cannot write settings.json changes nothing, the backup included' 0 \
    diff -r -x cortado-cache "$root/cfg.before" "$cfg"
rm -r "$cfg/.cortado-backup" || exit 1
RUN_PATH="$root/mv-bin:$BASE_PATH" run "$REPO_ROOT/cortado.sh" setup
assert_eq 'a first setup that cannot write settings.json exits 1' 1 "$status"
assert_rc 'a first setup that cannot write settings.json leaves no backup' 1 test -e "$cfg/.cortado-backup"

# --- settings.json it cannot use: refused, nothing changed -----------------------
for shape in garbage two-docs array string directory; do
    new_case
    mkdir -p "$cfg"
    case "$shape" in
        garbage) printf '%s\n' '{"statusLine": oops' > "$settings" ;;
        two-docs) printf '%s\n' '{} {}' > "$settings" ;;
        array) printf '%s\n' '[]' > "$settings" ;;
        string) printf '%s\n' '"x"' > "$settings" ;;
        directory) mkdir "$settings" ;;
    esac
    printf '%s\n' '{"timestamp":"t","files":[],"settings_statusline":null}' > "$root/no-manifest"
    cp -R "$cfg" "$root/cfg.before"
    run "$REPO_ROOT/cortado.sh" setup
    assert_eq "setup refuses a $shape settings.json" 1 "$status"
    assert_contains "setup says why it refused a $shape settings.json" 'Nothing was changed' "$out"
    assert_rc "setup changes nothing for a $shape settings.json" 0 diff -r "$root/cfg.before" "$cfg"
done

# A FIFO is refused before anything reads it (a read would wait forever).
new_case
mkdir -p "$cfg" && mkfifo "$settings" || exit 1
out=$(HOME="$home" CLAUDE_CONFIG_DIR="$cfg" CACHE_DIR="$cfg/cortado-cache" PATH="$BASE_PATH" \
    perl -e 'alarm 20; exec @ARGV' /bin/bash "$REPO_ROOT/cortado.sh" setup 2>&1 < /dev/null)
status=$?
assert_eq 'setup refuses a FIFO settings.json without waiting on it' 1 "$status"
assert_contains 'setup says a FIFO settings.json is not a regular file' 'is not a regular file. Nothing was changed' "$out"
assert_rc 'setup leaves a FIFO settings.json in place' 0 test -p "$settings"

# --- Homebrew: the stable opt path, never the versioned Cellar path --------------
# brew_layout <opt target version>: a fake prefix with Cellar/cortado/9.9.9 and bin link.
brew_layout() {
    brew="$root/brew"
    keg="$brew/Cellar/cortado/9.9.9"
    mkdir -p "$keg/libexec" "$brew/Cellar/cortado/9.9.8/libexec" "$brew/opt" "$brew/bin" || exit 1
    cp -R "$REPO_ROOT/cortado.sh" "$REPO_ROOT/cortado.conf" "$REPO_ROOT/VERSION" \
        "$REPO_ROOT/lib" "$REPO_ROOT/modules" "$keg/libexec/" || exit 1
    cp -R "$keg/libexec/." "$brew/Cellar/cortado/9.9.8/libexec/" || exit 1
    [ -z "$1" ] || ln -s "../Cellar/cortado/$1" "$brew/opt/cortado" || exit 1
    ln -s ../Cellar/cortado/9.9.9/libexec/cortado.sh "$brew/bin/cortado" || exit 1
}
for via in bin cellar opt; do
    new_case
    brew_layout 9.9.9
    case "$via" in
        bin) script="$brew/bin/cortado" ;;
        cellar) script="$keg/libexec/cortado.sh" ;;
        opt) script="$brew/opt/cortado/libexec/cortado.sh" ;;
    esac
    run "$script" setup
    assert_eq "Homebrew setup through $via exits 0" 0 "$status"
    assert_eq "Homebrew setup through $via writes the opt path" \
        "$(quoted "$brew/opt/cortado/libexec/cortado.sh")" "$(jq -r '.statusLine.command' "$settings" 2>/dev/null)"
    assert_not_contains "Homebrew setup through $via never writes the Cellar path" 'Cellar' "$(cat "$settings" 2>/dev/null)"
done
for opt in none 9.9.8; do
    new_case
    brew_layout "${opt#none}"
    mkdir -p "$cfg" && printf '%s\n' '{"statusLine":{"type":"command","command":"keep"}}' > "$settings"
    cp -R "$cfg" "$root/cfg.before"
    run "$brew/bin/cortado" setup
    assert_eq "Homebrew setup with opt=$opt refuses" 1 "$status"
    assert_contains "Homebrew setup with opt=$opt names the stable path it needs" "$brew/opt/cortado/libexec/cortado.sh" "$out"
    assert_rc "Homebrew setup with opt=$opt changes nothing" 0 diff -r "$root/cfg.before" "$cfg"
done

echo "=== cortado update ==="
# --- Homebrew: no network, nothing changed ---------------------------------------
new_case
brew_layout 9.9.9
cp -R "$brew" "$root/brew.before"
run "$brew/bin/cortado" update
assert_eq 'Homebrew update exits 1' 1 "$status"
assert_contains 'Homebrew update says to run brew upgrade' 'brew upgrade cortado' "$out"
assert_empty 'Homebrew update makes no request' "$(cat "$root/curl-calls")"
assert_rc 'Homebrew update changes nothing in the prefix' 0 diff -r "$root/brew.before" "$brew"
assert_rc 'Homebrew update creates no config directory' 1 test -e "$cfg"
assert_rc 'Homebrew update creates no cortado command' 1 test -e "$home/.local"

# --- a fake verified release ------------------------------------------------------
release="$TEST_BASE/release"
package="$TEST_BASE/package"
mkdir -p "$release" "$package" || exit 1
cp -R "$REPO_ROOT/cortado.sh" "$REPO_ROOT/cortado.conf" "$REPO_ROOT/install.sh" \
    "$REPO_ROOT/lib" "$REPO_ROOT/modules" "$package/" || exit 1
printf '%s\n' '# release fixture marker' >> "$package/cortado.sh"
printf '%s\n' '# release fixture marker' >> "$package/install.sh"
printf '%s\n' 99.0.0 > "$package/VERSION"
mkdir -p "$package/docs" "$package/tests" || exit 1
printf 'readme\n' > "$package/README.md"
printf 'doc\n' > "$package/docs/install.md"
printf 'test\n' > "$package/tests/test_x.sh"
fixture_git() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$package" "$@"; }
fixture_git init -q --template= &&
    fixture_git add -A &&
    fixture_git -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
        -c core.hooksPath=/dev/null commit -qm fixture &&
    fixture_git archive --format=zip --prefix=Cortado-99.0.0/ -o "$release/Cortado-source.zip" HEAD || exit 1
if command -v sha256sum >/dev/null; then
    sum=$(sha256sum < "$release/Cortado-source.zip")
else
    sum=$(shasum -a 256 < "$release/Cortado-source.zip")
fi
printf '%s  Cortado-source.zip\n' "${sum%% *}" > "$release/SHA256SUMS"

# --- an installed copy updates itself from the release ----------------------------
new_case
install_sandbox
assert_eq 'the sandbox install completes' 0 "$install_status"
assert_rc 'the installed copy includes install.sh' 0 test -x "$runtime/install.sh"
assert_rc 'the installed install.sh is the shipped one' 0 cmp -s "$REPO_ROOT/install.sh" "$runtime/install.sh"
printf '# retired\n' > "$runtime/modules/zz-retired.sh"
printf 'mine\n' > "$runtime/my-notes.txt"
cp "$runtime/cortado.conf" "$root/conf.before"
cp "$settings" "$root/settings.before"
assert_rc 'the command exists before the update' 0 test -L "$cmd"
link_before="$(ls -id "$cmd" | awk '{print $1}') $(link_text "$cmd")"
run "$cmd" update --no-color --no-emoji
assert_eq 'cortado update exits 0' 0 "$status"
assert_eq 'cortado update leaves a cortado command already in place unchanged' "$link_before" \
    "$(ls -id "$cmd" | awk '{print $1}') $(link_text "$cmd")"
assert_contains 'cortado update says the command is in place' "The cortado command is in place: $cmd" "$out"
assert_contains 'cortado update reports the release' 'Updated to version 99.0.0' "$out"
assert_contains 'cortado update restarts the new installer, which is current' 'Already up to date (99.0.0)' "$out"
assert_contains 'cortado update fetches the checksum for the tag' '/releases/download/v99.0.0/SHA256SUMS' "$(cat "$root/curl-calls")"
assert_eq 'the installed copy is on the release' 99.0.0 "$(tr -d '[:space:]' < "$runtime/VERSION")"
assert_file_contains 'the installed cortado.sh is the release one' '# release fixture marker' "$runtime/cortado.sh"
assert_file_contains 'the installed install.sh is the release one' '# release fixture marker' "$runtime/install.sh"
assert_rc 'cortado.conf carries over' 0 cmp -s "$root/conf.before" "$runtime/cortado.conf"
assert_eq 'files the user added carry over' mine "$(cat "$runtime/my-notes.txt" 2>/dev/null)"
assert_rc 'a module the release dropped is gone' 1 test -e "$runtime/modules/zz-retired.sh"
for extra in README.md docs tests .git; do
    assert_rc "the release's $extra is not copied into the installed copy" 1 test -e "$runtime/$extra"
done
assert_rc 'settings.json is unchanged' 0 cmp -s "$root/settings.before" "$settings"
assert_empty 'the update leaves no backup, staging or lock behind' "$(leftovers)"
assert_eq 'the update leaves nothing beside the config directory' '' \
    "$(find "$root" -maxdepth 1 -name 'claude config.backup.*' -o -maxdepth 1 -name 'cortado-update.*' | head -1)"
run "$cmd" version
assert_eq 'cortado version reads the release' 99.0.0 "$out"
render=$(printf '%s' '{"workspace":{"current_dir":"/tmp"},"model":{"display_name":"Test"}}' |
    HOME="$home" CLAUDE_CONFIG_DIR="$cfg" CACHE_DIR="$cfg/cortado-cache" PATH="$BASE_PATH" bounded_bash "$runtime/cortado.sh" 2>&1)
assert_contains 'the updated copy still renders' 'Test' "$render"

# An older installed copy without install.sh: explained, no request.
new_case
install_sandbox
rm -f "$runtime/install.sh"
run "$cmd" update
assert_eq 'update without install.sh exits 1' 1 "$status"
assert_contains 'update without install.sh says how to get it' './install.sh --update' "$out"
assert_empty 'update without install.sh makes no request' "$(cat "$root/curl-calls")"

# A copy installed before install.sh rode along, on the current release: the
# clone's --update refreshes it so it gains install.sh, keeping cortado.conf.
new_case
install_sandbox
rm -f "$runtime/install.sh"
printf '%s\n' 99.0.0 > "$runtime/VERSION"
cp "$runtime/cortado.conf" "$root/conf.before"
mkdir -p "$root/clone" && cp -R "$package/." "$root/clone/" && rm -rf "$root/clone/.git" || exit 1
run "$root/clone/install.sh" --update --no-color --no-emoji
assert_eq 'a clone update over a current copy without install.sh exits 0' 0 "$status"
assert_file_contains 'the current copy gains the release install.sh' '# release fixture marker' "$runtime/install.sh"
assert_rc 'the refreshed copy keeps cortado.conf' 0 cmp -s "$root/conf.before" "$runtime/cortado.conf"
assert_rc 'the clone is not copied into the installed copy' 1 test -e "$runtime/README.md"

# An installer without lib/statusline-settings.sh stops and names it.
new_case
mkdir -p "$root/partial" && cp -R "$REPO_ROOT/install.sh" "$REPO_ROOT/VERSION" "$REPO_ROOT/lib" "$root/partial/" || exit 1
rm "$root/partial/lib/statusline-settings.sh"
run "$root/partial/install.sh" --update
assert_eq 'an installer without lib/statusline-settings.sh exits 1' 1 "$status"
assert_contains 'an installer without lib/statusline-settings.sh names it' \
    "cannot load $root/partial/lib/statusline-settings.sh" "$out"
assert_empty 'an installer without lib/statusline-settings.sh makes no request' "$(cat "$root/curl-calls")"

# Only display flags pass through.
new_case
install_sandbox
run "$cmd" update --uninstall
assert_eq 'update refuses another installer option' 2 "$status"
assert_empty 'a refused update option makes no request' "$(cat "$root/curl-calls")"
assert_rc 'a refused update option keeps the installed copy' 0 test -f "$runtime/cortado.sh"

echo "=== an update creates the cortado command ==="
# The state a 2.0.0 install is in: an installed copy, and no ~/.local/bin/cortado.
# no_command: install the current copy, then remove the command it made.
no_command() {
    new_case
    install_sandbox
    [ "$install_status" -eq 0 ] || exit 1
    rm -f "$cmd"
}
# shellcheck disable=SC2016 # The installer prints this line unexpanded.
PATH_LINE='export PATH="$HOME/.local/bin:$PATH"'
# A clone (no .git) of the release: current, so its --update only checks and refreshes.
clone="$TEST_BASE/clone"
mkdir -p "$clone" && cp -R "$package/." "$clone/" && rm -rf "$clone/.git" || exit 1

# --- cortado update, from a copy without the command -------------------------------
no_command
run "$runtime/cortado.sh" update --no-color --no-emoji
assert_eq 'cortado update without the command exits 0' 0 "$status"
assert_contains 'cortado update without the command updates' 'Updated to version 99.0.0' "$out"
assert_eq 'cortado update creates the command, linked to the installed copy' "$runtime/cortado.sh" "$(link_text "$cmd")"
assert_contains 'cortado update says it created the command' "Created the cortado command: $cmd" "$out"
assert_contains 'off the PATH, cortado update says ~/.local/bin is not on it' "$home/.local/bin is not on your PATH" "$out"
assert_contains 'off the PATH, cortado update prints the line to add' "zsh:  add to ~/.zshrc:   $PATH_LINE" "$out"
assert_eq 'the command runs the updated copy' 99.0.0 \
    "$(HOME="$home" CLAUDE_CONFIG_DIR="$cfg" CACHE_DIR="$cfg/cortado-cache" PATH="$BASE_PATH" "$cmd" version 2>&1)"
assert_match 'the command is created after the update, by the restarted installer' \
    'Updated to version 99.0.0.*Already up to date \(99.0.0\).*Created the cortado command' "$(printf '%s' "$out" | tr '\n' ' ')"

# --- a clone's --update, already current (first run with ~/.local/bin on PATH) -----
# The installed copy is older, so the current installer refreshes it first.
no_command
RUN_PATH="$FAKE_BIN:$home/.local/bin:$BASE_PATH" run "$clone/install.sh" --update --no-color --no-emoji
assert_eq 'a current clone --update without the command exits 0' 0 "$status"
assert_contains 'a current clone --update refreshes the installed copy' "Refreshed the installed Cortado runtime" "$out"
assert_eq 'a current clone --update creates the command for the installed copy' "$runtime/cortado.sh" "$(link_text "$cmd")"
assert_not_contains 'on the PATH, the update prints no PATH advice' 'is not on your PATH' "$out"
# Run again, off the PATH this time: already current and already in place.
assert_rc 'the command exists before the second --update' 0 test -L "$cmd"
link_before="$(ls -id "$cmd" | awk '{print $1}') $(link_text "$cmd")"
run "$clone/install.sh" --update --no-color --no-emoji
assert_eq 'a second current --update exits 0' 0 "$status"
assert_contains 'a second current --update is already up to date' 'Already up to date (99.0.0)' "$out"
assert_eq 'a second current --update leaves the command unchanged' "$link_before" \
    "$(ls -id "$cmd" | awk '{print $1}') $(link_text "$cmd")"

# --- a cortado the installer did not make is never replaced ----------------------
no_command
printf '#!/bin/sh\necho mine\n' > "$cmd" && chmod 700 "$cmd"
cp "$cmd" "$root/cmd.before"
run "$runtime/cortado.sh" update --no-color --no-emoji
assert_eq 'cortado update over a foreign cortado exits 0' 0 "$status"
assert_rc 'cortado update leaves a foreign cortado a file' 1 test -L "$cmd"
assert_rc 'cortado update leaves a foreign cortado byte for byte' 0 cmp -s "$root/cmd.before" "$cmd"
assert_contains 'cortado update says it left a foreign cortado' "Left $cmd as it is: it was not made by this installer" "$out"

# --- a failed update leaves no command behind --------------------------------------
bad_release="$TEST_BASE/bad-release"
mkdir -p "$bad_release" && cp "$release/Cortado-source.zip" "$bad_release/" || exit 1
printf '%064d  Cortado-source.zip\n' 0 > "$bad_release/SHA256SUMS"
no_command
RUN_FIXTURE="$bad_release" run "$runtime/cortado.sh" update --no-color --no-emoji
assert_eq 'a cortado update that fails verification exits 1' 1 "$status"
assert_contains 'a failed cortado update says why' 'Checksum mismatch' "$out"
assert_rc 'a failed cortado update creates no command' 1 test -e "$cmd" -o -L "$cmd"
# A current installer whose refresh of the older installed copy fails.
no_command
RUN_FIXTURE="$bad_release" run "$clone/install.sh" --update --no-color --no-emoji
assert_eq 'a current --update whose refresh fails exits 1' 1 "$status"
assert_rc 'a current --update whose refresh fails creates no command' 1 test -e "$cmd" -o -L "$cmd"

# --- only an installed copy that Claude Code runs, and that runs, gets a command ---
# An installed copy whose cortado.sh cannot run.
no_command
cp -R "$package/install.sh" "$package/lib" "$package/modules" "$runtime/" && printf '99.0.0\n' > "$runtime/VERSION" || exit 1
chmod 600 "$runtime/cortado.sh"
run "$clone/install.sh" --update --no-color --no-emoji
assert_eq 'a current --update over a copy that cannot run exits 0' 0 "$status"
assert_rc 'a current --update links no command to a cortado.sh that cannot run' 1 test -e "$cmd" -o -L "$cmd"
# A statusLine that runs something else: no installed copy to link.
no_command
printf '%s\n' '{"statusLine":{"type":"command","command":"echo mine"}}' > "$settings"
run "$clone/install.sh" --update --no-color --no-emoji
assert_eq 'a current --update with another statusLine exits 0' 0 "$status"
assert_rc 'a current --update with another statusLine creates no command' 1 test -e "$cmd" -o -L "$cmd"
# A clone ahead of the release leaves the installed copy, and the command, alone.
no_command
printf '100.0.0\n' > "$clone/VERSION"
run "$clone/install.sh" --update --no-color --no-emoji
assert_eq 'a clone ahead of the release exits 0' 0 "$status"
assert_rc 'a clone ahead of the release creates no command' 1 test -e "$cmd" -o -L "$cmd"
printf '99.0.0\n' > "$clone/VERSION"
# --check-update only checks.
no_command
run "$clone/install.sh" --check-update --no-color --no-emoji
assert_eq 'a current --check-update exits 0' 0 "$status"
assert_rc 'a current --check-update creates no command' 1 test -e "$cmd" -o -L "$cmd"

# --- Homebrew owns its own cortado: an update there creates none ------------------
# A Homebrew keg's installer, current, beside an installed copy Claude Code runs.
no_command
brew_layout 9.9.9
cp "$REPO_ROOT/install.sh" "$keg/libexec/" && printf '99.0.0\n' > "$keg/libexec/VERSION" || exit 1
run "$keg/libexec/install.sh" --update --no-color --no-emoji
assert_eq 'a current Homebrew installer --update exits 0' 0 "$status"
assert_contains 'a current Homebrew installer --update is up to date' 'Already up to date (99.0.0)' "$out"
assert_rc 'a Homebrew installer --update creates no command' 1 test -e "$cmd" -o -L "$cmd"
# Claude Code runs the Homebrew copy through the opt link.
new_case
brew_layout 9.9.9
mkdir -p "$cfg" || exit 1
jq -n --arg c "$(quoted "$brew/opt/cortado/libexec/cortado.sh")" '{statusLine:{type:"command",command:$c}}' > "$settings"
run "$clone/install.sh" --update --no-color --no-emoji
assert_eq 'a current --update for a Homebrew statusLine exits 0' 0 "$status"
assert_rc 'a current --update for a Homebrew statusLine creates no command' 1 test -e "$home/.local"
# The installed copy is a link into Homebrew's keg.
new_case
brew_layout 9.9.9
mkdir -p "$cfg" && ln -s "$brew/opt/cortado/libexec" "$runtime" || exit 1
jq -n --arg c "$(quoted "$runtime/cortado.sh")" '{statusLine:{type:"command",command:$c}}' > "$settings"
run "$clone/install.sh" --update --no-color --no-emoji
assert_eq 'a current --update over a copy linked into Homebrew exits 0' 0 "$status"
assert_rc 'a current --update over a copy linked into Homebrew creates no command' 1 test -e "$home/.local"
# A config directory inside a Homebrew prefix: the installer never refreshes the
# copy there, and links no command to it either.
new_case
cfg="$root/brew/opt/cortado/claude config"
runtime="$cfg/cortado"
settings="$cfg/settings.json"
install_sandbox
[ "$install_status" -eq 0 ] || exit 1
rm -f "$cmd"
run "$clone/install.sh" --update --no-color --no-emoji
assert_eq 'a current --update for a config directory in a Homebrew prefix exits 0' 0 "$status"
assert_rc 'a current --update for a config directory in a Homebrew prefix creates no command' 1 test -e "$cmd" -o -L "$cmd"

echo "=== cortado uninstall ==="
new_case
mkdir -p "$cfg"
printf '%s\n' '{"model":"opus","statusLine":{"type":"command","command":"echo before cortado"}}' > "$settings"
install_sandbox
assert_eq 'install over a previous statusline completes' 0 "$install_status"
assert_rc 'the install made the cortado command' 0 test -L "$cmd"
STDIN_TEXT='1\nn\n' run "$cmd" uninstall --no-color --no-emoji
assert_eq 'cortado uninstall exits 0' 0 "$status"
assert_eq 'cortado uninstall restores the previous statusLine' \
    '{"command":"echo before cortado","type":"command"}' "$(statusline "$settings")"
assert_eq 'cortado uninstall keeps other settings' '{"model":"opus"}' "$(others "$settings")"
assert_rc 'cortado uninstall removes the cortado command' 1 test -L "$cmd"
assert_rc 'cortado uninstall removes the installed copy' 1 test -e "$runtime"
assert_contains 'cortado uninstall says it removed the command' "Removed the cortado command: $cmd" "$out"

new_case
install_sandbox
rm -f "$runtime/install.sh"
run "$cmd" uninstall
assert_eq 'uninstall without install.sh exits 1' 1 "$status"
assert_rc 'uninstall without install.sh keeps the command' 0 test -L "$cmd"

new_case
install_sandbox
run "$cmd" uninstall --update
assert_eq 'uninstall refuses another installer option' 2 "$status"
assert_rc 'a refused uninstall option keeps the installed copy' 0 test -f "$runtime/cortado.sh"

echo "=== review fixes ==="
# run_cfg <unset|dir> <script> <args...>: like run, with CLAUDE_CONFIG_DIR unset or set to <dir>.
run_cfg() {
    local mode="$1" script="$2"
    shift 2
    local envset=(CLAUDE_CONFIG_DIR="$mode")
    [ "$mode" != unset ] || envset=()
    out=$(printf '%b' "${STDIN_TEXT:-}" | env -u CLAUDE_CONFIG_DIR -u CACHE_DIR "${envset[@]}" HOME="$home" \
        TMPDIR="$root" PATH="$FAKE_BIN:$BASE_PATH" CURL_CALLS="$root/curl-calls" FIXTURE="$TEST_BASE/release" \
        /bin/bash "$script" "$@" 2>&1)
    status=$?
}

# pair: copy A installed under $cfg (it owns the cortado command), and a second
# install in the default ~/.claude that every case must leave alone.
pair() {
    new_case
    defcfg="$home/.claude"
    mkdir -p "$defcfg" || exit 1
    printf '%s\n' '{"statusLine":{"type":"command","command":"echo default before"}}' > "$defcfg/settings.json"
    HOME="$home" CLAUDE_CONFIG_DIR="$defcfg" PATH="$BASE_PATH" /bin/bash "$REPO_ROOT/install.sh" --minimal \
        --skip-update-check --no-color --no-emoji < /dev/null > /dev/null 2>&1 || exit 1
    rm -f "$cmd"
    mkdir -p "$cfg" || exit 1
    printf '%s\n' '{"statusLine":{"type":"command","command":"echo A before"}}' > "$settings"
    install_sandbox
    [ "$install_status" -eq 0 ] || exit 1
    rm -rf "$root/default.before"
    cp -pR "$defcfg" "$root/default.before"
}
default_untouched() {
    assert_rc "$1 leaves the other install in ~/.claude untouched" 0 diff -r "$root/default.before" "$defcfg"
}

# 1. update and uninstall act on the copy they run from.
for mode in unset equal; do
    pair
    case "$mode" in
        unset) cfg_arg='unset' ;;
        equal) ln -s "$cfg" "$root/cfg-link"; cfg_arg="$root/cfg-link" ;;
    esac
    run_cfg "$cfg_arg" "$cmd" update --no-color --no-emoji
    assert_eq "update with CLAUDE_CONFIG_DIR $mode exits 0" 0 "$status"
    assert_eq "update with CLAUDE_CONFIG_DIR $mode updates the copy it runs from" 99.0.0 \
        "$(tr -d '[:space:]' < "$runtime/VERSION")"
    assert_rc "update with CLAUDE_CONFIG_DIR $mode replaces the copy as a whole" 1 test -e "$runtime/README.md"
    default_untouched "update with CLAUDE_CONFIG_DIR $mode"
    STDIN_TEXT='1\nn\n' run_cfg "$cfg_arg" "$cmd" uninstall --no-color --no-emoji
    assert_eq "uninstall with CLAUDE_CONFIG_DIR $mode exits 0" 0 "$status"
    assert_rc "uninstall with CLAUDE_CONFIG_DIR $mode removes the copy it runs from" 1 test -e "$runtime"
    assert_eq "uninstall with CLAUDE_CONFIG_DIR $mode restores that copy's statusLine" \
        '{"command":"echo A before","type":"command"}' "$(statusline "$settings")"
    default_untouched "uninstall with CLAUDE_CONFIG_DIR $mode"
done
pair
cp -pR "$cfg" "$root/cfg.before"
for action in update uninstall; do
    STDIN_TEXT='1\nn\n' run_cfg "$defcfg" "$cmd" "$action"
    assert_eq "$action with a different CLAUDE_CONFIG_DIR exits 1" 1 "$status"
    assert_contains "$action with a different CLAUDE_CONFIG_DIR names the copy's directory" "$cfg" "$out"
    assert_contains "$action with a different CLAUDE_CONFIG_DIR names the environment's" "$defcfg" "$out"
    assert_rc "$action with a different CLAUDE_CONFIG_DIR changes nothing in the copy" 0 diff -r "$root/cfg.before" "$cfg"
    default_untouched "$action with a different CLAUDE_CONFIG_DIR"
    assert_rc "$action with a different CLAUDE_CONFIG_DIR keeps the command" 0 test -L "$cmd"
done
assert_empty 'a refused update makes no request' "$(cat "$root/curl-calls")"
# The installed install.sh, run directly against another config directory, refuses too.
for flag in --update --uninstall; do
    STDIN_TEXT='1\nn\n' run_cfg unset "$runtime/install.sh" "$flag" --no-color --no-emoji
    assert_eq "the installed install.sh $flag for another config directory exits 1" 1 "$status"
    assert_contains "the installed install.sh $flag says which config directory it belongs to" "$cfg" "$out"
    assert_rc "the installed install.sh $flag changes nothing in its copy" 0 diff -r "$root/cfg.before" "$cfg"
    default_untouched "the installed install.sh $flag"
done

# A clone or release that happens to sit in a directory named cortado is not an
# installed copy: it updates against CLAUDE_CONFIG_DIR, as ./install.sh does.
new_case
mkdir -p "$root/src/cortado" "$cfg" && cp -R "$package/." "$root/src/cortado/" && rm -rf "$root/src/cortado/.git" || exit 1
run_cfg "$cfg" "$root/src/cortado/cortado.sh" update --no-color --no-emoji
assert_eq 'a release copy named cortado updates against CLAUDE_CONFIG_DIR' 0 "$status"
assert_contains 'a release copy named cortado checks the release' 'Already up to date (99.0.0)' "$out"
assert_rc 'an update with nothing installed creates no cortado command' 1 test -e "$home/.local"

# 2. setup never saves a Cortado command as the statusLine to restore.
new_case
mkdir -p "$cfg" "$root/copyB" && printf '{"model":"x"}\n' > "$settings" || exit 1
cp -R "$REPO_ROOT/cortado.sh" "$REPO_ROOT/cortado.conf" "$REPO_ROOT/VERSION" "$REPO_ROOT/lib" "$REPO_ROOT/modules" "$root/copyB/"
run "$REPO_ROOT/cortado.sh" setup
run "$root/copyB/cortado.sh" setup
assert_eq 'setup from a second copy exits 0' 0 "$status"
assert_rc 'setup from a second copy does not save the first copy as the line to restore' 1 test -e "$manifest"
assert_eq 'setup from a second copy points Claude Code at it' "$(quoted "$root/copyB/cortado.sh")" \
    "$(jq -r '.statusLine.command' "$settings")"

# 3. A linked settings.json stays a link; its target is written in place.
new_case
mkdir -p "$cfg" "$root/dotfiles/claude" || exit 1
printf '%s\n' '{"model":"opus","statusLine":{"type":"command","command":"echo linked"}}' > "$root/dotfiles/claude/settings.json"
ln -s settings.json "$root/dotfiles/claude/alias.json"
ln -s ../dotfiles/claude/alias.json "$cfg/settings.json"
run "$REPO_ROOT/cortado.sh" setup
assert_eq 'setup through a link chain exits 0' 0 "$status"
assert_eq 'setup keeps settings.json a link' ../dotfiles/claude/alias.json "$(readlink "$settings")"
assert_eq 'setup keeps the inner link' settings.json "$(readlink "$root/dotfiles/claude/alias.json")"
assert_eq 'setup writes the linked file' "$ours" "$(statusline "$root/dotfiles/claude/settings.json")"
assert_eq 'setup keeps the other keys of the linked file' '{"model":"opus"}' "$(others "$root/dotfiles/claude/settings.json")"
assert_empty 'setup leaves no staging beside the linked file' "$(find "$root/dotfiles" -name '.settings.*')"
STDIN_TEXT='1\nn\n' run "$REPO_ROOT/install.sh" --uninstall --no-color --no-emoji
assert_eq 'uninstall through a link restores the linked file' '{"command":"echo linked","type":"command"}' \
    "$(statusline "$root/dotfiles/claude/settings.json")"
assert_eq 'uninstall keeps settings.json a link' ../dotfiles/claude/alias.json "$(readlink "$settings")"
for shape in dangling directory loop; do
    new_case
    mkdir -p "$cfg" "$root/elsewhere" || exit 1
    case "$shape" in
        dangling) ln -s "$root/elsewhere/missing.json" "$settings" ;;
        directory) ln -s "$root/elsewhere" "$settings" ;;
        loop) ln -s "$cfg/loop.json" "$settings"; ln -s "$settings" "$cfg/loop.json" ;;
    esac
    before=$(tree_state "$root")
    # Bounded, so a link loop that is followed forever fails instead of hanging.
    out=$(HOME="$home" CLAUDE_CONFIG_DIR="$cfg" PATH="$BASE_PATH" \
        perl -e 'alarm 20; exec @ARGV' /bin/bash "$REPO_ROOT/cortado.sh" setup 2>&1 < /dev/null)
    status=$?
    assert_eq "setup refuses a $shape settings.json link" 1 "$status"
    assert_contains "setup explains a $shape settings.json link" 'Nothing was changed' "$out"
    assert_eq "setup changes nothing for a $shape link" "$before" "$(tree_state "$root")"
done

# 4. Homebrew uninstall restores the statusLine, deletes no files, and points at brew.
new_case
brew_layout 9.9.9
cp "$REPO_ROOT/install.sh" "$keg/libexec/"
mkdir -p "$cfg/cortado" && printf 'other\n' > "$cfg/cortado/keep" && printf 'other\n' > "$cfg/cortado.sh" || exit 1
printf '%s\n' '{"model":"x","statusLine":{"type":"command","command":"echo before brew"}}' > "$settings"
run "$brew/bin/cortado" setup
cp -R "$brew" "$root/brew.before"
# Answers for the installer's menu, so a copy that ran it would delete files.
STDIN_TEXT='1\nn\n' run "$brew/bin/cortado" uninstall
assert_eq 'Homebrew uninstall exits 0' 0 "$status"
assert_eq 'Homebrew uninstall restores the previous statusLine' '{"command":"echo before brew","type":"command"}' \
    "$(statusline "$settings")"
assert_eq 'Homebrew uninstall keeps other settings' '{"model":"x"}' "$(others "$settings")"
assert_rc 'Homebrew uninstall keeps the directory of another install' 0 test -f "$cfg/cortado/keep"
assert_rc 'Homebrew uninstall keeps the cortado.sh of another install' 0 test -f "$cfg/cortado.sh"
assert_rc 'Homebrew uninstall changes nothing in the prefix' 0 diff -r "$root/brew.before" "$brew"
assert_contains 'Homebrew uninstall says to run brew uninstall' 'brew uninstall cortado' "$out"
new_case
brew_layout 9.9.9
mkdir -p "$cfg" && printf '{}\n' > "$settings"
run "$brew/bin/cortado" setup
run "$brew/bin/cortado" uninstall
assert_eq 'Homebrew uninstall with no saved line removes the Cortado statusLine' 'false' "$(jq 'has("statusLine")' "$settings")"
printf '%s\n' '{"statusLine":{"type":"command","command":"echo mine"}}' > "$settings"
run "$brew/bin/cortado" uninstall
assert_eq 'Homebrew uninstall leaves a statusLine that does not run Cortado' '{"command":"echo mine","type":"command"}' \
    "$(statusline "$settings")"
assert_contains 'Homebrew uninstall says it left that statusLine' 'Left statusLine' "$out"

# 5. Uninstall without a backup removes only Cortado's statusLine.
new_case
install_sandbox
printf '%s\n' '{"model":"x","statusLine":{"type":"command","command":"echo mine"}}' > "$settings"
run "$REPO_ROOT/install.sh" --uninstall --no-color --no-emoji
assert_eq 'uninstall keeps a statusLine that does not run Cortado' '{"command":"echo mine","type":"command"}' "$(statusline "$settings")"
assert_contains 'uninstall says it left that statusLine' 'Left statusLine' "$out"
new_case
mkdir -p "$cfg" && printf '%s\n' '{"statusLine":{"type":"command","command":"echo prev"}}' > "$settings"
install_sandbox
printf '%s\n' '{"statusLine":{"type":"command","command":"echo changed since"}}' > "$settings"
STDIN_TEXT='2\n' run "$REPO_ROOT/install.sh" --uninstall --no-color --no-emoji
assert_eq 'uninstall option 2 keeps a statusLine that does not run Cortado' \
    '{"command":"echo changed since","type":"command"}' "$(statusline "$settings")"

# 6. The backup setup writes is owner-only, whatever the umask.
new_case
mkdir -p "$cfg" && printf '%s\n' '{"statusLine":{"type":"command","command":"echo p"}}' > "$settings"
out=$(HOME="$home" CLAUDE_CONFIG_DIR="$cfg" PATH="$BASE_PATH" /bin/bash -c 'umask 022; exec /bin/bash "$@"' _ \
    "$REPO_ROOT/cortado.sh" setup 2>&1)
assert_match 'setup writes its backup owner-only' '^-rw-------' "$(ls -l "$manifest")"

# 7. A manual install under an opt/cortado directory is not Homebrew.
new_case
mkdir -p "$root/opt/cortado" || exit 1
cp -R "$REPO_ROOT/cortado.sh" "$REPO_ROOT/cortado.conf" "$REPO_ROOT/VERSION" "$REPO_ROOT/lib" "$REPO_ROOT/modules" "$root/opt/cortado/"
run "$root/opt/cortado/cortado.sh" update
assert_not_contains 'a manual opt/cortado copy is not called Homebrew' 'brew upgrade' "$out"
assert_contains 'a manual opt/cortado copy gets the ordinary explanation' 'has no install.sh' "$out"

echo "=== uninstall keeps a statusLine that is not Cortado's ==="
# kind_of <command>: how the restore step reads a statusLine with this command.
kind_of() {
    jq -n --arg c "$1" '{statusLine:{type:"command",command:$c}}' > "$root/kind.json"
    kind_of_file "$root/kind.json"
}
kind_of_file() {
    # shellcheck source=lib/statusline-settings.sh disable=SC2016
    HOME="$home" PATH="${KIND_PATH:-$BASE_PATH}" /bin/bash -c \
        '. "$1"; statusline_kind "$2"; printf "%s" "$REPLY"' _ \
        "$REPO_ROOT/lib/statusline-settings.sh" "$1" 2>&1
}
new_case
mkdir -p "$home/.local/bin" "$root/other bin" "$root/brew/bin" || exit 1
ln -s "$cfg/cortado/cortado.sh" "$cmd"
ln -s ../Cellar/cortado/9.9.9/libexec/cortado.sh "$root/brew/bin/cortado"
printf '#!/bin/sh\necho theirs\n' > "$root/other bin/cortado" && chmod +x "$root/other bin/cortado" || exit 1
mkdir "$root/linked bin" && ln -s "$root/other bin/cortado" "$root/linked bin/cortado" || exit 1

# The command text is data: nothing in it may run.
canary="$root/canary"
# expect_kinds <kind>: every command on stdin is read as that kind.
expect_kinds() {
    local line
    while IFS= read -r line; do
        [ -z "$line" ] || assert_eq "read as $1: $line" "$1" "$(kind_of "$line")"
    done
}
# Cortado is all it runs: what the installer, setup and the docs write, in any quoting.
expect_kinds cortado <<LINES
$(quoted "$runtime/cortado.sh")
$(quoted "$root/it's here/cortado/cortado.sh")
/Users/me/.claude/cortado/cortado.sh
~/.claude/cortado/cortado.sh
\$HOME/.claude/cortado/cortado.sh
"\$HOME/.claude/cortado/cortado.sh"
"\$HOME"/.claude/cortado/cortado.sh
\${CLAUDE_CONFIG_DIR}/cortado/cortado.sh
/Users/me/my\\ config/cortado/cortado.sh
/old/place/.claude/cortado.sh
/opt/homebrew/opt/cortado/libexec/cortado.sh
/usr/local/Cellar/cortado/2.2.0/libexec/cortado.sh
bash ~/.claude/cortado/cortado.sh
/bin/sh '/a b/cortado.sh'
~/.local/bin/cortado
"\$HOME/.local/bin/cortado"
$(quoted "$cmd")
$root/brew/bin/cortado
cortado
LINES
# Anything more is someone's own work, whatever it does with Cortado.
expect_kinds mixed <<LINES
timeout 5 ~/.claude/cortado/cortado.sh
nice /x/cortado.sh
nice -n 10 '/a b/cortado.sh'
source /x/cortado.sh
. /x/cortado.sh
env -u FOO /x/cortado.sh
bash -o pipefail /x/cortado.sh
COLUMNS=120 /x/cortado.sh
/x/cortado.sh 2>/dev/null
/x/cortado.sh --flag
/x/cortado.sh | tr a b
~/bin/mine || /x/cortado.sh
/x/cortado.sh; ~/bin/mine
i=\$(cat); a=\$(echo "\$i" | npx ccusage statusline); b=\$(echo "\$i" | /x/cortado.sh); echo "\$a | \$b"
printf '%s' "\$(/x/cortado.sh)"
bash -c '/x/cortado.sh; ~/bin/mine'
npx ccusage statusline # was | ~/.claude/cortado/cortado.sh
~/bin/mine --base /x/cortado.sh
A=/x/cortado.sh
"\$(touch $canary)/cortado.sh"
timeout 5 cortado
cortado | tr a b
~/.local/bin/cortado 2>/dev/null
echo "\$(cortado)"
LINES
expect_kinds other <<LINES
echo mine
~/.claude/statusline.sh
~/bin/with-cortado.sh
~/bin/cortado.sh.bak
~/cortado/statusline.sh
~/bin/mine --dir ~/cortado
~/.claude/barista/barista.sh
/opt/homebrew/opt/barista/libexec/barista.sh
$(quoted "$root/other bin/cortado")
$(quoted "$root/linked bin/cortado")
$root/missing/cortado
touch $canary
LINES
# The word is read as the shell reads it, so that the file it names is found.
word_of() {
    jq -n --arg c "$1" '{statusLine:{type:"command",command:$c}}' > "$root/kind.json"
    # shellcheck disable=SC2016
    HOME="$home" PATH="$BASE_PATH" /bin/bash -c \
        '. "$1"; statusline_kind "$2"; printf "%s" "$_STATUSLINE_WORD"' _ "$REPO_ROOT/lib/statusline-settings.sh" "$root/kind.json" 2>&1
}
while IFS= read -r line; do
    assert_eq "the word in $line" "$(eval "printf %s $line")" "$(word_of "$line")"
    assert_eq "the word in a longer line, timeout 5 $line" "$(eval "printf %s $line")" "$(word_of "timeout 5 $line")"
done <<'LINES'
/plain/cortado.sh
'/it'\''s here/cortado.sh'
"/it's here/cortado.sh"
/it\'s\ here/cortado.sh
/"it's"' 'here/cortado.sh
"/say \"hi\"/cortado.sh"
'/say "hi"/cortado.sh'
"/a\\b/cortado.sh"
'/a\b/cortado.sh'
"/a\b/cortado.sh"
/a\\b/cortado.sh
"/a\$b\`c/cortado.sh"
LINES

assert_eq 'two lines are two commands' mixed "$(kind_of $'bash\n/x/cortado.sh')"
assert_rc 'reading a command never runs it' 1 test -e "$canary"
assert_eq 'a cortado found on PATH that is another program is not Cortado' other \
    "$(KIND_PATH="$root/other bin:$BASE_PATH" kind_of cortado)"
# A pathological command ends in an answer, not in a hang.
assert_eq 'a very long command is read' other "$(kind_of "$(printf 'a=1 %.0s' $(seq 1 4000))mine")"

while IFS='|' read -r want body; do
    printf '%s\n' "$body" > "$root/kind.json"
    assert_eq "a settings.json of ${body:-nothing} is read as $want" "$want" "$(kind_of_file "$root/kind.json")"
done <<'LINES'
none|{}
none|{"statusLine":null}
other|{"statusLine":"/x/cortado.sh"}
other|{"statusLine":false}
other|{"statusLine":["/x/cortado.sh"]}
other|{"statusLine":{}}
other|{"statusLine":{"type":"command","command":7}}
other|{"statusLine":{"type":"text","text":"hi"}}
unreadable|
unreadable|{"statusLine":
unreadable|["x"]
unreadable|{} {}
LINES
assert_eq 'no settings.json is read as none' none "$(kind_of_file "$root/absent.json")"

# backed_up_case <current settings.json text>: an install to uninstall, with
# "echo first" saved from before Cortado.
first='{"command":"echo first","padding":1,"type":"command"}'
backed_up_case() {
    new_case
    mkdir -p "$runtime" "$cfg/.cortado-backup" "${cmd%/*}" || exit 1
    cp "$REPO_ROOT/cortado.sh" "$runtime/" || exit 1
    ln -s "$runtime/cortado.sh" "$cmd"
    printf '{"timestamp":"t","files":[],"settings_statusline":%s}\n' "${SAVED:-$first}" > "$manifest"
    printf '%s\n' "$1" > "$settings"
    cp "$manifest" "$root/manifest.before"
}
restore() { STDIN_TEXT="${1-1\\ny\\n}" run "$REPO_ROOT/install.sh" --uninstall --no-color --no-emoji; }
CALLS='it mentions Cortado and may stop working without it'
NOT_DIRECTLY='it does not run Cortado directly'
RESTORES='1) Restore previous statusline from backup'
KEEPS='1) Remove Cortado and keep your current statusline (nothing is restored over it)'

# A line set since Cortado was installed is kept, whole, and the earlier one is
# still where the message says, even when the answers would delete the backup.
for current in '{"type":"command","command":"echo mine","padding":3}' \
    '{"type":"command","command":"~/bin/wrapper.sh"}' '{"type":"command","command":"~/bin/mine --base /x/cortado.sh"}' \
    '{"type":"command","command":"timeout 5 ~/.claude/cortado/cortado.sh"}' \
    '"/x/cortado.sh"' '{"type":"command","command":"~/.claude/barista/barista.sh"}'; do
    backed_up_case "{\"model\":\"x\",\"statusLine\":$current}"
    cp "$settings" "$root/settings.before"
    restore
    assert_eq "restore over $current exits 0" 0 "$status"
    assert_rc "restore leaves settings.json with $current byte for byte" 0 cmp -s "$root/settings.before" "$settings"
    case "$current" in *' '*cortado.sh*) why="$CALLS" ;; *) why="$NOT_DIRECTLY" ;; esac
    assert_contains "restore over $current says why" "Left statusLine in settings.json as it is: $why" "$out"
    assert_contains "restore over $current names the backup" "$manifest" "$out"
    assert_rc "the backup named for $current is still there and readable" 0 cmp -s "$root/manifest.before" "$manifest"
    assert_not_contains "restore over $current does not offer to delete the backup" 'Remove backup files' "$out"
    assert_not_contains "restore over $current does not claim a restore" 'Restored statusLine' "$out"
    assert_contains "the menu says $current is kept" "$KEEPS" "$out"
    assert_not_contains "the menu does not promise a restore over $current" "$RESTORES" "$out"
    assert_rc "restore over $current still removes the installed copy" 1 test -e "$runtime"
    assert_rc "restore over $current still removes the command" 1 test -L "$cmd"
done

# The second option's text matches what it does to the current line.
backed_up_case '{"statusLine":{"type":"command","command":"echo mine"}}'
restore '2\n'
assert_contains 'the menu says option 2 keeps a line that is not Cortado' \
    '2) Just remove Cortado and keep your current statusline (no restore)' "$out"
assert_eq 'option 2 keeps that line' '{"command":"echo mine","type":"command"}' "$(statusline "$settings")"
# A line that calls Cortado among other things is never removed either.
calls='{"command":"~/bin/mine --base /x/cortado.sh","type":"command"}'
backed_up_case "{\"statusLine\":$calls}"
restore '2\n'
assert_eq 'option 2 keeps a line that also calls Cortado' "$calls" "$(statusline "$settings")"
assert_contains 'option 2 says that line may stop working' "$CALLS" "$out"
assert_contains 'option 2 names the backup' "$manifest" "$out"
backed_up_case "{\"statusLine\":$calls}"
mv "$manifest" "$root/moved.json"
restore ''
assert_eq 'uninstall with no backup keeps a line that also calls Cortado' "$calls" "$(statusline "$settings")"
assert_contains 'uninstall with no backup says that line may stop working' "$CALLS" "$out"
backed_up_case '{"statusLine":{"type":"command","command":"~/.local/bin/cortado"}}'
restore '2\n'
assert_eq 'option 2 removes the cortado command line' '{}' "$(jq -c . "$settings")"
backed_up_case "$(jq -n --arg c "$(quoted "$runtime/cortado.sh")" '{statusLine:{type:"command",command:$c}}')"
restore '3\n'
assert_contains 'the menu says option 2 removes the line that is Cortado' \
    '2) Just remove current statusline (no restore)' "$out"
cp "$settings" "$root/settings.before"
for answers in '3\n' ''; do
    restore "$answers"
    assert_eq "answering '$answers' exits 0" 0 "$status"
    assert_rc "answering '$answers' changes no settings" 0 cmp -s "$root/settings.before" "$settings"
    assert_rc "answering '$answers' keeps the installed copy" 0 test -f "$runtime/cortado.sh"
done

# Cortado's own line, and no line at all, are still replaced by the saved one.
new_case
for current in own '"~/.local/bin/cortado"' '"cortado"' null absent; do
    backed_up_case '{"model":"x"}'
    case "$current" in
        own) current=$(jq -n --arg c "$(quoted "$runtime/cortado.sh")" '$c') ;;
    esac
    case "$current" in
        null) printf '{"model":"x","statusLine":null}\n' > "$settings" ;;
        absent) ;;
        *) printf '{"model":"x","statusLine":{"type":"command","command":%s}}\n' "$current" > "$settings" ;;
    esac
    RUN_PATH="$home/.local/bin:$BASE_PATH" restore '1\nn\n'
    assert_eq "restore over ${current##*/} puts the saved line back" "$first" "$(statusline "$settings")"
    assert_eq "restore over ${current##*/} keeps other settings" '{"model":"x"}' "$(others "$settings")"
    assert_contains "the menu offers the restore over ${current##*/}" "$RESTORES" "$out"
    assert_contains "restore over ${current##*/} still asks about the backup" 'Restore complete!' "$out"
    assert_rc "restore over ${current##*/} keeps the backup when told to" 0 cmp -s "$root/manifest.before" "$manifest"
done
backed_up_case "$(jq -n --arg c "$(quoted "$runtime/cortado.sh")" '{statusLine:{type:"command",command:$c}}')"
restore
assert_eq 'a finished restore puts the line back' "$first" "$(statusline "$settings")"
assert_rc 'a finished restore still deletes the backup when told to' 1 test -e "$cfg/.cortado-backup"

# With no earlier line in the backup there is none to name, and the line the
# menu said it would keep is kept.
for current in '{"command":"echo mine","type":"command"}' "$calls"; do
    SAVED=null backed_up_case "{\"statusLine\":$current}"
    restore '1\nn\n'
    assert_contains "no saved line: the menu says $current is kept" "$KEEPS" "$out"
    assert_eq "no saved line: $current is kept" "$current" "$(statusline "$settings")"
    assert_contains "no saved line: uninstall says it kept $current" 'Left statusLine' "$out"
    assert_not_contains "no saved line: none is named for $current" 'Your earlier statusLine' "$out"
done

# answer_after_menu <settings.json text> <answers>: change the line once the menu
# is up, then answer it.
# shellcheck disable=SC2094 # Polling the menu file as it is written is the point.
answer_after_menu() {
    : > "$root/menu"
    {
        n=0
        until grep -q '3) Cancel' "$root/menu" || [ "$n" -ge 200 ]; do sleep 0.1; n=$((n + 1)); done
        printf '%s\n' "$1" > "$settings"
        printf '%b' "$2"
    } | HOME="$home" CLAUDE_CONFIG_DIR="$cfg" PATH="$BASE_PATH" \
        /bin/bash "$REPO_ROOT/install.sh" --uninstall --no-color --no-emoji > "$root/menu" 2>&1
    out=$(cat "$root/menu")
}
for option in 1 2; do
    # shellcheck disable=SC2088 # The tilde is part of the command text.
    own=$(jq -nc --arg c '~/.claude/cortado/cortado.sh' '{statusLine:{type:"command",command:$c}}')
    mine='{"statusLine":{"type":"command","command":"echo mine"}}'
    backed_up_case "$own"
    answer_after_menu "$mine" "$option\ny\n"
    assert_contains "option $option: the menu was drawn for Cortado's line" "$RESTORES" "$out"
    assert_eq "option $option keeps a line set while the menu waited" "$mine" "$(jq -c . "$settings")"
    backed_up_case "$mine"
    answer_after_menu "$own" "$option\ny\n"
    assert_contains "option $option: the menu promised to keep the line" "$KEEPS" "$out"
    assert_eq "option $option keeps that promise when the line changes" "$own" "$(jq -c . "$settings")"
done

# A settings.json that cannot be written keeps its bytes and the backup.
for shape in malformed two-docs missing dangling read-only; do
    backed_up_case "$(jq -n --arg c "$(quoted "$runtime/cortado.sh")" '{statusLine:{type:"command",command:$c}}')"
    case "$shape" in
        malformed) printf '{"statusLine":\n' > "$settings" ;;
        two-docs) printf '{} {}\n' > "$settings" ;;
        missing) mv "$settings" "$root/moved.json" ;;
        dangling) mv "$settings" "$root/moved.json"; ln -s "$root/gone.json" "$settings" ;;
        read-only)
            # The directory a linked settings.json leads to is read-only.
            mkdir "$root/dotfiles" && mv "$settings" "$root/dotfiles/s.json" && ln -s "$root/dotfiles/s.json" "$settings" || exit 1
            chmod 500 "$root/dotfiles"
            if [ -w "$root/dotfiles" ]; then echo '  SKIP: this user can write a chmod 500 directory'; continue; fi
            ;;
    esac
    before="$(cat "$settings" 2>/dev/null) $(link_text "$settings")"
    restore
    [ "$shape" != read-only ] || chmod 700 "$root/dotfiles"
    assert_eq "a $shape settings.json is left as it is" "$before" "$(cat "$settings" 2>/dev/null) $(link_text "$settings")"
    assert_contains "a $shape settings.json: the saved line is named" "$manifest" "$out"
    assert_rc "a $shape settings.json: the backup is kept" 0 cmp -s "$root/manifest.before" "$manifest"
    assert_not_contains "a $shape settings.json: no claim of a restore" 'Restore complete!' "$out"
done

# A backup that cannot be read is not deleted, and holds no line to point at.
own=$(jq -nc --arg c "$(quoted "$runtime/cortado.sh")" '{statusLine:{type:"command",command:$c}}')
backed_up_case "$own"
printf 'garbage\n' > "$manifest"
restore
assert_eq 'an unreadable backup leaves settings.json as it is' "$own" "$(jq -c . "$settings")"
assert_contains 'an unreadable backup is named' "could not read the backup in $manifest" "$out"
assert_not_contains 'an unreadable backup is not said to hold a line' 'Your earlier statusLine' "$out"
assert_eq 'an unreadable backup is kept' garbage "$(cat "$manifest" 2>/dev/null)"

# When the line could not be classified, it is kept too: a jq that fails on that
# one question stands in for a command jq gives up on.
mkdir "$TEST_BASE/jq-bin" || exit 1
cat > "$TEST_BASE/jq-bin/jq" <<STUB
#!/bin/bash
case "\$*" in *'--arg key statusLine'*) exit 5 ;; esac
exec "$(command -v jq)" "\$@"
STUB
chmod +x "$TEST_BASE/jq-bin/jq"
mine='{"command":"echo mine","type":"command"}'
for answers in '1\ny\n' '2\n'; do
    backed_up_case "{\"statusLine\":$mine}"
    RUN_PATH="$TEST_BASE/jq-bin:$BASE_PATH" restore "$answers"
    assert_eq "a line that could not be classified is kept (${answers%%\\*})" "$mine" "$(statusline "$settings")"
    assert_contains "and the backup is named (${answers%%\\*})" "$manifest" "$out"
done
SAVED=null backed_up_case "{\"statusLine\":$mine}"
RUN_PATH="$TEST_BASE/jq-bin:$BASE_PATH" restore
assert_eq 'a line that could not be classified is kept with no saved line' "$mine" "$(statusline "$settings")"

# Nor does setup replace such a line without saving it.
new_case
mkdir -p "$cfg" && printf '{"statusLine":%s}\n' "$mine" > "$settings" || exit 1
RUN_PATH="$TEST_BASE/jq-bin:$BASE_PATH" run "$REPO_ROOT/cortado.sh" setup
assert_eq 'setup saves a line that could not be classified' "$mine" "$(jq -cS .settings_statusline "$manifest" 2>/dev/null)"

# An older Cortado line, saved before this install, is named like any other.
# shellcheck disable=SC2088 # The tilde is part of the command text.
SAVED='{"type":"command","command":"~/.claude/cortado.sh"}' backed_up_case "{\"statusLine\":$mine}"
restore
assert_contains 'an earlier single-file line is named when it is not put back' 'Your earlier statusLine was not put back' "$out"
assert_rc 'an earlier single-file line stays in the backup' 0 cmp -s "$root/manifest.before" "$manifest"

# A linked settings.json: the line in the file it leads to decides.
backed_up_case '{}'
mkdir "$root/dotfiles" && printf '%s\n' '{"statusLine":{"type":"command","command":"echo mine"}}' > "$root/dotfiles/s.json"
ln -sf "$root/dotfiles/s.json" "$settings"
restore
assert_eq 'restore through a link keeps a line that is not Cortado' '{"command":"echo mine","type":"command"}' \
    "$(statusline "$root/dotfiles/s.json")"
assert_eq 'restore through a link keeps the link' "$root/dotfiles/s.json" "$(readlink "$settings")"

# Backed-up Cortado files are not put back beside a kept line: nothing would
# run them. They stay in the backup.
backed_up_case '{"statusLine":{"type":"command","command":"echo mine"}}'
mkdir "$cfg/.cortado-backup/snapshot.x" && printf 'old file\n' > "$cfg/.cortado-backup/snapshot.x/cortado.sh" || exit 1
jq --arg b "$cfg/.cortado-backup/snapshot.x/cortado.sh" --arg o "$cfg/cortado.sh" \
    '.files = [{original:$o,backup:$b,type:"file"}]' "$root/manifest.before" > "$manifest"
restore
assert_rc 'a kept line brings no old Cortado file back' 1 test -e "$cfg/cortado.sh"
assert_eq 'the old file is still in the backup' 'old file' "$(cat "$cfg/.cortado-backup/snapshot.x/cortado.sh" 2>/dev/null)"
assert_contains 'uninstall says the old files stay in the backup' "The backed-up Cortado files were not put back. They are in $cfg/.cortado-backup" "$out"

# Releases up to 2.2.0 saved Cortado itself on a reinstall. With another line
# set since, one uninstall removes Cortado and does not call that an earlier line.
new_case
install_sandbox
mkdir -p "$cfg/.cortado-backup/snapshot.x" && cp -R "$runtime" "$cfg/.cortado-backup/snapshot.x/cortado" &&
    jq -n --arg c "$(quoted "$runtime/cortado.sh")" --arg b "$cfg/.cortado-backup/snapshot.x/cortado" --arg o "$runtime" \
        '{timestamp:"t",files:[{original:$o,backup:$b,type:"directory"}],settings_statusline:{type:"command",command:$c}}' \
        > "$manifest" || exit 1
printf '%s\n' '{"statusLine":{"type":"command","command":"echo mine"}}' > "$settings"
restore '1\nn\n'
assert_eq 'uninstall after a reinstall exits 0' 0 "$status"
assert_rc 'uninstall after a reinstall removes the installed copy' 1 test -e "$runtime"
assert_eq 'uninstall after a reinstall keeps the line' '{"command":"echo mine","type":"command"}' "$(statusline "$settings")"
assert_not_contains "Cortado's own line is not called an earlier one" 'Your earlier statusLine' "$out"
assert_rc 'the backup is kept when told to' 0 test -f "$manifest"
restore
assert_rc 'the backup is deleted when told to' 1 test -e "$cfg/.cortado-backup"
assert_rc 'a second uninstall brings nothing back' 1 test -e "$runtime"

# old_backup <statusLine JSON>: what 2.2.0 left after a reinstall with that line
# in settings.json, the installed copy included, with Cortado's line now set.
old_backup() {
    new_case
    install_sandbox
    mkdir -p "$cfg/.cortado-backup/snapshot.x" && cp -R "$runtime" "$cfg/.cortado-backup/snapshot.x/cortado" &&
        jq -n --argjson line "$1" --arg b "$cfg/.cortado-backup/snapshot.x/cortado" --arg o "$runtime" \
            '{timestamp:"t",files:[{original:$o,backup:$b,type:"directory"}],settings_statusline:$line}' > "$manifest" || exit 1
}
old_backup "$first"
restore '1\nn\n'
assert_eq 'an older backup of a line and Cortado: the line is restored' "$first" "$(statusline "$settings")"
assert_rc 'an older backup of a line and Cortado: Cortado is not put back' 1 test -e "$runtime"
assert_contains 'an older backup of a line and Cortado: uninstall says so' 'Did not put back a copy of Cortado' "$out"
old_backup null
restore '1\nn\n'
assert_rc 'an older backup of Cortado alone: Cortado is not put back' 1 test -e "$runtime"
assert_eq 'an older backup of Cortado alone: the statusLine is removed' '{}' "$(jq -c . "$settings")"
assert_contains 'an older backup of Cortado alone: uninstall says why' \
    "No earlier statusline can be restored: the one saved in $cfg/.cortado-backup runs Cortado" "$out"
# The same reinstall also saved a single file of the user's own, which it removed.
for line in null "$(jq -n --arg c "$(quoted "$cfg/cortado/cortado.sh")" '{type:"command",command:$c}')"; do
    old_backup "$line"
    [ "$line" = null ] || line=$(jq -c .statusLine "$settings")
    printf 'my own script\n' > "$cfg/.cortado-backup/snapshot.x/cortado.sh"
    jq --argjson line "$line" --arg b "$cfg/.cortado-backup/snapshot.x/cortado.sh" --arg o "$cfg/cortado.sh" \
        '.settings_statusline = $line | .files += [{original:$o,backup:$b,type:"file"}]' "$manifest" > "$root/new.json" &&
        mv "$root/new.json" "$manifest" || exit 1
    [ "$line" = null ] && what='no line' || what="Cortado's line"
    restore
    assert_eq "an older backup of $what and my file: the file is back" 'my own script' "$(cat "$cfg/cortado.sh" 2>/dev/null)"
    assert_rc "an older backup of $what and my file: Cortado is not put back" 1 test -e "$runtime"
    assert_eq "an older backup of $what and my file: the statusLine is removed" '{}' "$(jq -c . "$settings")"
    assert_rc "an older backup of $what and my file: the backup goes when told to" 1 test -e "$cfg/.cortado-backup"
done
assert_contains "an older backup of Cortado's line and my file: uninstall says why the line is gone" \
    "the one saved in $cfg/.cortado-backup runs Cortado" "$out"
old_backup "$calls"
restore '1\nn\n'
assert_eq 'a saved line that calls Cortado is restored' "$calls" "$(statusline "$settings")"
assert_contains 'uninstall says that line may stop working' "Check the restored statusLine: $CALLS" "$out"

# With no earlier line, a reinstall makes no restore point, but what the user
# changed in the installed copy or its line is copied into the backup folder.
new_case
install_sandbox
jq '.statusLine.padding = 4' "$settings" > "$root/new.json" && mv "$root/new.json" "$settings" || exit 1
install_sandbox
assert_eq 'a reinstall over edited settings completes' 0 "$install_status"
assert_rc 'a reinstall over edited settings makes no restore point' 1 test -e "$manifest"
assert_eq 'a reinstall keeps a copy of the edited line' 4 \
    "$(jq -r .settings_statusline.padding "$cfg"/.cortado-backup/snapshot.*/manifest.json 2>/dev/null)"
printf 'mine\n' > "$runtime/my-notes.txt"
cp "$home/.local/bin/cortado" "$cfg/cortado.sh" || exit 1
install_sandbox
assert_rc 'a reinstall over added files makes no restore point' 1 test -e "$manifest"
assert_eq 'a reinstall keeps a file added to the replaced copy' mine \
    "$(cat "$cfg"/.cortado-backup/snapshot.*/cortado/my-notes.txt 2>/dev/null)"
assert_rc 'a reinstall keeps an older single file it removes' 0 cmp -s "$REPO_ROOT/cortado.sh" "$cfg"/.cortado-backup/snapshot.*/cortado.sh
restore ''
assert_eq 'uninstall then removes the statusLine without asking' '{}' "$(jq -c . "$settings")"
assert_contains 'uninstall names the folder with those copies' "$cfg/.cortado-backup" "$out"

# overwritten_by <command> [backed-up directory]: whether a backup with this line
# is read as one that a reinstall overwrote with Cortado.
overwritten_by() {
    jq -n --arg c "$1" --arg b "${2:-}" --arg o "$runtime" '{timestamp: "t", settings_statusline: {type: "command", command: $c},
        files: (if $b == "" then [] else [{original: $o, backup: $b, type: "directory"}] end)}' > "$root/overwritten.json"
    # shellcheck disable=SC2016 # Expanded by the inner shell.
    HOME="$home" CLAUDE_CONFIG_DIR="$cfg" PATH="$BASE_PATH" /bin/bash -c \
        '. "$1"; if statusline_backup_overwritten "$2" "$3"; then printf yes; else printf no; fi' _ \
        "$REPO_ROOT/lib/statusline-settings.sh" "$root/overwritten.json" "$cfg" 2>&1
}
new_case
home="$root/it's my home"
cfg="$home/.claude"
runtime="$cfg/cortado"
mkdir -p "$home/.local/bin" "$root/saved" "$cfg" || exit 1
# The cortado command, whose copy is already gone.
ln -s "$runtime/cortado.sh" "$home/.local/bin/cortado" || exit 1
# Every form an installer or the docs have written, or a user may have typed.
while IFS= read -r line; do
    assert_eq "Cortado's own line: $line" yes "$(overwritten_by "$line")"
done <<LINES
$(quoted "$runtime/cortado.sh")
~/.claude/cortado/cortado.sh
\$HOME/.claude/cortado/cortado.sh
"\${HOME}/.claude/cortado/cortado.sh"
\${CLAUDE_CONFIG_DIR}/cortado/cortado.sh
bash ~/.claude/cortado/cortado.sh
~/.local/bin/cortado
$(quoted "$cfg//cortado/cortado.sh")
timeout 5 ~/.claude/cortado/cortado.sh
timeout 5 ~/.claude//cortado/cortado.sh
timeout 5 $(quoted "$runtime/cortado.sh") 2>/dev/null
cat | "\$HOME/.claude/cortado/cortado.sh" | head -1
timeout 5 \${HOME}/.claude/cortado/cortado.sh
timeout 5 \$CLAUDE_CONFIG_DIR/cortado/cortado.sh
timeout 5 "\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}/cortado/cortado.sh"
LINES
while IFS= read -r line; do
    assert_eq "an earlier line: $line" no "$(overwritten_by "$line")"
done <<LINES
~/.claude/cortado.sh
/somewhere/else/.claude/cortado/cortado.sh
/opt/homebrew/opt/cortado/libexec/cortado.sh
~/Cortado/cortado.sh
timeout 5 ~/src/cortado/cortado.sh
timeout 5 ~/work/.claude/cortado/cortado.sh
timeout 5 /srv/me~/.claude/cortado/cortado.sh
timeout 5 /somewhere/else/.claude/cortado/cortado.sh
timeout 5 ~/.claude/cortado.sh
echo mine
LINES
own=$(quoted "$runtime/cortado.sh")
copy_of() { cp -R "$REPO_ROOT/cortado.sh" "$REPO_ROOT/VERSION" "$REPO_ROOT/lib" "$REPO_ROOT/modules" "$1/"; }
mkdir "$root/saved/installed" "$root/saved/clone" "$root/saved/script" || exit 1
copy_of "$root/saved/installed" && copy_of "$root/saved/clone" || exit 1
# The installer leaves out the tests that a clone has.
mkdir "$root/saved/clone/tests" || exit 1
printf '#!/bin/sh\n' > "$root/saved/script/cortado.sh"
ln -s "$root/saved/installed" "$root/saved/link"
assert_eq "its own line with the installer's copy" yes "$(overwritten_by "$own" "$root/saved/installed")"
assert_eq 'its own line with a copy that is gone' yes "$(overwritten_by "$own" "$root/saved/gone")"
for shape in clone script link; do
    assert_eq "its own line with a $shape put there by hand is an earlier one" no "$(overwritten_by "$own" "$root/saved/$shape")"
done
: > "$root/saved/installed/README.md"
assert_eq "a file added to the installer's copy does not make it a clone" yes "$(overwritten_by "$own" "$root/saved/installed")"

longer="timeout 5 $own"
ln -s "$cfg" "$root/linked config" || exit 1
cfg="$root/linked config"
assert_eq 'a longer line with the physical path of a linked config directory' yes "$(overwritten_by "$longer")"
cfg="$home/.claude"
assert_eq "a longer line with the installer's copy" yes "$(overwritten_by "$longer" "$root/saved/installed")"
assert_eq 'a longer line with a clone is an earlier one' no "$(overwritten_by "$longer" "$root/saved/clone")"

# reads_as <function>: what a lib/statusline-settings.sh test says of that manifest.
reads_as() {
    # shellcheck disable=SC2016 # Expanded by the inner shell.
    HOME="$home" CLAUDE_CONFIG_DIR="$cfg" PATH="$BASE_PATH" /bin/bash -c \
        '. "$1"; if "$2" "$3" "$4"; then printf yes; else printf no; fi' _ \
        "$REPO_ROOT/lib/statusline-settings.sh" "$1" "$root/overwritten.json" "$cfg" 2>&1
}
shape='{"timestamp":"t","files":[],"settings_statusline":null}'
printf '%s\n' "$shape" > "$root/overwritten.json"
assert_eq 'one manifest is readable' yes "$(reads_as statusline_backup_readable)"
while IFS= read -r body; do
    printf '%s\n' "$body" > "$root/overwritten.json"
    assert_eq "not one manifest: $body" no "$(reads_as statusline_backup_readable)"
done <<LINES
$shape $shape
{"timestamp":"t","files":[]}
{"timestamp":"t","settings_statusline":null}
{"timestamp":"t","files":{},"settings_statusline":null}
[]
LINES
# With no line, only Cortado's copy on its own says a reinstall overwrote it.
for extra in '' "$root/saved/script/cortado.sh"; do
    jq -n --arg b "$root/saved/installed" --arg extra "$extra" '{timestamp: "t", settings_statusline: null,
        files: ([{backup: $b, type: "directory"}] + if $extra == "" then [] else [{backup: $extra, type: "file"}] end)}' \
        > "$root/overwritten.json"
    [ -z "$extra" ] && want=yes || want=no
    assert_eq "no line, and Cortado's copy${extra:+ beside another file}: overwritten" "$want" "$(reads_as statusline_backup_overwritten)"
done

jq -n --arg b "$root/saved/script/cortado.sh" '{timestamp: "t", files: [{backup: $b, type: "file"}], settings_statusline: null}' \
    > "$root/overwritten.json"
assert_eq 'no line, and only a file of my own: not overwritten' no "$(reads_as statusline_backup_overwritten)"

# A FIFO where the backup or an older script goes is neither, and reading it
# would wait forever.
backed_up_case "{\"model\":\"x\",\"statusLine\":$(jq -n --arg c "$(quoted "$runtime/cortado.sh")" '{type:"command",command:$c}')}"
rm "$manifest" && mkfifo "$manifest" "$cfg/cortado.sh" || exit 1
HOME="$home" CLAUDE_CONFIG_DIR="$cfg" CACHE_DIR="$cfg/cortado-cache" TMPDIR="$root" PATH="$FAKE_BIN:$BASE_PATH" \
    perl -e 'alarm 30; exec @ARGV' /bin/bash "$REPO_ROOT/install.sh" --uninstall --no-color --no-emoji > "$root/uninstall.log" 2>&1 < /dev/null
status=$?
# Opening it for both ends lets go of anything still waiting to read it.
: <> "$manifest"
: <> "$cfg/cortado.sh"
assert_eq 'uninstall with a FIFO as the backup exits 0' 0 "$status"
assert_rc 'uninstall with a FIFO as the backup removes the installed copy' 1 test -e "$runtime"
assert_rc 'uninstall with a FIFO as the backup leaves it there' 0 test -p "$manifest"

# Setup from a clone over a script of the user's own at the path an older Cortado
# used. An install after it removes that script; uninstall puts it back.
for then in uninstall install; do
    new_case
    mkdir -p "$cfg" && printf '#!/bin/sh\necho MY-SINGLE\n' > "$cfg/cortado.sh" && chmod +x "$cfg/cortado.sh" || exit 1
    jq -n --arg c "$(quoted "$cfg/cortado.sh")" '{statusLine: {type: "command", command: $c}}' > "$settings"
    cp "$settings" "$root/settings.before" || exit 1
    run "$REPO_ROOT/cortado.sh" setup
    assert_eq "setup over my own cortado.sh exits 0 (then $then)" 0 "$status"
    [ "$then" = uninstall ] || install_sandbox
    restore
    assert_eq "setup over my own cortado.sh, then $then: my line is back" "$(jq -cS . "$root/settings.before")" "$(jq -cS . "$settings")"
    assert_eq "setup over my own cortado.sh, then $then: it works" MY-SINGLE \
        "$(sh -c "$(jq -r .statusLine.command "$settings")" 2>&1)"
    assert_rc "setup over my own cortado.sh, then $then: Cortado is gone" 1 test -e "$runtime"
done
new_case
mkdir -p "$cfg" && printf 'mine\n' > "$cfg/cortado.sh" && chmod 000 "$cfg/cortado.sh" || exit 1
printf '{"statusLine":%s}\n' "$first" > "$settings"
run "$REPO_ROOT/cortado.sh" setup
assert_eq 'setup that cannot copy my cortado.sh fails' 1 "$status"
assert_contains 'setup that cannot copy my cortado.sh says so' 'Nothing was changed' "$out"
assert_eq 'setup that cannot copy my cortado.sh leaves the line' "$first" "$(statusline "$settings")"
assert_empty 'setup that cannot copy my cortado.sh leaves nothing behind' "$(leftovers)"
chmod 600 "$cfg/cortado.sh"

# The same for a script kept in cortado/, which an install replaces: setup copies
# the directory. What the user changes there afterwards stays.
for script in mine cortado; do
    for then in uninstall install edit; do
        new_case
        mkdir -p "$cfg/cortado" && printf '#!/bin/sh\necho MY-SCRIPT\n' > "$cfg/cortado/$script.sh" &&
            printf 'notes\n' > "$cfg/cortado/notes" && chmod +x "$cfg/cortado/$script.sh" || exit 1
        jq -n --arg c "$(quoted "$cfg/cortado/$script.sh")" '{statusLine: {type: "command", command: $c}}' > "$settings"
        cp "$settings" "$root/settings.before" || exit 1
        what="setup over my own cortado/$script.sh, then $then"
        run "$REPO_ROOT/cortado.sh" setup
        assert_eq "$what: setup exits 0" 0 "$status"
        want=MY-SCRIPT
        case "$then" in
            install) install_sandbox ;;
            edit) want=MY-EDIT; printf '#!/bin/sh\necho MY-EDIT\n' > "$cfg/cortado/$script.sh" ;;
        esac
        restore
        assert_eq "$what: my line is back" "$(jq -cS . "$root/settings.before")" "$(jq -cS . "$settings")"
        assert_eq "$what: it works" "$want" "$(sh -c "$(jq -r .statusLine.command "$settings")" 2>&1 < /dev/null)"
        assert_file_contains "$what: the rest of the directory is there" notes "$cfg/cortado/notes"
        assert_rc "$what: Cortado is gone" 1 test -e "$cfg/cortado/lib"
    done
done
# The installed copy's own setup, over a script added to that copy.
new_case
mkdir -p "$cfg" && printf '{"statusLine":%s}\n' "$first" > "$settings" || exit 1
install_sandbox
printf '#!/bin/sh\necho MY-ADDED\n' > "$runtime/mine.sh" && chmod +x "$runtime/mine.sh" || exit 1
added=$(jq -nc --arg c "$(quoted "$runtime/mine.sh")" '{command: $c, type: "command"}')
printf '{"statusLine":%s}\n' "$added" > "$settings"
run "$runtime/cortado.sh" setup
restore '1\nn\n'
assert_eq "the installed copy's setup over a script added to it: that line is back" "$added" "$(statusline "$settings")"
assert_eq "the installed copy's setup over a script added to it: it works" MY-ADDED \
    "$(sh -c "$(jq -r .statusLine.command "$settings")" 2>&1 < /dev/null)"
# Setup replaces no files, so it copies none that the line does not run.
new_case
mkdir -p "$cfg/cortado" && printf 'mine\n' > "$cfg/cortado/notes" && printf '{"statusLine":%s}\n' "$first" > "$settings" || exit 1
run "$REPO_ROOT/cortado.sh" setup
assert_eq 'setup saves no directory that the line does not use' '[]' "$(jq -c .files "$manifest")"
assert_empty 'setup copies no directory that the line does not use' "$(find "$cfg/.cortado-backup" -name notes)"
new_case
mkdir -p "$cfg/cortado" && printf 'mine\n' | tee "$cfg/cortado/mine.sh" > "$cfg/cortado/secret" && chmod 000 "$cfg/cortado/secret" || exit 1
printf '{"statusLine":%s}\n' "$(jq -nc --arg c "$(quoted "$cfg/cortado/mine.sh")" '{command: $c, type: "command"}')" > "$settings"
cp "$settings" "$root/settings.before" || exit 1
run "$REPO_ROOT/cortado.sh" setup
chmod 600 "$cfg/cortado/secret"
assert_eq 'setup that cannot copy my cortado/ fails' 1 "$status"
assert_contains 'setup that cannot copy my cortado/ says so' 'Nothing was changed' "$out"
assert_rc 'setup that cannot copy my cortado/ leaves the line' 0 cmp -s "$root/settings.before" "$settings"
assert_empty 'setup that cannot copy my cortado/ leaves nothing behind' "$(leftovers)"

# The installed copy's own cortado uninstall follows the same rule.
new_case
mkdir -p "$cfg" && printf '{"statusLine":%s}\n' "$first" > "$settings"
install_sandbox
printf '%s\n' '{"statusLine":{"type":"command","command":"echo mine"}}' > "$settings"
STDIN_TEXT='1\ny\n' run "$cmd" uninstall --no-color --no-emoji
assert_eq 'cortado uninstall keeps a line set since installing' '{"command":"echo mine","type":"command"}' "$(statusline "$settings")"
assert_contains 'cortado uninstall names the backup' "$manifest" "$out"
assert_eq 'the backup cortado uninstall names holds the earlier line' "$first" \
    "$(jq -cS .settings_statusline "$manifest" 2>/dev/null)"

# Once the earlier line is back, a second uninstall must not say it is not.
backed_up_case "{\"statusLine\":$first}"
restore
assert_eq 'uninstall with the earlier line already back leaves it' "$first" "$(statusline "$settings")"
assert_not_contains 'uninstall does not say a line that is already back was not put back' 'was not put back' "$out"

# Homebrew: the same rule, and the same pointer to the backup.
brew_case() {
    new_case
    brew_layout 9.9.9
    mkdir -p "$cfg/.cortado-backup" || exit 1
    printf '{"timestamp":"t","files":[],"settings_statusline":%s}\n' "$1" > "$manifest"
    jq -n --arg c "${2:-$brew/bin/cortado}" '{statusLine:{type:"command",command:$c}}' > "$settings"
    run "$brew/bin/cortado" uninstall
}
# shellcheck disable=SC2016,SC2088 # Command text, not to be expanded here.
for current in 'echo mine' '~/bin/mine --base /x/cortado.sh' 'timeout 5 /x/cortado.sh' \
    'i=$(cat); a=$(echo "$i" | /x/cortado.sh); echo "$a | mine"'; do
    brew_case "$first" "$current"
    assert_eq "Homebrew uninstall keeps $current" "$current" "$(jq -r .statusLine.command "$settings")"
    assert_contains "Homebrew uninstall over $current names the backup" "$manifest" "$out"
    assert_rc "Homebrew uninstall over $current keeps the backup" 0 test -r "$manifest"
    case "$current" in *cortado.sh*) why="$CALLS" ;; *) why="$NOT_DIRECTLY" ;; esac
    assert_contains "Homebrew uninstall over $current says why" "$why" "$out"
    brew_case null "$current"
    assert_eq "Homebrew uninstall with no saved line keeps $current" "$current" "$(jq -r .statusLine.command "$settings")"
    assert_contains "Homebrew uninstall with no saved line says why it kept $current" "$why" "$out"
done
for body in '{"statusLine":' '{"statusLine":null}' '{"statusLine":"/x/cortado.sh"}'; do
    brew_case "$first"
    printf '%s\n' "$body" > "$settings"
    run "$brew/bin/cortado" uninstall
    assert_eq "Homebrew uninstall leaves a settings.json of $body" "$body" "$(cat "$settings")"
    assert_eq "Homebrew uninstall over $body exits 0" 0 "$status"
done
brew_case "$first"
assert_eq 'Homebrew uninstall restores over its own cortado command' "$first" "$(statusline "$settings")"
run "$brew/bin/cortado" uninstall
assert_eq 'a second Homebrew uninstall leaves the restored line' "$first" "$(statusline "$settings")"
assert_not_contains 'a second Homebrew uninstall does not say it was not put back' 'was not put back' "$out"
# The user's own script named cortado.sh, set as the line since installing, is
# theirs: uninstall leaves the line and the file, however often it runs.
# shellcheck disable=SC2016,SC2088 # Command text, not to be expanded here.
for from in source homebrew no-backup; do
    for command in '~/bin/cortado.sh' 'bash "$HOME/bin/cortado.sh" --x'; do
        case "$from" in
            homebrew) brew_case "$first" ;;
            *) backed_up_case '{}' ;;
        esac
        [ "$from" != no-backup ] || mv "$cfg/.cortado-backup" "$root/moved" || exit 1
        mkdir "$home/bin" && printf '#!/bin/sh\necho MY-SCRIPT\n' > "$home/bin/cortado.sh" && chmod +x "$home/bin/cortado.sh" || exit 1
        jq -n --arg c "$command" '{statusLine: {type: "command", command: $c}}' > "$settings"
        cp "$settings" "$root/settings.before" || exit 1
        for time in first second; do
            what="$command, the $time uninstall ($from)"
            case "$from" in
                homebrew) run "$brew/bin/cortado" uninstall ;;
                source) restore '1\n' ;;
                no-backup) restore '' ;;
            esac
            assert_eq "$what exits 0" 0 "$status"
            assert_rc "$what: my line stays" 0 cmp -s "$root/settings.before" "$settings"
            assert_file_contains "$what: my script stays" MY-SCRIPT "$home/bin/cortado.sh"
            assert_contains "$what says why" "Left statusLine" "$out"
            assert_contains "$what gives the reason" "$NOT_DIRECTLY" "$out"
        done
    done
done
# A backup that a reinstall overwrote with the installed copy's line, or that
# holds this Homebrew copy's own, brings no Cortado back.
brew_case null
cfg_line=$(jq -n --arg c "$(quoted "$cfg/cortado/cortado.sh")" '{type:"command",command:$c}')
printf '{"timestamp":"t","files":[],"settings_statusline":%s}\n' "$cfg_line" > "$manifest"
jq -n --arg c "$brew/bin/cortado" '{model:"x",statusLine:{type:"command",command:$c}}' > "$settings"
run "$brew/bin/cortado" uninstall
assert_eq 'Homebrew uninstall over an overwritten backup exits 0' 0 "$status"
assert_eq 'Homebrew uninstall over an overwritten backup removes the statusLine' '{"model":"x"}' "$(jq -c . "$settings")"
assert_contains 'Homebrew uninstall over an overwritten backup says why' 'No earlier statusline can be restored' "$out"
assert_not_contains 'Homebrew uninstall over an overwritten backup claims no restore' 'Restored the previous' "$out"
for own in "$brew/bin/cortado" "$brew/opt/cortado/libexec/cortado.sh"; do
    jq -n --arg c "$own" '{timestamp:"t",files:[],settings_statusline:{type:"command",command:$c}}' > "$manifest"
    jq -n --arg c "$brew/bin/cortado" '{model:"x",statusLine:{type:"command",command:$c}}' > "$settings"
    run "$brew/bin/cortado" uninstall
    assert_eq "Homebrew uninstall does not put back its own line (${own#"$brew"/})" '{"model":"x"}' "$(jq -c . "$settings")"
    assert_contains "Homebrew uninstall over its own line says why (${own#"$brew"/})" \
        "No earlier statusline can be restored: the one saved in $cfg/.cortado-backup runs Cortado" "$out"
done
# shellcheck disable=SC2088 # The tilde is part of the command text.
single='{"command":"~/.claude/cortado.sh","type":"command"}'
brew_case "$single"
assert_eq 'Homebrew uninstall restores an older single-file line' "$single" "$(statusline "$settings")"
brew_case null 'echo mine'
assert_not_contains 'Homebrew uninstall with no saved line names none' 'Your earlier statusLine' "$out"

echo "=== cortado help ==="
new_case
run "$REPO_ROOT/cortado.sh" help
assert_eq 'cortado help exits 0' 0 "$status"
for sub in config setup update uninstall version help; do
    assert_match "cortado help lists $sub" "^  cortado $sub( |\$)" "$(printf '%s\n' "$out" | grep -E "^  cortado $sub( |\$)")"
done
assert_not_contains 'cortado help names the command, not the script' 'cortado.sh config' "$out"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
