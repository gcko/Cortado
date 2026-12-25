# shellcheck shell=bash
# =============================================================================
# Utils Module - Shared utility functions
# =============================================================================
# This module provides common functions used by all other modules.
# It must be loaded first before any other modules.
# =============================================================================

# The payload and fixed-point helpers also serve the incomplete-install path.
# shellcheck source=modules/payload.sh
. "${BASH_SOURCE[0]%utils.sh}payload.sh"

# =============================================================================
# PLATFORM
# =============================================================================
# CORTADO_OS and the BSD/GNU stat and epoch helpers live in lib/platform.sh.
# cortado.sh loads it and resolves CORTADO_OS once, before modules load. A
# module sourced on its own (tests) gets the helpers here, and CORTADO_OS is
# resolved from the host unless the caller forced one. Do not reload over a
# trusted config's replacement of a helper.
if ! declare -F cortado_resolve_os >/dev/null; then
    # shellcheck source=lib/platform.sh
    . "${BASH_SOURCE[0]%utils.sh}../lib/platform.sh"
    cortado_resolve_os
fi

# =============================================================================
# CACHE SYSTEM
# =============================================================================
# Simple file-based caching for expensive operations (weather, network, etc.)

CACHE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/cortado-cache"

# Initialize cache directory
init_cache() {
    if [ ! -d "$CACHE_DIR" ]; then
        mkdir -p "$CACHE_DIR" 2>/dev/null
    fi
    # Always re-assert owner-only mode. #34 chmod'd only on create, so a
    # pre-existing world-readable ~/.claude/cortado-cache (older install or
    # permissive umask) was never repaired. Cache key names (weather, wan_ip,
    # rate_limits_usage, update_check…) must not leak to other local users.
    if [ -d "$CACHE_DIR" ]; then
        chmod 700 "$CACHE_DIR" 2>/dev/null
    fi
}

# Get cached value if not expired
# Usage: cache_get <key> [max_age_seconds]
# Returns: cached value or empty string if expired/missing
cache_get() {
    local key="$1"
    local max_age="${2:-${CACHE_MAX_AGE:-60}}"

    # Reject keys that attempt path traversal (".."). Flat keys that happen
    # to contain a single "/" (e.g. "rate_limits/1337") are legitimate file
    # names inside the flat CACHE_DIR and are allowed.
    case "$key" in
        *..*) return 1 ;;
    esac

    local cache_file="$CACHE_DIR/${key}"

    if [ ! -f "$cache_file" ]; then
        return 1
    fi

    # Check age
    local file_time
    file_time=$(_file_stat %m %Y "$cache_file")

    if [ "$file_time" -eq 0 ]; then
        return 1
    fi

    local current_time
    current_time=$(date +%s)
    local age=$((current_time - file_time))

    # A non-numeric max_age (from an untrusted .cortado.conf setting
    # CACHE_MAX_AGE, or a direct bad arg) would otherwise make the
    # comparison below silently fail and treat any cache — no matter how
    # old — as fresh. Treat a non-numeric max_age as a miss.
    case "$max_age" in
        ''|*[!0-9]*) return 1 ;;
    esac

    if [ "$age" -gt "$max_age" ] 2>/dev/null; then
        # Cache expired
        return 1
    fi

    # Return cached value
    cat "$cache_file" 2>/dev/null
    return 0
}

# Publish a writer's stdout as an owner-only file, without truncating the
# destination for readers. Stage beside the destination for a same-filesystem
# rename. The subshell keeps the cleanup trap out of the caller's shell.
_atomic_write_file() {
    local target="$1"
    local staging
    shift

    (
        # mv would move the staging file into an existing directory.
        [ ! -d "$target" ] || return 1
        umask 077
        staging=$(mktemp "${target}.XXXXXX" 2>/dev/null) || return 1
        trap 'rm -f -- "$staging" 2>/dev/null' EXIT
        trap 'exit 143' TERM
        # Once renamed there is no staging file left to remove.
        "$@" >| "$staging" && mv -f -- "$staging" "$target" && trap - EXIT
    ) 2>/dev/null
}

# Set cache value
# Usage: cache_set <key> <value>
cache_set() {
    local key="$1"
    local value="$2"

    # Reject keys that attempt path traversal (".."). Flat keys that happen
    # to contain a single "/" (e.g. "rate_limits/1337") are legitimate file
    # names inside the flat CACHE_DIR and are allowed.
    case "$key" in
        *..*) return 1 ;;
    esac

    init_cache

    local cache_file="$CACHE_DIR/${key}"
    # init_cache made the directory of a flat key.
    case "$key" in
        */*)
            local cache_dirname
            cache_dirname=$(dirname "$cache_file")
            mkdir -p "$cache_dirname" 2>/dev/null ;;
    esac
    _atomic_write_file "$cache_file" printf '%s\n' "$value"
}

# Render from a fresh reading, or return with an empty REPLY and start a
# refresh. A failed probe has its own short TTL and leaves no reading behind.
# cached_probe <key> <ttl> <failure-ttl> <module-file> <probe> [args...]
_probe_entry_exists() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ -s "$1" ]
}

# Modules run in separate subshells. Share the directory check, clock and
# timestamp snapshot across enabled probes in a render.
_probe_clock='' _probe_clock_seconds='' _probe_mtimes='' _probe_directory=''
_probe_node_runtime='' _probe_npm_runtime='' _probe_node_digest='' _probe_npm_digest=''
_probe_docker_selection=''
_snapshot_probe_cache() {
    [ -d "$CACHE_DIR" ] && [ ! -L "$CACHE_DIR" ] || return 0
    local snapshot before=$SECONDS node_identity="" npm_identity=""
    if [ "${MODULE_NODE:-false}" = true ]; then
        if [ "${NODE_SHOW_VERSION:-true}" = true ]; then
            if declare -F node >/dev/null; then
                _probe_node_runtime=node
                node_identity=$(declare -f node)
            else
                _probe_node_runtime=$(type -P node) || _probe_node_runtime=
            fi
        fi
        if [ "${NODE_SHOW_NPM:-false}" = true ]; then
            if declare -F npm >/dev/null; then
                _probe_npm_runtime=npm
                npm_identity=$(declare -f npm)
            else
                _probe_npm_runtime=$(type -P npm) || _probe_npm_runtime=
            fi
        fi
    fi
    snapshot=$(perl -MFcntl=:mode -e "${_docker_selection_source:-}" -e '
        my ($path, $docker, $node, $node_fn, $npm, $npm_fn, $pwd, $path_env) = @ARGV;
        my @dir = lstat($path);
        if (!@dir || !S_ISDIR($dir[2]) || $dir[4] != $> || ($dir[2] & 07777) != 0700) {
            print "repair";
            exit 0;
        }
        print "private\n";
        # Metadata lines start with "@", which no cache name below can.
        if ($node ne "" || $npm ne "") {
            require Digest::SHA;
            print "\@node ", Digest::SHA::sha256_hex(join("\0", $node, $node_fn, $pwd, $path_env)), "\n"
                if $node ne "";
            print "\@npm ", Digest::SHA::sha256_hex(join("\0", $npm, $npm_fn, $pwd, $path_env)), "\n"
                if $npm ne "";
        }
        if ($docker eq "true" && defined &docker_selection) {
            my ($digest, $selected) = docker_selection();
            print "\@docker $digest $selected\n" if defined $digest;
        }
        opendir(my $dir, $path) or exit 1;
        for (my $i=0; $i < 128 && defined(my $name = readdir($dir)); $i++) {
            next unless $name =~ /\A[a-zA-Z0-9_-]+\z/;
            my @entry = lstat("$path/$name");
            print "$name $entry[9]\n" if @entry && S_ISREG($entry[2]) && $entry[7];
        }
    ' -- "$CACHE_DIR" "${MODULE_DOCKER:-false}" "$_probe_node_runtime" "$node_identity" \
        "$_probe_npm_runtime" "$npm_identity" "$PWD" "$PATH" 2>/dev/null) || return 0
    if [ "$snapshot" = repair ]; then
        _probe_directory=repair
        return 0
    fi

    _probe_directory=private
    _probe_clock=$(date +%s) || _probe_clock=
    _probe_clock_seconds=$SECONDS
    local entries=$'\n'"$snapshot"$'\n'
    local marker
    for marker in node npm docker; do
        if [[ "$entries" == *$'\n'"@$marker "* ]]; then
            local value=${entries#*$'\n'"@$marker "}
            value=${value%%$'\n'*}
            case "$marker" in
                node) _probe_node_digest=$value ;;
                npm) _probe_npm_digest=$value ;;
                docker) _probe_docker_selection=$value ;;
            esac
        fi
    done
    # Fall back to exact reads if the sample straddled a seconds boundary.
    if [ "$before" -ne "$_probe_clock_seconds" ]; then
        _probe_clock=
        return 0
    fi
    _probe_mtimes="$entries"
}

_probe_dir_private() {
    local mode
    [ -d "$CACHE_DIR" ] && [ -O "$CACHE_DIR" ] && [ ! -L "$CACHE_DIR" ] || return 1
    mode=$(_file_stat %Lp %a "$CACHE_DIR")
    [ "$mode" = 700 ]
}

_probe_entry_fresh() {
    local file="$1" now="$2" ttl="$3" stamp marker=$'\n'"${1##*/} "
    _probe_entry_exists "$file" || return 1
    # Entries published since the snapshot and standalone callers can read
    # the mtime directly.
    if [[ "$_probe_mtimes" == *"$marker"* ]]; then
        stamp=${_probe_mtimes#*"$marker"}
        stamp=${stamp%%$'\n'*}
    elif [[ "${BASH_VERSINFO[5]}" == *-darwin* ]]; then
        stamp=$(/usr/bin/stat -f %m "$file" 2>/dev/null) || return 1
    else
        stamp=$(stat -c %Y "$file" 2>/dev/null) || return 1
    fi
    [[ "$stamp" =~ ^[1-9][0-9]{0,10}$ && "$now" =~ ^[1-9][0-9]{0,10}$ ]] &&
        [ "$now" -ge "$stamp" ] && [ "$((now - stamp))" -lt "$ttl" ]
}

cached_probe() {
    local key="$1" ttl="$2" failure_ttl="$3" module_file="$4"
    shift 4
    REPLY=
    case "$key" in ''|*[!a-zA-Z0-9_-]*) return ;; esac
    [ ! -L "$CACHE_DIR" ] || return 0

    local file="$CACHE_DIR/$key" now
    if { _probe_entry_exists "$file" || _probe_entry_exists "$file-failed"; } &&
       { [ "$_probe_directory" = private ] ||
         { [ -z "$_probe_directory" ] && _probe_dir_private; }; }; then
        if [[ "$_probe_clock" =~ ^[1-9][0-9]{0,10}$ ]]; then
            now=$((_probe_clock + SECONDS - _probe_clock_seconds))
        else
            now=$(date +%s) || now=
        fi
        if _probe_entry_fresh "$file" "$now" "$ttl"; then
            # Older caches may have no trailing newline.
            IFS= read -r REPLY < "$file" || :
            [ -z "$REPLY" ] || return 0
        fi
        _probe_entry_fresh "$file-failed" "$now" "$failure_ttl" && return 0
    fi

    # The worker imports trusted tool overrides, but does not re-source config.
    # shellcheck disable=SC2016
    local probe_script='
        module=$1
        shift
        . "$module" || exit 1
        "$@"
    '
    # shellcheck disable=SC2016
    local write_script='
        . "$1" || exit 1
        CACHE_DIR=$2
        cache_set "$3" "$4"
    '
    (
        umask 077
        local tool
        for tool in awk brightness curl docker grep head hostname ioreg iostat ipconfig \
            networksetup node npm nproc ps sed sleep sysctl uptime xbacklight; do
            if declare -F "$tool" >/dev/null; then export -f "${tool?}"; fi
        done
        exec perl -MFcntl=:DEFAULT,:flock,:mode -MPOSIX=setsid,setpgid,_exit \
            -MTime::HiRes=alarm,clock_gettime,CLOCK_MONOTONIC -e "$_probe_lock_source" -e '
            use strict;
            use warnings;
            my ($dir, $key, $ttl, $failure_ttl, $run, $write, $utils, $module, @probe) = @ARGV;
            defined(setsid()) or exit 1;

            # Each command and its descendants run in the watchdog group.
            # The watchdog keeps all inherited locks until the group is killed.
            sub bounded {
                my ($seconds, $task) = @_;
                return 1 if $seconds <= 0;
                # Below one microsecond, alarm() sets a zero timer, which disarms it.
                $seconds = 0.001 if $seconds < 0.001;
                pipe(my $stop, my $notify) or return 1;
                my $worker = fork();
                defined($worker) or return 1;
                if (!$worker) {
                    close $notify;
                    defined(setpgid(0, 0)) or _exit(1);
                    my $group = $$;
                    my $watchdog = fork();
                    defined($watchdog) or _exit(1);
                    # Both sides set it, so the watchdog is outside the group
                    # before the task starts.
                    setpgid($watchdog, $watchdog) if $watchdog;
                    if (!$watchdog) {
                        # A process that is forking can miss a group kill (seen
                        # on macOS), and its child then runs on in the group.
                        # The watchdog leaves the group so it can repeat the
                        # kill until no member is left, keeping its inherited
                        # locks until then.
                        setpgid(0, 0);
                        my $terminate = sub {
                            alarm 0;
                            for (1 .. 200) {
                                kill("KILL", -$group) or last;
                                select(undef, undef, undef, 0.01);
                            }
                            _exit(1);
                        };
                        $SIG{ALRM} = $terminate;
                        alarm $seconds;
                        # EOF means the supervisor died. The alarm still applies.
                        sleep($seconds + 1) unless sysread($stop, my $byte, 1);
                        $terminate->();
                    }
                    close $stop;
                    _exit($task->());
                }
                close $stop;
                my $status = waitpid($worker, 0) == $worker ? $? : 1;
                local $SIG{PIPE} = "IGNORE";
                syswrite($notify, ".");
                return $status;
            }

            my $deadline = clock_gettime(CLOCK_MONOTONIC) + 5;
            local $SIG{ALRM} = sub { _exit(1) };
            alarm 5;
            my $needs_setup = !private_dir($dir);
            alarm 0;
            if ($needs_setup) {
                bounded($deadline - clock_gettime(CLOCK_MONOTONIC), sub {
                    my @entry = lstat($dir);
                    if (!@entry) {
                        require File::Path;
                        eval { File::Path::make_path($dir, { mode => 0700 }); };
                    } else {
                        return 1 unless S_ISDIR($entry[2]) && $entry[4] == $>;
                        return 1 if system("chmod", "700", $dir);
                    }
                    return !private_dir($dir);
                }) == 0 or exit 1;
            }

            my $remaining = $deadline - clock_gettime(CLOCK_MONOTONIC);
            exit 1 if $remaining <= 0;
            alarm $remaining;
            my $lock = cache_lock("$dir/$key-lock") or exit 1;
            flock($lock, LOCK_EX|LOCK_NB) or exit 0;
            # Keep the descriptor even after an exec or supervisor death.
            fcntl($lock, F_SETFD, 0) or exit 1;

            sub fresh {
                my ($path, $ttl) = @_;
                my @stat = lstat($path);
                return 0 unless @stat && S_ISREG($stat[2]) && $stat[7];
                my $age = time - $stat[9];
                return $age >= 0 && $age < $ttl;
            }
            exit 0 if fresh("$dir/$key", $ttl) || fresh("$dir/$key-failed", $failure_ttl);

            # Clearing removes the pending marker while holding the same lock
            # used for publication. The probe lock keeps the marker unique to
            # this refresh even when a clear invalidates it mid-request.
            my $pending = "$dir/.$key-pending";
            unlink($pending) or !lstat($pending) or exit 1;
            my $transaction = "$dir/.probe-clear-lock";
            my $publish = sub {
                my ($target, $value) = @_;
                my $guard = cache_lock($transaction) or return 1;
                flock($guard, LOCK_EX) or return 1;
                # lstat, so a symlink in place of the marker reads as a clear.
                my @marker = lstat($pending);
                return 0 unless @marker && S_ISREG($marker[2]);
                fcntl($guard, F_SETFD, 0) or return 1;
                exec "/bin/bash", "-c", $write, "publish", $utils, $dir, $target, $value;
                return 1;
            };

            alarm 0;
            if (bounded($deadline - clock_gettime(CLOCK_MONOTONIC), sub {
                {
                    my $guard = cache_lock($transaction) or return 1;
                    flock($guard, LOCK_EX) or return 1;
                    # A marker this worker cannot claim is not its own: stop
                    # quietly, without a request or a failure entry.
                    sysopen(my $marker, $pending, O_WRONLY|O_CREAT|O_EXCL, 0600) or return 0;
                }
                open(my $result, "-|", "/bin/bash", "-c", $run, "probe", $module, @probe)
                    or return 1;
                local $/;
                my $value = <$result>;
                close($result) or return 1;
                return 1 unless defined($value);
                $value =~ s/\n+\z//;
                return length($value) ? $publish->($key, $value) : 1;
            })) {
                bounded(1, sub { $publish->("$key-failed", "--") });
            }
        ' -- "$CACHE_DIR" "$key" "$ttl" "$failure_ttl" "$probe_script" "$write_script" \
            "${BASH_SOURCE[0]}" "$module_file" "$@"
    # Do not keep the render's jq request and response pipes open.
    ) 6<&- 7>&- </dev/null >/dev/null 2>&1 &
    return 0
}

# Shared by refresh and clear. Descriptor metadata checks precede chmod so
# a cache pathname cannot redirect a lock or chmod to another file.
# shellcheck disable=SC2016
_probe_lock_source='
    sub private_dir {
        my @entry = lstat($_[0]);
        return @entry && S_ISDIR($entry[2]) && $entry[4] == $> && ($entry[2] & 07777) == 0700;
    }
    sub cache_lock {
        sysopen(my $lock, $_[0], O_WRONLY|O_CREAT|O_NOFOLLOW|O_NONBLOCK, 0600) or return;
        my @entry = stat($lock);
        return unless @entry && S_ISREG($entry[2]) && $entry[3] == 1 && $entry[4] == $>;
        return unless ($entry[2] & 07777) == 0600 || chmod(0600, $lock);
        return $lock;
    }
'

# Clear a named entry or all readings while retaining the lock inodes.
# Usage: cache_clear [key]
cache_clear() {
    local key="${1:-}"
    case "$CACHE_DIR" in ''|/) return 1 ;; esac
    case "$key" in *..*|*-lock) return 1 ;; esac
    [ ! -L "$CACHE_DIR" ] || return 1
    [ -d "$CACHE_DIR" ] || return 0

    # shellcheck disable=SC2016
    perl -MFcntl=:DEFAULT,:flock,:mode -MFile::Path=remove_tree \
        -e "$_probe_lock_source" -e '
        my ($dir, $key) = @ARGV;
        private_dir($dir) or exit 1;
        umask 077;
        my $guard = cache_lock("$dir/.probe-clear-lock") or exit 1;
        alarm 2;
        flock($guard, LOCK_EX) or exit 1;
        if (length $key) {
            my $pending = $key;
            $pending =~ s/-failed\z//;
            if ($pending =~ /\A[a-zA-Z0-9_-]+\z/) {
                unlink("$dir/.$pending-pending") or !lstat("$dir/.$pending-pending") or exit 1;
            }
            exit !(unlink("$dir/$key") || !lstat("$dir/$key"));
        }

        opendir(my $cache, $dir) or exit 1;
        while (defined(my $entry = readdir($cache))) {
            next if $entry eq "." || $entry eq ".." || $entry =~ /-lock\z/;
            my $path = "$dir/$entry";
            if (-d $path && !-l $path) {
                remove_tree($path, { safe => 1, error => \my $errors });
                exit 1 if @$errors;
            } else {
                unlink($path) or !lstat($path) or exit 1;
            }
        }
    ' -- "$CACHE_DIR" "$key" 2>/dev/null
}

# =============================================================================
# COLOR THEME SYSTEM
# =============================================================================
# Themes define the visual style of status indicators and icons.
# Call apply_theme() after loading config. A value set in any config, or in the
# environment, wins over the theme, so a theme fills only what is empty.

# _theme_default <setting> <theme value>
_theme_default() {
    if [ -z "${!1:-}" ]; then
        printf -v "$1" '%s' "$2"
    elif [ "${!1}" != "$2" ]; then
        _THEME_OVERRIDES="$_THEME_OVERRIDES $1"
    fi
}

# _theme_bar <filled cell> <empty cell> [width]
# The installer and the packaged config always write the bar, so the shipped
# values there say nothing about what the user chose. The two cells are a pair:
# with one of the user's own in place, both cells and the width stay as set.
_theme_bar() {
    local chosen=
    case "${PROGRESS_BAR_FILLED:-}" in ''|'█'|"$1") ;; *) chosen=" PROGRESS_BAR_FILLED" ;; esac
    case "${PROGRESS_BAR_EMPTY:-}" in ''|'░'|"$2") ;; *) chosen="$chosen PROGRESS_BAR_EMPTY" ;; esac
    if [ -n "$chosen" ]; then
        _THEME_OVERRIDES="$_THEME_OVERRIDES$chosen"
        return 0
    fi
    PROGRESS_BAR_FILLED=$1 PROGRESS_BAR_EMPTY=$2
    [ -n "${3:-}" ] || return 0
    [ "${PROGRESS_BAR_WIDTH:-}" != 8 ] || PROGRESS_BAR_WIDTH=
    _theme_default PROGRESS_BAR_WIDTH "$3"
}

# Besides the settings, a theme may set these for the modules:
#   _THEME_NO_ICON      - set (and empty) when a setting left empty means no icon
#                         rather than the module's own emoji
#   _THEME_PROJECT_ICON - one icon for every project type, or none if empty
#   _THEME_DOCKER_ON, _THEME_DOCKER_OFF - Docker's two status marks
#   _THEME_OVERRIDES    - settings that kept another value than the theme's
apply_theme() {
    local theme="${COLOR_THEME:-default}"
    unset _THEME_NO_ICON _THEME_PROJECT_ICON _THEME_DOCKER_ON _THEME_DOCKER_OFF
    _THEME_OVERRIDES=

    # ASCII mode looks the same under every theme that draws glyphs.
    case "$theme" in
        minimal|vibrant|nerd) [ "${USE_ICONS:-true}" = "true" ] || theme=default ;;
    esac

    # Each theme has a different mark, never empty, for each status level. The
    # status helpers join and split the marks at spaces.
    case "$theme" in
        minimal)
            # No icons. A short word where a number alone would be ambiguous.
            _THEME_NO_ICON=
            _THEME_PROJECT_ICON=
            _theme_default STATUS_GREEN '·'
            _theme_default STATUS_YELLOW '!'
            _theme_default STATUS_ORANGE '!!'
            _theme_default STATUS_RED '!!!'
            _theme_default DIRECTORY_ICON ''
            _theme_default GIT_ICON ''
            _theme_default GIT_FILE_ICON ''
            _theme_default MODEL_ICON ''
            _theme_default MODEL_THINKING_ICON ''
            _theme_default COST_ICON ''
            _theme_default COST_TPM_ICON ''
            _theme_default TIME_DATE_ICON ''
            _theme_default TIME_CLOCK_ICON ''
            _theme_default CONTEXT_ICON ctx
            _theme_default CONTEXT_COMPACT_ICON '↻'
            _theme_default PROJECT_DEV_ICON dev
            _theme_default PROJECT_BUILD_ICON build
            _theme_default BATTERY_ICON bat
            _theme_default BATTERY_LOW_ICON 'bat low'
            _theme_default BATTERY_CRITICAL_ICON 'bat crit'
            _theme_default BATTERY_CHARGING_ICON '+'
            _theme_default SANDBOX_ICON sandbox
            _theme_default VERSION_ICON cortado
            _theme_default UPDATE_ICON update
            _theme_default CPU_ICON cpu
            _theme_default MEMORY_ICON mem
            _theme_default DISK_ICON disk
            _theme_default NETWORK_ICON net
            _theme_default LOAD_ICON load
            _theme_default UPTIME_ICON up
            _theme_default TEMP_ICON temp
            _theme_default BRIGHTNESS_ICON light
            _theme_default PROC_ICON procs
            _theme_default DOCKER_ICON docker
            _theme_default NODE_ICON node
            _theme_bar '━' '─'
            _THEME_DOCKER_ON=$STATUS_GREEN _THEME_DOCKER_OFF=-
            ;;

        vibrant)
            # Colour from emoji, and a shape for each level. All are always two
            # columns wide, with no variation selector. The other icons stay.
            _theme_default STATUS_GREEN '✅'
            _theme_default STATUS_YELLOW '🔔'
            _theme_default STATUS_ORANGE '🔥'
            _theme_default STATUS_RED '🚨'
            _theme_default DIRECTORY_ICON '📂'
            _theme_default CONTEXT_ICON '🎯'
            _theme_default CONTEXT_COMPACT_ICON '🧹'
            _theme_default GIT_ICON '🔀'
            _theme_default MODEL_ICON '🧠'
            _theme_default COST_ICON '💸'
            _theme_default TIME_DATE_ICON '📆'
            _theme_default TIME_CLOCK_ICON '⏰'
            _theme_default BATTERY_CRITICAL_ICON '🚨'
            _theme_default MEMORY_ICON '🧮'
            # Five, because these squares are two columns wide.
            _theme_bar '🟪' '⬜' 5
            _THEME_DOCKER_ON=$STATUS_GREEN
            ;;

        nerd)
            # Icons from a Nerd Font (the codepoints are the same in 2.3 and
            # 3.4), as bytes because an editor may not show them. The marks and
            # the bar are plain Unicode, so they read without that font too.
            _theme_default STATUS_GREEN '✓'
            _theme_default STATUS_YELLOW '▲'
            _theme_default STATUS_ORANGE '▲▲'
            _theme_default STATUS_RED '✗'
            _theme_default DIRECTORY_ICON $'\xef\x81\xbc'  # F07C folder_open
            _theme_default CONTEXT_ICON $'\xef\x83\xa4'  # F0E4 tachometer
            _theme_default CONTEXT_COMPACT_ICON $'\xef\x81\xa6'  # F066 compress
            _theme_default GIT_ICON $'\xee\x82\xa0'  # E0A0 branch
            _theme_default GIT_FILE_ICON $'\xef\x83\xb6'  # F0F6 file_text_o
            _theme_default PROJECT_DEV_ICON $'\xef\x84\xb5'  # F135 rocket
            _theme_default PROJECT_BUILD_ICON $'\xef\x82\xad'  # F0AD wrench
            _theme_default MODEL_ICON $'\xef\x91\xb7'  # F477 hubot
            _theme_default MODEL_THINKING_ICON $'\xef\x83\xab'  # F0EB lightbulb_o
            _theme_default COST_ICON $'\xef\x83\x96'  # F0D6 money
            _theme_default COST_TPM_ICON $'\xef\x83\xa7 '  # F0E7 bolt; the number follows it directly
            _theme_default TIME_DATE_ICON $'\xef\x81\xb3'  # F073 calendar
            _theme_default TIME_CLOCK_ICON $'\xef\x80\x97'  # F017 clock_o
            _theme_default BATTERY_ICON $'\xef\x89\x80'  # F240 battery_full
            _theme_default BATTERY_LOW_ICON $'\xef\x89\x83'  # F243 battery_quarter
            _theme_default BATTERY_CRITICAL_ICON $'\xef\x89\x84'  # F244 battery_empty
            _theme_default BATTERY_CHARGING_ICON $'\xef\x87\xa6'  # F1E6 plug
            _theme_default SANDBOX_ICON $'\xef\x80\xa3'  # F023 lock
            _theme_default VERSION_ICON $'\xef\x83\xb4'  # F0F4 coffee
            _theme_default UPDATE_ICON $'\xef\x82\xaa'  # F0AA arrow_circle_up
            _theme_default CPU_ICON $'\xef\x8b\x9b'  # F2DB microchip
            _theme_default MEMORY_ICON $'\xee\x89\xa6'  # E266 chip
            _theme_default DISK_ICON $'\xef\x82\xa0'  # F0A0 hdd_o
            _theme_default NETWORK_ICON $'\xef\x82\xac'  # F0AC globe
            _theme_default LOAD_ICON $'\xef\x88\x81'  # F201 line_chart
            _theme_default UPTIME_ICON $'\xef\x80\x91'  # F011 power_off
            _theme_default TEMP_ICON $'\xef\x8b\x89'  # F2C9 thermometer_half
            _theme_default BRIGHTNESS_ICON $'\xef\x86\x85'  # F185 sun_o
            _theme_default PROC_ICON $'\xef\x82\x85'  # F085 cogs
            _theme_default DOCKER_ICON $'\xef\x8c\x88'  # F308 docker
            _theme_default NODE_ICON $'\xee\x9c\x98'  # E718 nodejs_small
            _THEME_PROJECT_ICON=$'\xef\x86\xb2'  # F1B2 cube
            _theme_bar '▰' '▱'
            _THEME_DOCKER_ON=$STATUS_GREEN _THEME_DOCKER_OFF=-
            ;;

        monochrome)
            # No color, pure ASCII - terminal friendly
            STATUS_GREEN="${STATUS_GREEN:-[OK]}"
            STATUS_YELLOW="${STATUS_YELLOW:-[~~]}"
            STATUS_ORANGE="${STATUS_ORANGE:-[!!]}"
            STATUS_RED="${STATUS_RED:-[XX]}"
            # ASCII text labels
            DIRECTORY_ICON="${DIRECTORY_ICON:-DIR:}"
            CONTEXT_ICON="${CONTEXT_ICON:-CTX:}"
            GIT_ICON="${GIT_ICON:-GIT:}"
            MODEL_ICON="${MODEL_ICON:-AI:}"
            COST_ICON="${COST_ICON:-\$:}"
            TIME_DATE_ICON="${TIME_DATE_ICON:-}"
            TIME_CLOCK_ICON="${TIME_CLOCK_ICON:-}"
            BATTERY_ICON="${BATTERY_ICON:-BAT:}"
            CPU_ICON="${CPU_ICON:-CPU:}"
            MEMORY_ICON="${MEMORY_ICON:-MEM:}"
            NODE_ICON="${NODE_ICON:-NODE:}"
            # ASCII progress bar
            PROGRESS_BAR_FILLED="${PROGRESS_BAR_FILLED:-#}"
            PROGRESS_BAR_EMPTY="${PROGRESS_BAR_EMPTY:--}"
            # Force ASCII status style
            STATUS_STYLE="ascii"
            USE_ICONS="false"
            ;;

        *)
            # default - Standard emoji (no changes needed, uses config defaults)
            # Status indicators use standard colored circles
            STATUS_GREEN="${STATUS_GREEN:-🟢}"
            STATUS_YELLOW="${STATUS_YELLOW:-🟡}"
            STATUS_ORANGE="${STATUS_ORANGE:-🟠}"
            STATUS_RED="${STATUS_RED:-🔴}"
            ;;
    esac
}


# Name of the icon variable apply_theme assigns for a module.
# Usage: _theme_icon_var <module>  (returns non-zero for an unknown module)
_theme_icon_var() {
    case "$1" in
        directory) printf '%s\n' DIRECTORY_ICON ;;
        context) printf '%s\n' CONTEXT_ICON ;;
        git) printf '%s\n' GIT_ICON ;;
        model) printf '%s\n' MODEL_ICON ;;
        cost) printf '%s\n' COST_ICON ;;
        time) printf '%s\n' TIME_CLOCK_ICON ;;
        battery) printf '%s\n' BATTERY_ICON ;;
        cpu) printf '%s\n' CPU_ICON ;;
        memory) printf '%s\n' MEMORY_ICON ;;
        node) printf '%s\n' NODE_ICON ;;
        disk) printf '%s\n' DISK_ICON ;;
        network) printf '%s\n' NETWORK_ICON ;;
        docker) printf '%s\n' DOCKER_ICON ;;
        sandbox) printf '%s\n' SANDBOX_ICON ;;
        version) printf '%s\n' VERSION_ICON ;;
        project) printf '%s\n' _THEME_PROJECT_ICON ;;
        *) return 1 ;;
    esac
}

# Glyph apply_theme would assign for one module when that icon variable is still unset.
# Prints nothing where the theme has no icon of its own.
# Usage: theme_default_icon <module> [theme]
theme_default_icon() {
    local module="$1"
    local theme="${2:-${COLOR_THEME:-default}}"
    local icons="${USE_ICONS:-true}"
    if [ "${USE_EMOJI:-true}" = "false" ]; then
        icons="false"
    fi
    # As in apply_theme: with icons off these themes print the default labels.
    case "$theme" in
        minimal|vibrant|nerd) [ "$icons" = "true" ] || theme=default ;;
    esac
    case "$theme" in
        minimal|vibrant|nerd|monochrome)
            # Derive the glyph from apply_theme itself so the preview cannot drift
            # from the real theme table. Only the theme's unset-variable fallback
            # is wanted here, so blank the variable in a subshell first.
            local var
            var=$(_theme_icon_var "$module") || return
            (
                COLOR_THEME="$theme"
                eval "unset $var"
                apply_theme
                eval "printf '%s\\n' \"\${$var-}\""
            )
            ;;
        *)
            if [ "$icons" = "false" ]; then
                case "$module" in
                    directory) printf '%s\n' "DIR:" ;;
                    context) printf '%s\n' "CTX:" ;;
                    git) printf '%s\n' "GIT:" ;;
                    model) printf '%s\n' "MODEL:" ;;
                    cost) printf '%s\n' "COST:" ;;
                    time) printf '%s\n' "TIME:" ;;
                    battery) printf '%s\n' "BAT:" ;;
                esac
            else
                case "$module" in
                    directory) printf '%s\n' "📁" ;;
                    context) printf '%s\n' "📊" ;;
                    git) printf '%s\n' "🌿" ;;
                    model) printf '%s\n' "🤖" ;;
                    cost) printf '%s\n' "💰" ;;
                    time) printf '%s\n' "🕐" ;;
                    battery) printf '%s\n' "🔋" ;;
                esac
            fi
            ;;
    esac
}

# Status glyph the preview should show for the active theme and STATUS_STYLE.
# Monochrome and USE_ICONS=false show the ASCII mark whatever STATUS_STYLE says.
theme_status_glyph() {
    local theme="${1:-${COLOR_THEME:-default}}"
    local style="${STATUS_STYLE:-emoji}"
    if [ "$theme" = "monochrome" ] || [ "${USE_ICONS:-true}" != "true" ]; then
        style="ascii"
    fi
    case "$style" in
        ascii) printf '%s\n' "[OK]" ;;
        dots) printf '%s\n' "●" ;;
        *)
            (
                COLOR_THEME="$theme"
                unset STATUS_GREEN
                apply_theme
                printf '%s\n' "$STATUS_GREEN"
            )
            ;;
    esac
}

# The sample progress bar the preview shows for the active theme.
theme_sample_bar() {
    case "${COLOR_THEME:-default}" in
        minimal|vibrant|nerd)
            (
                apply_theme
                full="${PROGRESS_BAR_FILLED:-█}" empty="${PROGRESS_BAR_EMPTY:-░}"
                printf '%s\n' "$full$full$full$empty$empty"
            )
            ;;
        *) printf '%s\n' "███░░" ;;
    esac
}

# =============================================================================
# STATUS INDICATORS
# =============================================================================

# Resolve status-indicator glyphs according to STATUS_STYLE.
# Usage: _status_style <levels>
#   levels 3 or 4 (4 includes the orange band); the ascii yellow label follows
#   the band count: 3-level → "[WARN]", 4-level → "[MED]"
_status_style_reply() {
    local levels="${1:-3}"
    local green="${STATUS_GREEN:-🟢}"
    local yellow="${STATUS_YELLOW:-🟡}"
    local orange="${STATUS_ORANGE:-🟠}"
    local red="${STATUS_RED:-🔴}"
    local ok="[OK]" caution="[WARN]" high="[HIGH]" critical="[CRIT]"
    [ "$levels" -ge 4 ] 2>/dev/null && caution="[MED]"

    local style="${STATUS_STYLE:-emoji}"
    # No dot is ASCII, so ASCII mode names the levels instead.
    if [ "${USE_ICONS:-true}" != "true" ] && [ "$style" = "dots" ]; then
        style=ascii
    fi

    case "$style" in
        ascii)
            green=$ok
            yellow=$caution
            orange=$high
            red=$critical
            ;;
        dots)
            green="●"
            yellow="●"
            orange="●"
            red="●"
            ;;
        *)
            ascii_glyph_reply "$green" "🟢" "$ok"; green=$REPLY
            ascii_glyph_reply "$yellow" "🟡" "$caution"; yellow=$REPLY
            ascii_glyph_reply "$orange" "🟠" "$high"; orange=$REPLY
            ascii_glyph_reply "$red" "🔴" "$critical"; red=$REPLY
            ;;
    esac

    if [ "$levels" -ge 4 ] 2>/dev/null; then
        REPLY="$green $yellow $orange $red"
    else
        REPLY="$green $yellow $red"
    fi
}

# Return the status indicator including its normal-mode separator.
get_status_reply() {
    local value warning critical
    safe_int_reply "$1" 0; value=$REPLY
    safe_int_reply "$2" 60; warning=$REPLY
    safe_int_reply "$3" 80; critical=$REPLY

    REPLY=
    [ "${USE_STATUS_INDICATORS:-true}" = "true" ] || return 0

    local green yellow red
    _status_style_reply 3
    IFS=$' \t\n' read -r green yellow red <<< "$REPLY"

    if [ "$value" -ge "$critical" ] 2>/dev/null; then
        REPLY=$red
    elif [ "$value" -ge "$warning" ] 2>/dev/null; then
        REPLY=$yellow
    else
        REPLY=$green
    fi
    [ "${DISPLAY_MODE:-normal}" = "compact" ] || REPLY=" $REPLY"
}

get_status() {
    get_status_reply "$@"
    echo "$REPLY"
}

# Return the green, yellow, orange or red band for rate-limit usage.
get_status_4level_reply() {
    local value low medium high
    safe_int_reply "$1" 0; value=$REPLY
    safe_int_reply "$2" 50; low=$REPLY
    safe_int_reply "$3" 75; medium=$REPLY
    safe_int_reply "$4" 95; high=$REPLY

    REPLY=
    [ "${USE_STATUS_INDICATORS:-true}" = "true" ] || return 0

    local green yellow orange red
    _status_style_reply 4
    IFS=$' \t\n' read -r green yellow orange red <<< "$REPLY"

    if [ "$value" -ge "$high" ] 2>/dev/null; then
        REPLY=$red
    elif [ "$value" -ge "$medium" ] 2>/dev/null; then
        REPLY=$orange
    elif [ "$value" -ge "$low" ] 2>/dev/null; then
        REPLY=$yellow
    else
        REPLY=$green
    fi
    [ "${DISPLAY_MODE:-normal}" = "compact" ] || REPLY=" $REPLY"
}

get_status_4level() {
    get_status_4level_reply "$@"
    echo "$REPLY"
}

# =============================================================================
# ICON HANDLING
# =============================================================================

# Get icon based on USE_ICONS setting
# Usage: get_icon <icon> <fallback_text>
get_icon_reply() {
    if [ "${USE_ICONS:-true}" = "true" ]; then
        REPLY="$1"
    else
        REPLY="${2:-}"
    fi
}

get_icon() {
    get_icon_reply "$@"
    echo "$REPLY"
}

# A mark that is not a module icon. With USE_ICONS off, the glyph Cortado ships
# takes its ASCII form; any other value is the user's own and is kept. A copy of
# an older packaged config sets the shipped glyphs, so a set value alone says
# nothing.
# Usage: ascii_glyph_reply <value> <shipped glyph> <ascii form>
ascii_glyph_reply() {
    REPLY=$1
    if [ "${USE_ICONS:-true}" != "true" ] && [ "$1" = "$2" ]; then
        REPLY=$3
    fi
}

# =============================================================================
# STRING UTILITIES
# =============================================================================

# Truncate string to max length
# Usage: truncate_string <string> <max_length>
truncate_string_reply() {
    local str="$1"
    local max_len
    safe_int_reply "$2" 0; max_len=$REPLY

    if [ "$max_len" -gt 0 ] && [ ${#str} -gt "$max_len" ]; then
        # Before 4.2 a negative length is an error that ends the caller, which
        # is the whole module when this is not in a capture (#121).
        if [ "$max_len" -lt 3 ]; then
            case "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}" in
                3.*|4.0|4.1) REPLY=; return 0 ;;
            esac
        fi
        local truncated="${str:0:$((max_len-3))}"
        REPLY="${truncated}..."
    else
        REPLY=$str
    fi
}

truncate_string() {
    truncate_string_reply "$@"
    echo "$REPLY"
}

# =============================================================================
# DISPLAY MODE CHECKS
# =============================================================================

# Check if in compact mode (global or module-specific)
# Usage: is_compact <module_compact_var>
is_compact() {
    local module_compact="${1:-false}"

    if [ "${DISPLAY_MODE:-normal}" = "compact" ] || [ "$module_compact" = "true" ]; then
        return 0  # true
    fi
    return 1  # false
}

# =============================================================================
# PROGRESS BAR
# =============================================================================

# Generate a progress bar
# Usage: progress_bar <percentage> [width] [filled_char] [empty_char]
progress_bar_reply() {
    local percent width
    decimal_int_reply "$1" 0; percent=$REPLY
    safe_int_reply "${2:-}" "${PROGRESS_BAR_WIDTH:-8}"; width=$REPLY
    local filled_char="${3:-${PROGRESS_BAR_FILLED:-█}}"
    local empty_char="${4:-${PROGRESS_BAR_EMPTY:-░}}"

    # Clamp percentage to 0-100
    if [ "$percent" -lt 0 ]; then percent=0; fi
    if [ "$percent" -gt 100 ]; then percent=100; fi

    # Preserve the shell diagnostic for a malformed configured width, then
    # omit the bar so the module can still show the measured percentage.
    if [ "$width" -gt 0 ]; then
        decimal_int_reply "$width" 8; width=$REPLY
    elif [ "$width" -le 0 ] 2>/dev/null; then
        width=8
    else
        REPLY=
        return 0
    fi

    local filled=$((percent * width / 100))
    local empty=$((width - filled))

    local bar=""
    local i=0
    while [ $i -lt $filled ]; do
        bar="${bar}${filled_char}"
        i=$((i + 1))
    done
    i=0
    while [ $i -lt $empty ]; do
        bar="${bar}${empty_char}"
        i=$((i + 1))
    done

    REPLY=$bar
}

progress_bar() {
    progress_bar_reply "$@"
    echo "$REPLY"
}

# =============================================================================
# TIME FORMATTING
# =============================================================================

# Format seconds into a compact cooldown/countdown string: "1h 5m", "45m", or
# "30s" (sub-minute). Distinct from format_time_remaining, which reports
# relative units ("1d 0h", "now") and omits the seconds tier.
format_cooldown() {
    local secs
    safe_int_reply "$1" 0; secs=$REPLY

    if [ "$secs" -ge 3600 ]; then
        echo "$((secs / 3600))h$((secs % 3600 / 60))m"
    elif [ "$secs" -ge 60 ]; then
        echo "$((secs / 60))m"
    else
        echo "${secs}s"
    fi
}

# Format seconds into human-readable time (e.g., "2h 15m" or "3d 5h")
format_time_remaining_reply() {
    local seconds
    safe_int_reply "$1" 0; seconds=$REPLY

    if [ "$seconds" -le 0 ]; then
        REPLY=now
        return
    fi

    local days=$((seconds / 86400))
    local hours=$(((seconds % 86400) / 3600))
    local minutes=$(((seconds % 3600) / 60))

    if [ "$days" -gt 0 ]; then
        REPLY="${days}d ${hours}h"
    elif [ "$hours" -gt 0 ]; then
        REPLY="${hours}h ${minutes}m"
    else
        REPLY="${minutes}m"
    fi
}

format_time_remaining() {
    format_time_remaining_reply "$@"
    echo "$REPLY"
}

# =============================================================================
# NUMBER FORMATTING
# =============================================================================

# Format large numbers with k/M suffix
format_number_reply() {
    local num
    safe_int_reply "$1" 0; num=$REPLY

    if [ "$num" -ge 1000000 ]; then
        REPLY="$((num / 1000000))M"
    elif [ "$num" -ge 1000 ]; then
        REPLY="$((num / 1000))k"
    else
        REPLY=$num
    fi
}

format_number() {
    format_number_reply "$@"
    echo "$REPLY"
}

# =============================================================================
# LOGGING
# =============================================================================

# Best-effort debug logging. The lock covers both the size check and append so
# concurrent refreshes cannot each rotate the same log.
log_debug() {
    [ "${DEBUG_MODE:-false}" = "true" ] || return 0
    local log_file="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/cortado.log"
    local lock="$log_file-lock" limit=1048576
    local LC_ALL=C  # Count bytes, including for messages that contain Unicode.
    local entry size

    (
        umask 077
        # A single unusually large diagnostic still fits in one generation.
        entry="[$(date '+%Y-%m-%d %H:%M:%S')] $1"
        entry="${entry:0:$((limit - 1))}"$'\n'

        # Keep the lock inode independent of the rotating log. The kernel
        # releases the lock when the inherited descriptor closes.
        [ ! -L "$lock" ] && { [ ! -e "$lock" ] || [ -f "$lock" ]; } || return 1
        exec 9>>"$lock" || return 1
        if command -v flock >/dev/null 2>&1; then
            flock -w 5 9
        else
            perl -MFcntl=:flock -e 'open(my $lock, ">&=9") or exit 1; alarm 5; exit(!flock($lock, LOCK_EX))'
        fi || return 1

        # Only append to a regular log. Protect logs left by older versions
        # before we append or move them into the previous generation.
        [ ! -L "$log_file" ] || return 1
        if [ -e "$log_file" ]; then
            [ -f "$log_file" ] && chmod 600 "$log_file" || return 1
            size=$(wc -c < "$log_file") || return 1
            if [ "$((size + ${#entry}))" -gt "$limit" ]; then
                [ ! -d "$log_file.1" ] && mv -f -- "$log_file" "$log_file.1" || return 1
            fi
        fi
        printf '%s' "$entry" >> "$log_file"
    ) 2>/dev/null || :
}

# =============================================================================
# JSON PARSING HELPERS
# =============================================================================

# Safely extract JSON value with default
# Usage: json_get <json> <path> [default]
# Note: Requires jq
json_get() {
    local json="$1"
    local path="$2"
    local default="${3:-}"

    if [ -z "$json" ] || [ "$json" = "null" ]; then
        echo "$default"
        return
    fi

    local value
    value=$(echo "$json" | jq -r "$path // empty" 2>/dev/null)

    if [ -z "$value" ] || [ "$value" = "null" ]; then
        echo "$default"
    else
        echo "$value"
    fi
}

# Safely extract numeric JSON value
# Usage: json_get_int <json> <path> [default]
json_get_int() {
    local json="$1"
    local path="$2"
    local default="${3:-0}"

    local value
    value=$(json_get "$json" "$path" "$default")
    safe_int "$value" "$default"
}
