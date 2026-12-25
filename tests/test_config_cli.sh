#!/bin/bash
# ABOUTME: Tests for cortado.sh config subcommand (CLI path, show, set, toggle, write)
# ABOUTME: Run with: bash tests/test_config_cli.sh

umask 077
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/assert.sh
. "$SCRIPT_DIR/tests/lib/assert.sh" indented
# shellcheck source=tests/lib/sections.sh
. "$SCRIPT_DIR/tests/lib/sections.sh"

# Each section works in its own sandboxed config directory, so a full run starts
# each one as its own copy of this suite in CLI_TEST_JOBS lanes (default 4),
# slowest first.
section="${CLI_TEST_SECTION:-all}"
if [ "$section" = all ]; then
    run_sections CLI_TEST_SECTION "${CLI_TEST_JOBS:-4}" "${BASH_SOURCE[0]}" \
        preview labels overrides guards basics migration extras scope save
fi

TMPHOME=$(mktemp -d "${TMPDIR:-/tmp}/cortado-cfg-test.XXXXXX")
export CLAUDE_CONFIG_DIR="$TMPHOME/claude"
mkdir -p "$CLAUDE_CONFIG_DIR"
trap 'rm -rf "$TMPHOME"' EXIT

CORTADO="$SCRIPT_DIR/cortado.sh"

PROJ="$TMPHOME/proj"
mkdir -p "$PROJ"
file_mode() {
    if [ "$(uname)" = "Darwin" ]; then /usr/bin/stat -f '%Lp' "$1"; else stat -c '%a' "$1"; fi
}

if section_is basics; then
    echo "=== config CLI tests ==="

    ver=$("$CORTADO" version 2>/dev/null | tr -d '[:space:]')
    assert_eq "version prints VERSION file" "2.2.0" "$ver"

    help_out=$("$CORTADO" help 2>&1)
    assert_contains "help mentions config" "config" "$help_out"

    path_out=$("$CORTADO" config --path 2>&1)
    assert_eq "config --path uses CLAUDE_CONFIG_DIR" "$CLAUDE_CONFIG_DIR/cortado.conf" "$path_out"

    show_out=$("$CORTADO" config --show 2>&1)
    assert_contains "show lists modules" "Modules:" "$show_out"
    assert_contains "show default git on" "[on ] git" "$show_out" || assert_contains "show git line" "git" "$show_out"

    # set + write
    "$CORTADO" config --set COLOR_THEME=minimal >/dev/null 2>&1
    assert_file_contains "set writes COLOR_THEME" 'COLOR_THEME="minimal"' "$CLAUDE_CONFIG_DIR/cortado.conf"

    "$CORTADO" config --toggle weather >/dev/null 2>&1
    assert_file_contains "toggle weather on" 'MODULE_WEATHER="true"' "$CLAUDE_CONFIG_DIR/cortado.conf"

    "$CORTADO" config --toggle weather >/dev/null 2>&1
    assert_file_contains "toggle weather off" 'MODULE_WEATHER="false"' "$CLAUDE_CONFIG_DIR/cortado.conf"

    # project scope
    (
      cd "$PROJ" || exit 1
      "$CORTADO" config --project --set MODULE_DIRECTORY=false >/dev/null 2>&1
    )
    assert_file_contains "project conf written" 'MODULE_DIRECTORY="false"' "$PROJ/.cortado.conf"
fi

if section_is scope; then
    echo "--- scope and write failures ---"
    rc=0
    "$CORTADO" config --set WEATHER_LOCATION=Lisbon >/dev/null 2>&1 || rc=$?
    assert_eq "global set still accepts a weather location" "0" "$rc"
    assert_file_contains "global set persists the weather location" 'WEATHER_LOCATION="Lisbon"' "$CLAUDE_CONFIG_DIR/cortado.conf"
    rc=0
    (cd "$PROJ" && "$CORTADO" config --project --set WEATHER_LOCATION=Lisbon) >/dev/null 2>&1 || rc=$?
    assert_eq "project set rejects the same weather location" "2" "$rc"

    printf '%s\n' '# Keep exact bytes when a project write fails.' 'COLOR_THEME=default' > "$TMPHOME/old-project.conf"
    mkdir "$TMPHOME/fail-bin"
    for op in mktemp write rename; do
        cp "$TMPHOME/old-project.conf" "$PROJ/.cortado.conf"
        rm -f "$TMPHOME/fail-bin/mktemp" "$TMPHOME/fail-bin/mv"
        case "$op" in
            mktemp)
                stub='mktemp'
                printf '#!/bin/sh\nexit 1\n' > "$TMPHOME/fail-bin/$stub"
                ;;
            write)
                stub='mktemp'
                cat > "$TMPHOME/fail-bin/$stub" <<'EOF'
#!/bin/sh
printf '%s\n' "$CLAUDE_CONFIG_DIR/missing-directory/file"
EOF
                ;;
            rename)
                stub='mv'
                printf '#!/bin/sh\nexit 1\n' > "$TMPHOME/fail-bin/$stub"
                ;;
        esac
        chmod +x "$TMPHOME/fail-bin/$stub"
        rc=0
        (cd "$PROJ" && PATH="$TMPHOME/fail-bin:$PATH" "$CORTADO" config --project --set COLOR_THEME=minimal) \
            > "$TMPHOME/write-result" 2>&1 || rc=$?
        assert_eq "project edit reports $op failure" "1" "$rc"
        assert_eq "project edit preserves exact bytes after $op failure" "0" \
            "$(cmp -s "$TMPHOME/old-project.conf" "$PROJ/.cortado.conf"; echo "$?")"
        assert_eq "project edit leaves no temporary file after $op failure" "" \
            "$(find "$PROJ" -name '.cortado.conf.*' -print)"
    done

    mkdir "$TMPHOME/writable-global"
    # shellcheck disable=SC2016 # The command substitution is literal fixture text.
    printf '%s\n' 'COLOR_THEME=minimal' 'DISPLAY_MODE=$(echo verbose)' 'export LAYOUT_MODE=none' \
        > "$TMPHOME/writable-global/cortado.conf"
    chmod 666 "$TMPHOME/writable-global/cortado.conf"
    show_out=$(CLAUDE_CONFIG_DIR="$TMPHOME/writable-global" "$CORTADO" config --show 2>&1)
    assert_contains "a writable global config supplies literal assignments to --show" "COLOR_THEME=minimal" "$show_out"
    assert_contains "a writable global config leaves shell-only syntax inert" "DISPLAY_MODE=normal" "$show_out"
    assert_contains "an export prefix is read as a literal assignment" "LAYOUT_MODE=none" "$show_out"
    assert_contains "a writable global config is shown as saved but inactive" "Saved settings are inactive" "$show_out"
fi

if section_is guards; then
    # statusline path still works with empty-ish JSON (no args)
    json='{"cwd":"/tmp","model":{"display_name":"Test"},"context_window":{"used_percentage":10}}'
    # Must not treat missing args as config
    bounded_prefix
    out=$(echo "$json" | "${BOUNDED[@]}" "$CORTADO" 2>/dev/null | head -c 200)
    # Just ensure it produced some output or empty without error
    rc=0
    bounded_prefix
    echo "$json" | "${BOUNDED[@]}" "$CORTADO" >/dev/null 2>&1 || rc=$?
    assert_eq "statusline main still exits 0" "0" "$rc"

    # unknown module
    rc=0
    "$CORTADO" config --toggle not-a-module >/dev/null 2>&1 || rc=$?
    assert_eq "unknown module fails" "2" "$rc"

    # --set must not accept process-critical names or injectable values
    rc=0
    "$CORTADO" config --set PATH=/tmp/evil >/dev/null 2>&1 || rc=$?
    assert_eq "set rejects PATH" "2" "$rc"

    rc=0
    "$CORTADO" config --set COLOR_THEME='default" && echo PWNED #' >/dev/null 2>&1 || rc=$?
    assert_eq "set rejects quote/amp value" "2" "$rc"
    if grep -q 'PWNED' "$CLAUDE_CONFIG_DIR/cortado.conf" 2>/dev/null; then
        echo "  FAIL: injected payload written to config"
        FAIL=$((FAIL + 1))
    else
        echo "  PASS: injected payload not written"
        PASS=$((PASS + 1))
    fi

    # Documented default separator must be settable
    rc=0
    "$CORTADO" config --set 'SEPARATOR= | ' >/dev/null 2>&1 || rc=$?
    assert_eq "set allows pipe separator" "0" "$rc"
    assert_file_contains "set writes pipe separator" 'SEPARATOR=" | "' "$CLAUDE_CONFIG_DIR/cortado.conf"

    # MODULE_ORDER=* must not expand cwd names
    rc=0
    "$CORTADO" config --set 'MODULE_ORDER=*' >/dev/null 2>&1 || rc=$?
    assert_eq "set rejects MODULE_ORDER glob" "2" "$rc"
    touch "$TMPHOME/STAR_GLOB_MARKER"
    printf '%s\n' 'MODULE_ORDER="*"' 'MODULE_GIT="true"' > "$CLAUDE_CONFIG_DIR/cortado.conf"
    (
      cd "$TMPHOME" || exit 1
      "$CORTADO" config --toggle git >/dev/null 2>&1
    )
    if grep -q 'STAR_GLOB_MARKER' "$CLAUDE_CONFIG_DIR/cortado.conf"; then
        echo "  FAIL: toggle expanded MODULE_ORDER glob into filenames"
        FAIL=$((FAIL + 1))
        cat "$CLAUDE_CONFIG_DIR/cortado.conf"
    else
        echo "  PASS: toggle does not expand MODULE_ORDER globs"
        PASS=$((PASS + 1))
    fi
fi

if section_is extras; then
    # Preserve unmanaged keys + custom MODULE_ORDER on --set
    printf '%s\n' \
        'RATE_SHOW_PROGRESS_BAR="true"' \
        'MODULE_GIT="true"' \
        'MODULE_DIRECTORY="true"' \
        'MODULE_ORDER="git,directory"' \
        > "$CLAUDE_CONFIG_DIR/cortado.conf"
    "$CORTADO" config --set COLOR_THEME=minimal >/dev/null 2>&1
    assert_file_contains "set preserves RATE_*" 'RATE_SHOW_PROGRESS_BAR="true"' "$CLAUDE_CONFIG_DIR/cortado.conf"
    assert_file_contains "set preserves custom MODULE_ORDER" 'MODULE_ORDER="git,directory"' "$CLAUDE_CONFIG_DIR/cortado.conf"
    assert_file_contains "set still writes theme" 'COLOR_THEME="minimal"' "$CLAUDE_CONFIG_DIR/cortado.conf"

    # --toggle appends/removes one name; does not rebuild catalog order
    "$CORTADO" config --toggle weather >/dev/null 2>&1
    assert_file_contains "toggle appends module to order" 'MODULE_ORDER="git,directory,weather"' "$CLAUDE_CONFIG_DIR/cortado.conf"
    assert_file_contains "toggle still preserves RATE_*" 'RATE_SHOW_PROGRESS_BAR="true"' "$CLAUDE_CONFIG_DIR/cortado.conf"

    # Project .cortado.conf must not be sourced (644 is typical for a cloned repo)
    PROJ_PWN="$PROJ"
    # shellcheck disable=SC2016 # Keep the variable literal in the project config fixture.
    printf '%s\n' 'touch "$CLAUDE_CONFIG_DIR/pwned"' 'MODULE_DIRECTORY="false"' > "$PROJ_PWN/.cortado.conf"
    chmod 644 "$PROJ_PWN/.cortado.conf"
    (
      cd "$PROJ_PWN" || exit 1
      "$CORTADO" config --project --show >/dev/null 2>&1
    )
    if [ -e "$CLAUDE_CONFIG_DIR/pwned" ]; then
        echo "  FAIL: project .cortado.conf was sourced (pwned marker exists)"
        FAIL=$((FAIL + 1))
    else
        echo "  PASS: project .cortado.conf is not sourced"
        PASS=$((PASS + 1))
    fi
    # Safe parser should still honor KEY=VALUE
    show_proj=$(cd "$PROJ_PWN" && "$CORTADO" config --project --show 2>&1)
    assert_contains "project --show still works" "Modules:" "$show_proj"
    assert_contains "project --show honors MODULE_DIRECTORY=false" "[off] directory" "$show_proj"

    # --project --set never sources the project file, and its edit keeps the
    # other lines as they were (#78): unsafe lines stay inert, and are not copied.
    # shellcheck disable=SC2016 # Keep the variable literal in the project config fixture.
    printf '%s\n' \
        'touch "$CLAUDE_CONFIG_DIR/pwned2"' \
        'PATH=/tmp/evil' \
        'IFS=hack' \
        'BASH_ENV=/tmp/evil.bashrc' \
        'RATE_SHOW_PROGRESS_BAR="true"; echo PWNED_EXTRA' \
        'MODULE_CPU="true"' \
        > "$PROJ_PWN/.cortado.conf"
    chmod 644 "$PROJ_PWN/.cortado.conf"
    cp "$PROJ_PWN/.cortado.conf" "$TMPHOME/pwn-expected"
    printf '%s\n' 'COLOR_THEME="minimal"' >> "$TMPHOME/pwn-expected"
    (
      cd "$PROJ_PWN" || exit 1
      "$CORTADO" config --project --set COLOR_THEME=minimal >/dev/null 2>&1
    )
    if [ -e "$CLAUDE_CONFIG_DIR/pwned2" ]; then
        echo "  FAIL: project --set sourced .cortado.conf"
        FAIL=$((FAIL + 1))
    else
        echo "  PASS: project --set does not source .cortado.conf"
        PASS=$((PASS + 1))
    fi
    assert_file_contains "project --set writes theme" 'COLOR_THEME="minimal"' "$PROJ_PWN/.cortado.conf"
    assert_eq "project --set appends the theme and copies no extras" 0 \
        "$(cmp -s "$TMPHOME/pwn-expected" "$PROJ_PWN/.cortado.conf"; echo "$?")"

    # The same holds for --project --toggle.
    printf '%s\n' \
        'PATH=/tmp/evil' \
        'IFS=hack' \
        'BASH_ENV=/tmp/evil.bashrc' \
        'RATE_SHOW_PROGRESS_BAR="true"; echo PWNED_EXTRA' \
        'MODULE_CPU="true"' \
        > "$PROJ_PWN/.cortado.conf"
    cp "$PROJ_PWN/.cortado.conf" "$TMPHOME/pwn-expected"
    printf '%s\n' 'MODULE_WEATHER="false"' >> "$TMPHOME/pwn-expected"
    toggle_rc=0
    (
      cd "$PROJ_PWN" || exit 1
      "$CORTADO" config --project --toggle weather >/dev/null 2>&1
    ) || toggle_rc=$?
    assert_eq "project --toggle disables weather" 0 "$toggle_rc"
    assert_eq "project --toggle appends its flag and copies no extras" 0 \
        "$(cmp -s "$TMPHOME/pwn-expected" "$PROJ_PWN/.cortado.conf"; echo "$?")"
fi

if section_is save; then
    save_payload='{"model":{"display_name":"OpusGlobalConfigProbe"}}'
    for save_case in new shared; do
        save_root=$(mktemp -d "$TMPHOME/save.XXXXXX") || exit 1
        save_root="$save_root/global"
        if [ "$save_case" = shared ]; then
            mkdir "$save_root" && chmod 775 "$save_root" || exit 1
            expected_mode=775
        else
            expected_mode=700
        fi
        rc=0
        save_out=$(
            umask 002
            CLAUDE_CONFIG_DIR="$save_root" CACHE_DIR="$save_root/cache" \
                /bin/bash "$CORTADO" config --set MODULE_MODEL=false 2>&1
        ) || rc=$?
        assert_eq "$save_case global save succeeds" 0 "$rc"
        assert_eq "$save_case global save directory mode" "$expected_mode" "$(file_mode "$save_root")"
        assert_eq "$save_case global save file mode" 600 "$(file_mode "$save_root/cortado.conf")"
        assert_file_contains "$save_case global save writes the requested setting" 'MODULE_MODEL="false"' \
            "$save_root/cortado.conf"
        save_render=$(printf '%s' "$save_payload" | CLAUDE_CONFIG_DIR="$save_root" CACHE_DIR="$save_root/cache" \
            bounded_bash "$CORTADO" 2>/dev/null)
        if [ "$save_case" = shared ]; then
            assert_contains 'A save in a shared directory explains the setting cannot apply' \
                'Saved settings are inactive' "$save_out"
            assert_contains 'A save in a shared directory leaves the model visible' OpusGlobalConfigProbe "$save_render"
            assert_contains 'A save in a shared directory leaves a visible refusal' 'Config refused' "$save_render"
        else
            assert_not_contains 'A first save under umask 002 hides the model' OpusGlobalConfigProbe "$save_render"
            assert_not_contains 'A first save under umask 002 renders without a refusal' 'Config refused' "$save_render"
        fi
    done
fi

if section_is migration; then
    # --- Migration from Barista (pre-rename file names) ---
    echo ""
    echo "--- Barista migration ---"
    MIG_DIR="$TMPHOME/mig-claude"
    mkdir -p "$MIG_DIR"
    printf '%s\n' 'COLOR_THEME="vibrant"' 'RATE_SHOW_PROGRESS_BAR="true"' > "$MIG_DIR/barista.conf"
    chmod 600 "$MIG_DIR/barista.conf"
    mig_show=$(CLAUDE_CONFIG_DIR="$MIG_DIR" "$CORTADO" config --show 2>&1)
    assert_contains "legacy barista.conf settings apply" "COLOR_THEME=vibrant" "$mig_show"
    assert_file_contains "barista.conf copied to cortado.conf" 'COLOR_THEME="vibrant"' "$MIG_DIR/cortado.conf"
    assert_eq "migrated cortado.conf keeps 600 mode" "600" "$(file_mode "$MIG_DIR/cortado.conf")"
    assert_file_contains "legacy barista.conf left in place" 'COLOR_THEME="vibrant"' "$MIG_DIR/barista.conf"

    # An existing cortado.conf is never overwritten by the legacy file
    printf '%s\n' 'COLOR_THEME="minimal"' > "$MIG_DIR/cortado.conf"
    chmod 600 "$MIG_DIR/cortado.conf"
    mig_show=$(CLAUDE_CONFIG_DIR="$MIG_DIR" "$CORTADO" config --show 2>&1)
    assert_contains "cortado.conf wins over barista.conf" "COLOR_THEME=minimal" "$mig_show"
    assert_file_contains "cortado.conf not overwritten" 'COLOR_THEME="minimal"' "$MIG_DIR/cortado.conf"

    # Project .barista.conf is honored (safe parser) when no .cortado.conf exists
    PROJ_MIG="$TMPHOME/proj-mig"
    mkdir -p "$PROJ_MIG"
    printf '%s\n' 'MODULE_ORDER="directory,model"' \
        'SEPARATOR="@@"' 'RATE_SHOW_PROGRESS_BAR="true"' > "$PROJ_MIG/.barista.conf"
    mig_json='{"workspace":{"current_dir":"'"$PROJ_MIG"'"},"model":{"display_name":"Test"}}'
    bounded_prefix
    mig_out=$(echo "$mig_json" | "${BOUNDED[@]}" "$CORTADO" 2>/dev/null)
    assert_contains "statusline reads project .barista.conf" "@@" "$mig_out"

    proj_show=$(cd "$PROJ_MIG" && "$CORTADO" config --project --show 2>&1)
    assert_contains "project --show reads .barista.conf" "proj-mig/.barista.conf" "$proj_show"
    if [ -f "$PROJ_MIG/.cortado.conf" ]; then
        echo "  FAIL: project --show should not create .cortado.conf"
        FAIL=$((FAIL + 1))
    else
        echo "  PASS: project --show does not create .cortado.conf"
        PASS=$((PASS + 1))
    fi
    (cd "$PROJ_MIG" && "$CORTADO" config --project --set COLOR_THEME=minimal >/dev/null 2>&1)
    assert_file_contains "project --set writes .cortado.conf" 'COLOR_THEME="minimal"' "$PROJ_MIG/.cortado.conf"
    assert_file_contains "project --set carries over .barista.conf extras" 'RATE_SHOW_PROGRESS_BAR="true"' "$PROJ_MIG/.cortado.conf"
fi

# The interactive path requires a TTY on both streams. Feed q to leave
# the module menu immediately after its first preview.
# first_preview <theme> <icons> [config line]...
first_preview() (
    CLAUDE_CONFIG_DIR=$(mktemp -d "$TMPHOME/preview.XXXXXX") || exit 1
    export CLAUDE_CONFIG_DIR CACHE_DIR="$CLAUDE_CONFIG_DIR/cache" TERM=xterm NO_COLOR=1
    printf '%s\n' "COLOR_THEME=$1" "USE_ICONS=$2" "${@:3}" > "$CLAUDE_CONFIG_DIR/cortado.conf"
    if [ "$(uname)" = Darwin ]; then
        script -q /dev/null /bin/bash "$CORTADO" config <<< q
    else
        # The shell started by script expands this path.
        # shellcheck disable=SC2016
        CORTADO_PREVIEW_SCRIPT="$CORTADO" script -q -c 'exec /bin/bash "$CORTADO_PREVIEW_SCRIPT" config' /dev/null <<< q
    fi | awk '/Preview:/ && !printed { print; printed=1 }'
)

if section_is preview; then
    preview=$(first_preview minimal true)
    assert_contains "minimal preview shows its words, marks and no icons" '| project | ctx ━━━── 42% | main | bash | Claude |' "$preview"
    assert_eq "minimal preview has no control character of ours" "$preview" \
        "$(printf '%s' "$preview" | LC_ALL=C tr -d '\000-\010\016-\032\034-\037')"
    preview=$(first_preview vibrant true)
    assert_contains "vibrant preview shows its icons and bar" '| 📂 project | 🎯 🟪🟪🟪⬜⬜ 42% | 🔀 main |' "$preview"
    assert_contains "vibrant preview keeps the default battery" '🔋 90%' "$preview"
    assert_contains "the preview shows a chosen icon and bar, not the theme's" '| 📁 project | 🎯 ▓▓▓░░ 42% | 🔀 main |' \
        "$(first_preview vibrant true 'DIRECTORY_ICON="📁"' 'PROGRESS_BAR_FILLED="▓"')"
    assert_contains "the no-icons preview still labels a chosen icon" '| DIR: project |' \
        "$(first_preview vibrant false 'DIRECTORY_ICON="📁"')"
    assert_contains "nerd preview shows its glyphs" $'| \xef\x81\xbc project | \xef\x83\xa4 ▰▰▰▱▱ 42% |' "$(first_preview nerd true)"
fi

if section_is overrides; then
    # theme_note <config line>...: what --show says about settings that win.
    theme_note() (
        CLAUDE_CONFIG_DIR=$(mktemp -d "$TMPHOME/note.XXXXXX") || exit 1
        export CLAUDE_CONFIG_DIR
        printf '%s\n' "$@" > "$CLAUDE_CONFIG_DIR/cortado.conf"
        "$CORTADO" config --show 2>&1 | grep 'override the'
    )
    assert_eq "show names what overrides the theme, equal to a default or not" \
        'These settings override the vibrant theme: STATUS_GREEN DIRECTORY_ICON PROGRESS_BAR_WIDTH' \
        "$(theme_note COLOR_THEME=vibrant 'DIRECTORY_ICON="📁"' STATUS_GREEN=ok PROGRESS_BAR_WIDTH=6 'DOCKER_ICON="🐳"')"
    assert_empty "show has no note when the theme sets everything" \
        "$(theme_note COLOR_THEME=nerd 'PROGRESS_BAR_FILLED="█"' PROGRESS_BAR_WIDTH=8)"
    assert_eq "show names the bar cell that keeps the theme's bar out" \
        'These settings override the minimal theme: PROGRESS_BAR_FILLED' \
        "$(theme_note COLOR_THEME=minimal 'PROGRESS_BAR_FILLED="▓"' 'PROGRESS_BAR_EMPTY="░"')"
    assert_empty "show has no note under the default theme" "$(theme_note COLOR_THEME=default GIT_ICON=G)"
    mkdir -p "$TMPHOME/note-project"
    printf '%s\n' COLOR_THEME=minimal GIT_ICON=G > "$TMPHOME/note-project/.cortado.conf"
    assert_contains "project show names a project setting" 'override the minimal theme: GIT_ICON' \
        "$(cd "$TMPHOME/note-project" && "$CORTADO" config --project --show 2>&1)"
fi

if section_is labels; then
    preview=$(first_preview monochrome true)
    assert_contains "monochrome preview labels the directory" '| DIR: project |' "$preview"
    assert_contains "monochrome preview labels context" '| CTX: ' "$preview"
    assert_contains "monochrome preview labels Git" '| GIT: main |' "$preview"
    assert_contains "monochrome preview labels the model" '| AI: Claude |' "$preview"
    preview=$(first_preview default false)
    assert_contains "no-icons preview labels the directory" '| DIR: project |' "$preview"
    assert_contains "no-icons preview labels the model" '| MODEL: Claude |' "$preview"
fi

section_results
