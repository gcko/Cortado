# Cortado - Claude Code Statusline

A modular, shell-based statusline for Claude Code CLI that displays real-time development information including context usage, rate limits, costs, git status, and more.

This file is the canonical repository contract for every agent (Claude Code, Codex, Antigravity). `CLAUDE.md` imports it, so keep Claude-only notes there and everything else here.

## Project Overview

Cortado began as a fork of [Barista](https://github.com/pstuart/Barista) (pstuart/Barista, MIT) and is now an independent project at `gcko/Cortado`, licensed Apache 2.0. The upstream MIT notice is kept in `NOTICE`, so don't remove it. Upstream issue references such as `#21`, `#24`, and `#28` in comments point to pstuart/Barista.

Cortado is a **Bash shell script** project (Bash 3.2+ compatible for macOS). It generates a customizable status line that Claude Code displays at the bottom of the terminal. The architecture is modular - each piece of information (git, battery, CPU, etc.) is handled by a separate module in the `modules/` directory.

## Architecture

```
Cortado/
├── cortado.sh          # Main entry point - loads config, modules, orchestrates output
├── cortado.conf        # Default configuration file (KEY=VALUE data)
├── install.sh          # Interactive installer with arrow key navigation
├── VERSION             # Version tracking (semver), edited only by a release
├── AGENTS.md           # This contract (canonical)
├── CLAUDE.md           # `@AGENTS.md` plus Claude-only notes
├── LICENSE, NOTICE     # Apache 2.0, and the upstream Barista MIT notice
├── lib/
│   ├── config-tui.sh   # Runtime config TUI (`cortado config`)
│   ├── doctor.sh            # `cortado doctor`: read-only install check, no network, writes nothing
│   ├── config-data.sh       # The one KEY=VALUE parser, typed keys and config policies
│   ├── config-permissions.sh # Ownership and mode checks for configs and user modules
│   ├── install-command.sh   # Installer only: creates and removes the `cortado` command
│   ├── install-migration.sh # Installer only: copies a Barista config to cortado.conf
│   ├── install-statusline.sh # Installer only: backs up, writes, restores and removes the statusLine
│   ├── install-update.sh    # Installer only: release check, verified download, update of the installed copy
│   ├── module-registry.sh    # Header discovery for renderer and catalogs
│   ├── platform.sh          # CORTADO_OS, the BSD/GNU stat and date helpers, and what the login shell finds on PATH
│   ├── semver.sh            # Version comparison for installer and update module
│   └── statusline-settings.sh # The statusLine entry in settings.json: read, classify, write, restore
├── modules/
│   ├── utils.sh        # Shared utility functions (MUST load first)
│   ├── directory.sh    # Current directory module
│   ├── context.sh      # Context window usage with progress bar
│   ├── git.sh          # Git branch and status
│   ├── project.sh      # Project type detection (Node, Rust, Python, etc.)
│   ├── model.sh        # Current Claude model info
│   ├── cost.sh         # Session cost and burn rate
│   ├── rate-limits.sh  # 5-hour and 7-day rate limit tracking
│   ├── time.sh         # Date and time display
│   ├── battery.sh      # Battery percentage (macOS)
│   ├── cpu.sh          # CPU usage
│   ├── memory.sh       # RAM usage
│   ├── disk.sh         # Disk space
│   ├── network.sh      # Network info
│   ├── node.sh         # Node.js version
│   ├── docker.sh       # Docker container status
│   ├── weather.sh      # Weather via wttr.in
│   ├── sandbox.sh      # Lock icon when in a macOS app sandbox
│   ├── version.sh      # Cortado version, shown briefly at the start of each session
│   ├── update.sh       # GitHub release check with a shorter retry interval on failure
│   └── ...             # Additional modules
├── tests/              # Standalone regression tests and shared assertions
├── .claude/skills/     # Repository development skills (canonical; see "Repository skills")
├── .agents/skills/     # Relative symlinks to .claude/skills/* so Codex reads the same skills
├── .shellcheckrc       # ShellCheck policy (see Testing)
├── demo.tape, demo.gif # VHS script and the README demo it renders (`vhs demo.tape`)
├── docs/               # User guides: install, configuration, custom modules, troubleshooting, migration
├── .github/workflows/  # ci.yml (pull requests and main) and release.yml (publishes a release)
├── .github/scripts/    # release.sh: build, draft, verify and publish, used by release.yml and the cortado-release skill
├── CHANGELOG.md        # Release history; the README keeps only the latest release
└── README.md           # Short user entry point that links into docs/
```

## How It Works

1. **Claude Code calls `cortado.sh`** with JSON input containing workspace info, model, context window data, etc.
2. **Configuration is loaded** in order of precedence:
   - Module enable defaults from the installed module headers and display fallbacks in `cortado.sh`
   - `cortado.conf` in script directory
   - `$CLAUDE_CONFIG_DIR/cortado.conf` (user overrides, defaults to `~/.claude/`)
   - `.cortado.conf` in current project directory (per-project overrides)

   When there is no `cortado.conf` entry, Cortado and the installer check `$CLAUDE_CONFIG_DIR/barista.conf` before copying it with its permissions intact. The renderer loads a trusted legacy file in place if the destination parent fails the check or copying fails. A project's `.barista.conf` is read only when that project has no `.cortado.conf`. Keep these fallbacks until Barista users have had time to migrate.

   Every config is data, read by one KEY=VALUE parser in `lib/config-data.sh`: `[export] KEY=VALUE` with unquoted words, `\` escapes, literal `'...'`, and `"..."` in which a backslash escapes only `$`, a backtick, `"` or another backslash, plus blank lines and `#` comments. Anything else (`$(...)`, backticks, `$VAR`, `$'...'`, a leading or post-colon `~`, functions, conditionals, continuation lines, several assignments on one line, lines over 4096 bytes) is never run; the line is skipped and reported in the debug log and `cortado config --show`, and `cortado config --migrate --dry-run` lists each with its line number without changing the file. Keys are typed: the core table in `config-data.sh` and each installed module's `@config KEY:type`, plus `MODULE_*` flags; a user module's `@config` keys count only under its own prefix. A packaged or user config line that the parser skips or whose value does not fit its type adds one `Config partly read` section, because sourcing might have rendered differently; an unknown name is only reported. `CORTADO_CONF_ALLOW_BASH=1`, read only from the environment Cortado starts with, sources the user config as Bash (after the same permission check) until 3.0.0 removes it, and the debug log and `cortado config --show` say so while it is on; the packaged and project configs are never sourced.

   Cortado and the installer use the same permission check before reading a trusted config. The resolved file must belong to the current user, with root also allowed for packaged config. Its parent must belong to the current user or root. Group or other write access is refused, except on a parent with the sticky bit. On macOS the same check reads ACLs from an `ls -led` piped into the check so it runs beside the `stat` call (macOS has no cheaper sign of an ACL) and must end with a per-call nonce: an `allow` entry granting anything beyond read-class rights to anyone but the current user refuses the file or parent, and an entry it cannot parse fails closed. Linux POSIX ACL write grants raise the mask, which already shows as group write bits. Unreadable permission metadata also causes a refusal, and so does a config whose nearest existing ancestor directory Cortado cannot search, since that hides whether the file exists; a config directory that does not exist stays silent. When packaged settings are unavailable, the renderer falls back to the module header defaults and its built-in display defaults, and adds one `Config refused` section when it rejects a config. Detailed reasons go to stderr and to the statusline's debug log when trusted settings enable it. Per-directory `.cortado.conf` goes through the same parser via `load_config_safe`, with the narrower project allowlist. Config-derived numerics are validated before they reach `bc`/URL sinks. `cortado config --project` uses the same safe parser.
3. **The platform is decided once** by `cortado_resolve_os` in `lib/platform.sh`, after the trusted configs and before modules load. `CORTADO_OS` is `darwin` or `linux` (WSL is `linux`), read from the build triple in `BASH_VERSINFO[5]`; no module calls `uname` or reads `OSTYPE`. The environment or a trusted config may force `CORTADO_OS=darwin` or `linux` (tests do); any other value is ignored, logged in debug mode, and the detected platform is used. The project config cannot set it. On any other platform the line reads `cortado: unsupported platform`. The BSD/GNU helpers there (`_file_mtime`, `cortado_file_mode`, `cortado_utc_epoch`) follow the real host, not a forced value.
4. **Modules are discovered** from their headers in `modules/` and in `$CLAUDE_CONFIG_DIR/cortado-modules/`. The renderer sources the installed scripts with `utils.sh` first. It sources user modules inside their execution subshell after the same check, except that a sticky parent does not exempt module code. Module refusals are reported only in debug mode.
5. **Modules are executed** in the order specified by `MODULE_ORDER` config, skipping any whose `@platforms` leaves out `CORTADO_OS`
6. **Output is concatenated** with the configured `SEPARATOR` and printed

**The render runs under a deadline.** `cortado_supervise` runs steps 2 to 6 in a background process group and prints the line itself. The render reports its progress as NUL-ended records on fd 19 (`cortado_record`), and only `finish_render` hands over the line, so nothing on the rendered path prints to stdout. If no line comes within `RENDER_TIMEOUT` seconds (1 to 60, default 6, plus 1 to 2 because Bash 3.2 counts whole seconds; time the machine sleeps doesn't count), the supervisor stops the group (TERM, then KILL after a second) and then prints the finished readings, `--` for each module that had not finished, and `Timed out: <name>`: whichever used the most time, a module or `startup`. That line follows `LAYOUT_MODE` too. With every reading in, it prints them without a note. A render that is killed first ends in `Stopped: <module>`, one that exits early (a Bash user config may) prints nothing more and gives its status, and one stuck before its modules prints `cortado: timed out while starting`. No earlier line is stored or reused. TERM, INT and HUP to the script stop the group too. Detached probes have their own session and carry on. A temp directory made on the rendered path has `$$` in its name, by which `stop_render` finds and removes it. Commands (`cortado config` and the rest) and a render whose stdin is a terminal are not supervised. Fds 3 to 9 belong to the stderr capture and the payload parser, 17 to 19 to the supervisor.

## Key Files

### `cortado.sh` (Main Entry Point)
- Resolves `CLAUDE_CONFIG_DIR` (env var or defaults to `$HOME/.claude`)
- Applies module enable defaults from the registry
- Loads configuration files in precedence order
- Loads all module files from `modules/`
- Resolves module function names and argument kinds from the registry
- Executes enabled modules and joins output with separator
- Adjusts separator spacing based on `DISPLAY_MODE`

### `modules/utils.sh` (Required Utilities)
- **Theme system**: `apply_theme()` sets icons and indicators based on `COLOR_THEME`
- **Cache system**: File-based caching for expensive operations. Weather, network, CPU, load, brightness, processes, Docker, and Node.js read fresh cache entries and show `--` during a detached refresh. Warm reads share a clock and file timestamp snapshot per render. Workers repair the owner-only directory before supplying readings, hold a nonblocking descriptor lock per probe, and publish via `cache_set`. Clearing readings preserves the lock files and invalidates pending publications. A watchdog bounds setup, the probe and its publication to five seconds, with one more second for writing a failure marker. Failed probes cool down for fifteen seconds for weather and WAN IP or five seconds for other probes.
- **Safe number handling**: `safe_int()`, `safe_divide()`, `safe_percent()`
- **Status indicators**: `get_status()` (3-level), `get_status_4level()` (4-level for rate limits)
- **Icon handling**: `get_icon()` respects `USE_ICONS` setting
- **ASCII mode**: with `USE_ICONS=false` or the monochrome theme, Cortado prints only ASCII of its own, apart from the progress bar. Use `ascii_glyph_reply` for a glyph that is not a leading icon. `tests/test_ascii_mode.sh` renders every module's states and fails until a new module lists its own
- **Progress bar**: `progress_bar()` generates visual bars
- **Payload parsing**: `main` parses the statusline payload once (`modules/payload.sh`, a single `jq` call) into read-only `CTX_*` variables that input modules read, with missing and null kept distinct from 0. Quota cache, credential and API reads share that one `jq` process. `json_get()` and `json_get_int()` remain for standalone use.
- **REPLY helpers**: `get_status`, `progress_bar` and the `safe_*` helpers set `REPLY` instead of being called through `$(...)`.
- **Display mode checks**: `is_compact()`
- **Logging**: `log_debug()` for debug mode

### `cortado.conf` (Configuration)
All settings are documented with comments. Key settings:
- `SEPARATOR` - Character(s) between modules (default: `" | "`)
- `RENDER_TIMEOUT` - Seconds a render may take (default: 6). Trusted configs or the environment only. `tests/lib/bounded.sh` exports 60, so a loaded machine does not turn a slow test render into a partial line
- `DISPLAY_MODE` - `"normal"`, `"compact"`, or `"verbose"`
- `COLOR_THEME` - `"default"`, `"minimal"`, `"vibrant"`, `"nerd"` or `"monochrome"`
- `USE_ICONS` - Enable/disable emoji icons
- `STATUS_STYLE` - `"emoji"`, `"ascii"`, or `"dots"`
- `MODULE_*` - Enable/disable individual modules
- `MODULE_ORDER` - Comma-separated list defining display order

## Color Themes

`apply_theme()` in `utils.sh` fills unset indicator and icon variables after config loading, so a value set in any config or the environment wins over the theme. The `default` theme uses the shipped display settings. The `monochrome` theme sets `STATUS_STYLE=ascii` and `USE_ICONS=false` to show ASCII labels and status indicators. `minimal`, `vibrant` and `nerd` have their own tables there, and `docs/configuration.md` shows each look. `tests/test_themes.sh` compares whole lines.

- The packaged `cortado.conf` lists each `*_ICON` it documents and `STATUS_GREEN/YELLOW/ORANGE/RED` as a comment. An active line there would hide the themes. The progress bar settings stay active, because the installer writes them too, so a theme replaces the shipped pair of cells, and leaves any other pair whole.
- `minimal` has no icon for some segments. A module whose segment reads without one writes `${GIT_ICON:-${_THEME_NO_ICON-🌿}}`: `minimal` sets `_THEME_NO_ICON` to nothing, and the module then prints no leading space and names a missing reading (`directory --`). A module that prints a bare number gets a short word in the `minimal` table instead.
- A new module's icon needs a row in the `minimal` and `nerd` tables. `vibrant` keeps the module's emoji unless its table says otherwise.
- Each theme's four status marks are different, not empty, and hold no space. A `nerd` status mark or bar cell must be ordinary Unicode, so it reads without a Nerd Font.

## Module Structure

A module defines its header before the first Bash statement. See [Adding a New Module](#adding-a-new-module) for the metadata.

```bash
# =============================================================================
# Module Name - Brief description
# =============================================================================
# Configuration options:
#   OPTION_NAME    - Description (default: value)
# =============================================================================

module_name() {
    local input="$1"  # JSON input (for modules that need it)

    # Get configuration with defaults
    local icon=$(get_icon "${MODULE_ICON:-📊}" "FALLBACK:")
    local some_option="${SOME_OPTION:-default}"

    # Do work...

    # Build and output result
    local result="$icon some_value"
    echo "$result"
}
```

### Module Types

1. **Input-dependent modules** (context, model, cost, rate-limits): Receive JSON input as `$1`
2. **Directory-dependent modules** (git, project): Receive current directory as `$1`
3. **Standalone modules** (time, battery, cpu): Take no arguments

### What a module prints when it does not know

A module that has no reading must say so, never print a value that reads as an all-clear. `rate-limits` prints `5h:-- 7d:--` (or `--` for the one window it lacks) rather than `0%`, and `context` prints `--` until Claude Code reports usage. Missing fields, failed fetches and stale caches must indicate the state of the reading. The optional gateway spend segment appears only when the payload supplies a usable reading. The `visual-review-and-fix` skill walks these cases.

## Display Modes

The `DISPLAY_MODE` setting affects multiple behaviors:

- **`normal`**: Balanced display with icons and key info, padded separators, spaces before status indicators
- **`compact`**: Minimal display, no separator padding, no spaces before status indicators
- **`verbose`**: Full display with all available information

## Status Indicators

Two systems for visual status:

1. **3-level** (`get_status`): green/yellow/red based on warning/critical thresholds
2. **4-level** (`get_status_4level`): green/yellow/orange/red for more granular rate limit display

Both respect `DISPLAY_MODE` for spacing and `STATUS_STYLE` for appearance (emoji/ascii/dots).

## Adding a New Module

Create `modules/mymodule.sh` and put the following metadata in its leading comment block. The renderer, installer, and config catalog read the same headers. `docs/custom-modules.md` is the user guide to the same headers, for modules kept in `cortado-modules/`; keep the two in step.

| Header | Meaning |
|---|---|
| `@cortado-module mymodule` | Module ID. Match the filename without `.sh` and use lowercase ASCII letters, digits, and hyphens. Replace hyphens with underscores in `module_mymodule` and `MODULE_MYMODULE`. Cortado reserves `order`, `utils`, and `payload`. |
| `@default false` | Default for the enable flag. The render still requires the ID in `MODULE_ORDER`. |
| `@args none` | Use `dir` for the resolved workspace directory or `payload` for the input JSON. |
| `@ttl 0` | Default probe cache lifetime in seconds. The module manages its cache. |
| `@timeout-ms 0` | Default probe timeout in milliseconds. The module manages its deadlines. |
| `@platforms darwin,linux` | Platforms the module has an implementation for: `darwin`, `linux`, or both. Elsewhere the renderer skips it, so a module with no Linux implementation declares `darwin` only. Branch inside a module on `$CORTADO_OS`, never on `uname` or `OSTYPE`. |
| `@config KEY:type` | A setting the config parser accepts, typed `bool` (`true`/`false` or the legacy on/off spellings), `int`, `number`, or `string`; an empty value always means the default. An installed module's keys are also project-safe. A user module's keys count only under its own prefix (`MYCUSTOM_*` for `mycustom`) and never name shell or runtime state. The module still validates values. |
| `@menu extra` | Optional category. Use `core`, `system`, `dev`, or `extra`. An optional number gives the menu position. |
| `@description My module` | Optional text for the installer and config catalog. |

Project config can turn a registered module off. Project order can reorder or omit trusted user selections. Sourcing a user module requires its ID in the trusted `MODULE_ORDER`. Its file and module directory must be owned by the current user. The file, module directory, and its parent must have no group or world write bits. Use a regular module directory. A file symlink can point to a checked target inside that directory.

## Coding Conventions

- **Bash 3.2+ compatible** - No associative arrays, use `case` statements instead
- **Use utility functions** - `safe_int()`, `json_get()`, etc. for safe operations
- **Local variables** - Always declare with `local` in functions
- **Quoting** - Always quote variables: `"$var"` not `$var`
- **Configuration pattern**: `local value="${CONFIG_VAR:-default}"`
- **Error handling** - Redirect stderr: `command 2>/dev/null`
- **Comments** - Document configuration options at module top
- **Global shell state** - A function that changes `IFS`, `set -f` or the working directory restores it before calling anything else, because modules run inside the caller's state

## Testing

Regression tests live in `tests/` and share the Bash assertions in `tests/lib/assert.sh`. Each suite runs standalone and sandboxes `CLAUDE_CONFIG_DIR` and `CACHE_DIR`. Use `/bin/bash` to exercise Bash 3.2 on macOS.

Run a test render through `bounded_bash` (`tests/lib/bounded.sh`), so a stall fails a check instead of the suite.

`tests/run-suites.sh` runs suites in parallel, `CORTADO_TEST_JOBS` at a time (default: the core count), each with its own `TMPDIR` and a 300 s limit (`SUITE_TIMEOUT`). Each suite leads its own process group: a suite that runs past its limit, or whose run is interrupted (Ctrl-C, a TERM to the runner or its group, a dead worker), has the whole group stopped (TERM, then KILL after 2 s), so nothing it started outlives the runner. A suite that starts its own process groups (`set -m`, `setsid`) must stop those itself. It prints a PASS, FAIL or TIMEOUT line per suite, then each failing suite's output as one block, and exits non-zero on any failure. Suites must stay safe to run side by side: no fixed paths outside their sandbox, ports, or process patterns another suite could match. A suite that calls jq or feeds cortado a payload field belongs in `tests/jq-suites.txt` (or there as a `!` exclusion with a reason), so the Apple jq pass runs it; `tests/test_run_suites.sh` fails otherwise.

`tests/render_processes.sh` holds two renders to a process budget per OS: the default one (Git repository, `package.json`, payload rate limits and a session ID) and a bare one, each after an unmeasured warm render. It counts by the gap between the process IDs of a fork before and after the render, so other processes can only raise a count: one sample within budget passes, and a busy machine needs a quiet moment or a longer series (`PROCESS_SAMPLES=600 PROCESS_SECONDS=100`). It first counts a script of 20 processes. A count below 20 fails with `PIDs are not sequential here`; no exact count, which a busy machine gives, fails with `Cannot calibrate the process counter`. Neither counts a render, so neither says anything about the budget. The budgets at the top of the script are the lowest counts measured, with no slack: a change that adds a process fails, so save one elsewhere or raise the budget and say why in the pull request; lower it when a change saves some. `/bin/bash tests/render_processes.sh <tree>` prints another tree's counts without a budget, for before-and-after figures. A `$(...)` costs a subshell and often a second process for the command, so return through `REPLY` on the render path (`echo_reply` gives what `$(...)` of an `echo` gave).

A check that fails intermittently goes into `tests/flaky.txt` and is turned off (skipped with a `SKIP (flaky)` line) until its tracking issue is fixed; `CORTADO_RUN_FLAKY=1` runs it anyway.
```bash
/bin/bash tests/test_utils.sh           # utils.sh helpers
/bin/bash tests/test_themes.sh          # each theme's lines, and what overrides a theme
/bin/bash tests/test_rate_limits.sh     # rate-limit parsers/backoff
/bin/bash tests/test_platform.sh        # CORTADO_OS, @platforms skipping, BSD/GNU helpers
/bin/bash tests/test_config_cli.sh      # cortado config CLI and Barista migration
/bin/bash tests/test_config_data.sh     # the KEY=VALUE parser, typed keys, Bash opt-in, --migrate --dry-run
/bin/bash tests/test_install_update.sh  # installer update flags, runtime copy, migration
/bin/bash tests/test_install_libs.sh    # the installer's lib/ files: each missing, cut off, and called directly
/bin/bash tests/test_render_deadline.sh # a stuck render prints a partial line and leaves nothing running
/bin/bash tests/test_doctor.sh          # cortado doctor: each check broken on purpose, read-only, no network
/bin/bash tests/test_release.sh         # release.sh and release.yml, with a faked GitHub: who may release, same bytes everywhere, retries
/bin/bash tests/test_burndown_load.sh   # the burndown skill's load control, with faked machine readings
/bin/bash tests/run-suites.sh           # all suites in parallel, or the suites named as arguments
/bin/bash tests/run-jq-variants.sh      # all suites with Homebrew jq, then the JSON suites with Apple jq on macOS
/bin/bash tests/render_processes.sh     # processes started by a default and a bare render, against this OS's budget
/bin/bash tests/render_timing.sh        # p50 and p95 for default renders with fresh caches, then while a weather request hangs
/bin/bash tests/all_modules_timing.sh   # p50 and p95 with all modules enabled and warm probe caches
```

Lint with `shellcheck`. `.shellcheckrc` disables SC2155, SC2034, SC2059, SC2001, SC2012, SC1090, SC2129, SC2086, and SC2002 project-wide. See upstream pstuart/Barista#21 for the original policy.

Test the statusline manually, in a sandbox config dir:
```bash
echo '{"workspace":{"current_dir":"'$PWD'"},"model":{"display_name":"Test"},"output_style":{"name":"default"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":10000}}}' | CLAUDE_CONFIG_DIR="$(mktemp -d)" ./cortado.sh
```

Never run a worktree's `cortado.sh` against the real `~/.claude`: it writes `cortado-cache/`, and the Barista migration copies `barista.conf` to `cortado.conf` on first run.

Enable debug mode:
```bash
DEBUG_MODE="true"  # In config
# Logs to $CLAUDE_CONFIG_DIR/cortado.log: each module's stderr, prefixed with its name
# (otherwise discarded, never printed into the line); rotates at 1 MiB to cortado.log.1
# Needs perl. Output written after a module returns (a background child) is dropped.
```

## Pre-PR Checks

[Cortado's GitHub Actions workflow](.github/workflows/ci.yml) runs on every pull request and on pushes to `main`. It checks macOS system Bash 3.2 with Homebrew and Apple jq, and Ubuntu. Each suite runs under a 300 s limit. Every job first runs `tests/render_processes.sh`, then the timing steps, both before the suites, so they measure a quiet runner. On Ubuntu the default-render timing (60 samples) blocks above p95 200 ms, a regression guard, except while `ci:render-p95` is quarantined in `tests/flaky.txt` (then it is reported only). Ubuntu's runner measures 66-130 ms (152 ms on its slowest host type); the macOS runner swings between about 134 and 462 ms on the same code, so its default-render timing is informational (owner decision, 2026-11-26, on #94). A second series of 60 renders while a weather request hangs, and the warm all-modules timing, are reported but do not gate. The ShellCheck comparison runs once, in the macOS Homebrew job, with Homebrew's ShellCheck (the version a developer Mac runs): lint results don't depend on the OS, and Ubuntu's older packaged ShellCheck counts indirectly called functions as SC2317, so its counts would not match the local check. Windows is not supported (owner decision, 2026-11-25, on #24), so CI does not run it. Releases are built and published by [`release.yml`](.github/workflows/release.yml), driven by the `cortado-release` skill.

The `CI result` job is the one check for the `main` ruleset to require. It needs every test job, always runs, and fails unless each succeeded (`tests/ci-required-result.sh`), so a new test job belongs in its `needs` list. The Apple jq job always completes, but on a pull request it skips its suites when `tests/ci-apple-jq.sh` finds that no changed file can affect them: docs (other than `docs/custom-modules.md`, whose recipe a suite runs), Markdown outside `lib/`, `modules/`, `tests/` and `.github/`, `.claude/`, the licence files, the demo, and suites not listed in `tests/jq-suites.txt`. Any other path, a push to `main`, or a change list it cannot determine runs them. A suite that starts reading a repository file on that skip list needs that file added to the script. The Homebrew jq job caches its ShellCheck binary under a key naming the runner image; only pushes to `main` write the cache and only pull requests read it.

Run the local checks below from the repository root before opening a pull request and again before merging. Paste their output into the pull request's `## Verification` section. This is the canonical local gate.

```bash
# 1. Every regression suite, each standalone, in parallel (CORTADO_TEST_JOBS caps the jobs)
/bin/bash tests/run-suites.sh && echo "tests: all green"

# 2. Bash syntax on every shipped and test script
for f in *.sh lib/*.sh modules/*.sh tests/*.sh tests/lib/*.sh .github/scripts/*.sh; do /bin/bash -n "$f" || echo "SYNTAX: $f"; done

# 3. ShellCheck: no more findings than the merge base had
/bin/bash <<'BASH'
set -euo pipefail
merge_base=$(git merge-base origin/main HEAD)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/base"
git archive "$merge_base" | tar -x -C "$scratch/base"
sc() (
    cd "$1" || exit 1
    shopt -s nullglob
    local_status=0
    shellcheck -f json *.sh lib/*.sh modules/*.sh tests/*.sh tests/lib/*.sh .github/scripts/*.sh > "$2" || local_status=$?
    if [ "$local_status" -gt 1 ]; then
        cat "$2" >&2
        exit "$local_status"
    fi
    jq -es 'if length == 1 and (.[0] | type == "array") then .[0] | length else error("Expected one ShellCheck diagnostics array") end' "$2" || {
        local_status=$?
        cat "$2" >&2
        exit "$local_status"
    }
)
base_count=$(sc "$scratch/base" "$scratch/base.json")
head_count=$(sc . "$scratch/head.json")
printf 'shellcheck findings: base %s, head %s\n' "$base_count" "$head_count"
if [ "$head_count" -gt "$base_count" ]; then
    cat "$scratch/head.json"
    exit 1
fi
BASH

# 4. Render smoke in a sandbox config dir (never the real ~/.claude)
sb=$(mktemp -d)
echo '{"workspace":{"current_dir":"'"$PWD"'"},"model":{"display_name":"Test"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":10000}}}' \
  | CLAUDE_CONFIG_DIR="$sb" /bin/bash ./cortado.sh
rm -rf "$sb"
```

A FAIL or SYNTAX line, or a failed ShellCheck comparison, blocks the pull request. A change to what the statusline prints also owes the `visual-review-and-fix` walk, and a change to docs owes `sync-docs`.

## PR Workflow

1. Branch from `origin/main` (never commit to `main`). Use a worktree under `.claude/worktrees/` for parallel work.
2. Write the failing test first, then the change.
3. Run the Pre-PR Checks above, then `sync-docs` for any doc the change made false.
4. Title the pull request with the shipped behaviour in a plain sentence that could go straight into release notes ("Show a stale marker on cached rate limits"). Conventional-commit prefixes are fine; issue numbers belong in the body.
5. The body carries `Closes #N` for each issue it finishes (`Part of #N` for a partial step), a short summary, and a `## Verification` section naming what ran and what it printed.
6. Pull requests are squash-merged. Never edit `VERSION` outside a release.

## Versioning and Releases

`VERSION` is the single source of truth, and only a release changes it. The README version badge, the README footer, the README "What's New" section (with the release also added to `CHANGELOG.md`) and the version assertion in `tests/test_config_cli.sh` follow it in the same release commit. Releases are `vX.Y.Z` tags on `gcko/Cortado` with a GitHub Release. The installer reads `releases/latest` from `gcko/Cortado`, which is also the `update` module's default `UPDATE_REPO`. Merging `release/vX.Y.Z` starts `.github/workflows/release.yml`, which builds the files from the merge commit, attests their provenance and drafts the Release. It publishes only after the owner creates the tag through the `cortado-release` skill, which owns the procedure. No workflow creates a tag, and nothing is drafted from a pull request, a fork or a branch other than `main`. A manual run of the workflow is always a dry run.

The local clone may carry `v1.x` tags inherited from pstuart/Barista that do not exist on `gcko/Cortado` and are not ancestors of `main`. Read release tags from the remote (`git ls-remote --tags origin`), never from `git tag -l`.

## Calibrating Effort

Review depth follows risk, not size.

| Tier | Applies to | Review |
|---|---|---|
| Self-verify | Docs, comments, tests only, or a display tweak that adds no input, config key or file write | The author's own read of the diff and the Pre-PR Checks |
| Two lenses plus an arbiter | Everything else (the default) | Two independent reviewers, then an arbiter that reproduces each finding |
| Full adversarial | Config loading and sourcing (`load_config`, `load_config_safe`, the config-tui writer and allowlists), credential handling (`.credentials.json`, the OAuth token), any network call (`curl` in rate-limits, weather, network, update, the installer's download), anything `install.sh` writes to `settings.json` or deletes, the release workflow and `.github/scripts/release.sh`, cache and history file permissions | Reviewers who try to break it, with mutation tests of every new guard |

A layer that nothing calls yet is reviewed together with the layer that makes it reachable, at the higher of their tiers.

## Parallel Work

- Each builder works in its own worktree under `.claude/worktrees/`, never in the main checkout.
- These files are contention surfaces; two in-flight branches must not both edit one: `cortado.sh`, `cortado.conf`, `lib/config-tui.sh`, `install.sh`, `modules/utils.sh`, `README.md`, `AGENTS.md`. Adding or renaming a module touches most of them (see "Adding a New Module"), so module work is one branch at a time.
- Tests are sandboxed and safe to run concurrently. A manual render or a live session must use its own `CLAUDE_CONFIG_DIR`.
- Stop what you start: tmux sessions, `claude` processes started for a live-session walk, delegated `codex`/`agy` runs. A `claude` process can take a few seconds to exit after its tmux session is killed; check by name (`pgrep -fl <pattern>`) before calling it gone or orphaned.

## Repository Skills

Development skills live in `.claude/skills/` (canonical). Each `.agents/skills/<name>` is a relative symlink to `../../.claude/skills/<name>` so Codex and Claude Code read one body, and each skill carries `agents/openai.yaml` for Codex. They are not shipped by the installer.

| Skill | Use it to |
|---|---|
| `burndown` | Plan, build, review and land a GitHub issue, issue list, parent tree or milestone, with a sidecar that suggests issues to improve the skill |
| `cortado-release` | Choose the next version from what changed, cut the release and confirm it landed |
| `sync-docs` | Reconcile README, AGENTS.md and `cortado.conf` comments with the code before a pull request |
| `sync-project` | Keep GitHub milestone descriptions and issue bodies lean and current |
| `visual-review-and-fix` | Render the statusline as its reader sees it, with missing and stale data forced, before and after a change |

## Dependencies

- **Required**: `jq` (JSON processor; without it the line reads `cortado: jq missing`). `bc` is used by the opt-in temperature module. Perl runs the detached probes, handles Git and session cache metadata, and reads module stderr in debug mode (without it the debug log gets no module output).
- **Optional**: Various CLI tools for specific modules (docker, node, etc.)

## Custom Config Directory

Cortado respects the `CLAUDE_CONFIG_DIR` environment variable for users who have moved their Claude configuration from the default `~/.claude/`. This is resolved once in `cortado.sh` and inherited by all modules:

```bash
CLAUDE_CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
```

Files stored in this directory:
- `cortado.conf` - User config overrides
- `cortado-modules/` - User module scripts
- `cortado-cache/` - Cache for expensive operations (weather, network, etc.)
- `cortado.log` - Debug log (when `DEBUG_MODE="true"`), rotated at 1 MiB to `cortado.log.1`
- `.usage_history` - Rate limit history for projections

Modules also include their own `${CLAUDE_CONFIG_DIR:-$HOME/.claude}` fallback for robustness if sourced independently.

## Rate Limits Module

The rate limits module (`rate-limits.sh`) is the most complex:
- Reads usage from the statusline payload first: Claude Code sends `rate_limits.five_hour` and `rate_limits.seven_day` (`used_percentage`, `resets_at` in Unix seconds) after a session's first turn (seen in 2.1.330). `_usage_from_payload` reshapes them into the usage API's shape, so one renderer serves both sources. This needs no credential and makes no request, on any platform
- Appends gateway spend from `rate_limits.spend_limit` independently of the 5-hour and 7-day windows. Claude Code receives `used_percentage` with each response and refreshes the optional `used_usd` and `limit_usd` about every five minutes while requests are active. Cortado shows both readings when usable, with the configured usage indicator on the reported percentage, or shows either reading alone. It omits the segment when neither reading is usable or when `limit_usd` is numeric and zero or less
- Until the first turn, or when the payload lacks either window, shows its `5h:-- 7d:--` placeholder or falls back to the Anthropic OAuth usage API with the token in `$CLAUDE_CONFIG_DIR/.credentials.json`, and only when that file is owner-only. It never reads the macOS Keychain
- A payload reading is never written to the shared usage cache, and records a history point at most once per `RATE_CACHE_TTL`. The API path caches responses and serves the last cached reading (up to 24 hours old) when a fetch fails; a window whose `resets_at` has passed shows `--`, from either source
- Backs off after 429 responses, honoring `Retry-After` headers
- Maintains history file for projection calculations
- Implements file size caps to prevent memory issues
- Shows 4-level color indicators for usage thresholds, plus optional progress bars (`RATE_SHOW_PROGRESS_BAR`)

## Installation

The installer (`install.sh`) provides:
- Interactive module selection with arrow key navigation
- Live preview rendered by Cortado with sample input in a temporary config directory
- Multiple presets (minimal, developer, etc.)
- Auto-update checking from GitHub
- Backup/restore of previous statusline
- Copies `cortado.sh`, `VERSION`, `modules/`, `lib/` (required for `cortado config` and `cortado setup`) and `install.sh` (which `cortado update` and `cortado uninstall` run)

`./install.sh --check-update`, `./install.sh --check`, and `./install.sh --update` exit with status 1 and print `Could not determine the latest version` if they cannot find a release.

Archive updates download the tagged Release's `SHA256SUMS` and `Cortado-source.zip` assets. Each download has a 5-second connection deadline and a 60-second total deadline. The installer verifies the published SHA-256 before extracting the archive. An unavailable checksum or a mismatch aborts the update before any files are replaced. The release workflow publishes both assets, along with `get-cortado.sh`, which is also listed in `SHA256SUMS`, and attests all three. The installer does not check the attestation.
