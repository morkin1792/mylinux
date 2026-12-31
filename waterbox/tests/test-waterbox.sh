#!/usr/bin/env bash
# Waterbox release regression tests. These tests never boot, stop, reset, or enter
# a real box; privileged/runtime paths are checked as generated code or with mocks.
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WB=$(realpath "$HERE/../waterbox")
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

count=0
pass=0
skip=0
fail() { printf 'not ok - %s\n' "$*" >&2; exit 1; }
ok() { count=$((count + 1)); pass=$((pass + 1)); printf 'ok %d - %s\n' "$count" "$*"; }
skip_test() { count=$((count + 1)); skip=$((skip + 1)); printf 'ok %d - %s # SKIP\n' "$count" "$*"; }
assert_eq() {
    local expected=$1 actual=$2 label=$3
    [[ "$actual" == "$expected" ]] || fail "$label (expected '$expected', got '$actual')"
}
assert_has() {
    local haystack=$1 needle=$2 label=$3
    [[ "$haystack" == *"$needle"* ]] || fail "$label (missing '$needle')"
}
extract() {
    local start=$1 end=$2 output=$3
    awk -v start="$start" -v end="$end" '
        $0 ~ start { copying=1; next }
        copying && $0 ~ end { exit }
        copying { print }
    ' "$WB" > "$output"
    [[ -s "$output" ]] || fail "could not extract $start ... $end"
}

printf 'TAP version 13\n'

# The outer script and every generated program must parse in its target shell.
bash -n "$WB"
ok "outer Bash syntax"

extract "cat <<'HELPER'" '^HELPER$' "$TMP/helper.bash"
bash -n "$TMP/helper.bash"
ok "generated privileged helper Bash syntax"
awk '/^_valid_env_id\(\)/ { c=1 } c && /^# --- end env identity/ { exit } c { print }' "$WB" > "$TMP/env.bash"
[[ -s "$TMP/env.bash" ]] || fail "could not extract env identity block"

extract "cat <<'FIRE'" '^FIRE$' "$TMP/fire.sh"
sh -n "$TMP/fire.sh"
ok "generated in-box scheduler helper syntax"

extract '^_statusline_body' '^SL$' "$TMP/statusline.sh"
sh -n "$TMP/statusline.sh"
ok "generated statusline POSIX shell syntax"

extract "<<'RESUMEPY'" '^RESUMEPY$' "$TMP/waterbox-resume"
python3 -m py_compile "$TMP/waterbox-resume"
ok "generated session-restore helper Python syntax"

extract "<<'WBRC'" '^WBRC$' "$TMP/waterbox-rc"
bash -n "$TMP/waterbox-rc"
ok "generated waterbox-rc Bash syntax"

extract "wb_tee .*[.]zshrc.*<<'EOF'" '^EOF$' "$TMP/zshrc"
if command -v zsh >/dev/null 2>&1; then
    zsh -n "$TMP/zshrc"
    ok "generated zshrc syntax"
else
    skip_test "generated zshrc syntax (zsh unavailable)"
fi
# Agent temp files must not accumulate on the RAM-backed /tmp. The exported path and
# the tmpfiles rule that creates and age-cleans it have to name the same directory.
assert_has "$(cat "$TMP/zshrc")" 'export CLAUDE_CODE_TMPDIR=/var/tmp/claude' \
    "zshrc moves Claude Code temp files off /tmp"
assert_has "$(cat "$TMP/zshrc")" ' TMPDIR=/var/tmp/claude' \
    "zshrc moves the temp files of everything else off /tmp"
assert_has "$(grep -F 'd /var/tmp/claude ' "$WB")" \
    '"d /var/tmp/claude 0700 $USER_NAME $USER_NAME 7d"' \
    "tmpfiles rule creates and age-cleans the Claude Code temp dir"
assert_has "$(cat "$TMP/zshrc")" 'known_marketplaces.json' \
    "zshrc self-heals pre-1.9 marketplace installLocation paths"
assert_has "$(cat "$TMP/zshrc")" 'cmd=(claude --resume "$id")' "zshrc reopens a restored Claude chat"
assert_has "$(cat "$TMP/zshrc")" 'cmd=(codex resume "$id")' "zshrc reopens a restored Codex chat"
assert_has "$(cat "$TMP/zshrc")" 'unset WB_RESUME_AGENT WB_RESUME_ID WB_RESUME_DIR WB_RESUME_BUSY WB_RESUME_RUN' \
    "zshrc consumes the restore variables so later shells do not reopen the chat"

extract "cat <<'AGENTENV_HEAD'" '^AGENTENV_HEAD$' "$TMP/agent-head.zsh"
extract "cat <<'AGENTENV'" '^AGENTENV$' "$TMP/agent-body.zsh"
{
    printf '%s\n' "$(cat "$TMP/agent-head.zsh")"
    printf '%s\n' "AGENT_ENV_REGISTRY=('claude|Claude Code|claude|CLAUDE_CONFIG_DIR|settings.json|.claude|projects')"
    printf '%s\n' "$(cat "$TMP/agent-body.zsh")"
} > "$TMP/agent-env.zsh"
if command -v zsh >/dev/null 2>&1; then
    zsh -n "$TMP/agent-env.zsh"
    ok "generated agent-env zsh syntax"
    # A new account gets the base CLAUDE.md; an existing one never does, and a failed
    # download still creates the account.
    [[ -s "$HERE/../default-CLAUDE.md" ]] || fail "default-CLAUDE.md is missing"
    mkdir -p "$TMP/ae-home/.agent-env/claude/old"
    (cd "$TMP" && env -u TMUX -u AGENT_ENV_PROFILE -u CLAUDE_ENV_PROFILE \
        HOME="$TMP/ae-home" zsh -fc '
            source "$1"
            AGENT_ENV_CLAUDE_MD_URL="file://$2"
            agent-env add new; agent-env add old; agent-env load old
            AGENT_ENV_CLAUDE_MD_URL="file://$2.missing"
            agent-env add offline' zsh "$TMP/agent-env.zsh" "$HERE/../default-CLAUDE.md") > "$TMP/ae.out" 2>&1 \
        || fail "agent-env add: $(cat "$TMP/ae.out")"
    ae="$TMP/ae-home/.agent-env/claude"
    cmp -s "$HERE/../default-CLAUDE.md" "$ae/new/CLAUDE.md" || fail "new account did not get the base CLAUDE.md"
    [[ ! -e "$ae/old/CLAUDE.md" ]] || fail "existing account was given a CLAUDE.md"
    [[ -d "$ae/offline" && -z "$(find "$ae/offline" -name 'CLAUDE.md*')" ]] || fail "failed CLAUDE.md download left a file"
    assert_has "$(cat "$TMP/ae.out")" "To add it later:" "failed CLAUDE.md download is reported"
    ok "agent-env gives the base CLAUDE.md to new accounts only"
else
    skip_test "generated agent-env zsh syntax (zsh unavailable)"
fi

extract "cat <<'COMPLETION'" '^COMPLETION$' "$TMP/completion.zsh"
if command -v zsh >/dev/null 2>&1; then
    zsh -n "$TMP/completion.zsh"
    ok "generated zsh completion syntax"
else
    skip_test "generated zsh completion syntax (zsh unavailable)"
fi

awk -v dir="$TMP" '
    /<<'\''PY'\''/ { n++; copying=1; next }
    copying && /^PY$/ { copying=0; next }
    copying { print > (dir "/embedded-" n ".py") }
' "$WB"
py_count=0
for py in "$TMP"/embedded-*.py; do
    [[ -e "$py" ]] || continue
    python3 -m py_compile "$py"
    py_count=$((py_count + 1))
done
assert_eq 4 "$py_count" "embedded Python block count"
ok "all embedded safe-read and mount-helper Python programs compile"

extract "wb_tee .*[.]tmux[.]conf.*<<'EOF'" '^EOF$' "$TMP/tmux.conf"
if command -v tmux >/dev/null 2>&1; then
    tmux_socket="waterbox-test-$$"
    tmux -L "$tmux_socket" -f "$TMP/tmux.conf" new-session -d
    assert_eq on "$(tmux -L "$tmux_socket" show -gv mouse)" "tmux mouse setting"
    assert_eq external "$(tmux -L "$tmux_socket" show -sv set-clipboard)" "tmux clipboard setting"
    tmux -L "$tmux_socket" kill-server
    ok "generated tmux config loads with scrolling and safe clipboard mode"
else
    skip_test "generated tmux config load (tmux unavailable)"
fi

# Read-only CLI commands and errors must not create ~/.waterbox as a side effect.
cli_home="$TMP/cli-home"
mkdir -p "$cli_home"
version=$(HOME="$cli_home" "$WB" --version)
assert_has "$version" "waterbox v" "version output"
[[ ! -e "$cli_home/.waterbox" ]] || fail "version created user state"
HOME="$cli_home" "$WB" --help >/dev/null
[[ ! -e "$cli_home/.waterbox" ]] || fail "help created user state"
set +e
unknown=$(HOME="$cli_home" "$WB" definitely-not-a-command 2>&1)
unknown_rc=$?
set -e
[[ "$unknown_rc" -ne 0 ]] || fail "unknown command succeeded"
assert_has "$unknown" "Unknown command" "unknown command diagnostic"
[[ ! -e "$cli_home/.waterbox" ]] || fail "unknown command created user state"
ok "read-only CLI inspection has no configuration side effects"

# Run the real parser/dispatcher with all effects stubbed. This tests option scope,
# arity, conflicts, and preservation of option-like literal values.
awk '/^# --- Argument parsing/{copying=1} copying{print}' "$WB" > "$TMP/parser.bash"
run_parser() {
    CONFIG_DIR="$TMP/parser-cfg" bash -c '
        set -e
        WATERBOX_GUI=0 WATERBOX_X11=0 WATERBOX_NO_GPU=0 WATERBOX_HERE=0
        WATERBOX_UNSAFE_HOST_ROOT=0 WATERBOX_VERSION=test
        _ensure_user_config() { echo INIT; }
        _valid_env_name() { case "$1" in ""|-*|*[!A-Za-z0-9._-]*) return 1 ;; esac; }
        _resolve_env() { echo "RESOLVE:${CLI_ENV_NAME:-}"; }
        _helper_current() { return 0; }
        env_cmd() { printf "CALL:env"; printf " <%s>" "$@"; echo; }
        status_all() { echo CALL:status-all; }
        help_env() { echo CALL:help-env; }
        log_error() { echo "ERR:$1"; exit 64; }
        show_help() { echo CALL:help; }
        help_start() { echo CALL:help-start; }
        help_share() { echo CALL:help-share; }
        help_wake() { echo CALL:help-wake; }
        help_schedule() { echo CALL:help-schedule; }
        start_sandbox() { printf "CALL:start:<%s>:gui=%s:here=%s:audio=%s:gamepad=%s:x11=%s\n" "${1:-}" "$WATERBOX_GUI" "$WATERBOX_HERE" "${WATERBOX_AUDIO:-0}" "${WATERBOX_GAMEPAD:-0}" "$WATERBOX_X11"; }
        stop_sandbox() { echo CALL:stop; }
        restart_sandbox() { echo CALL:restart; }
        status_sandbox() { echo CALL:status; }
        reset_sandbox() { echo CALL:reset; }
        ensure_host_privs() { echo CALL:setup; }
        refresh_config() { echo CALL:refresh; }
        emit_completion() { printf "CALL:completion:<%s>\n" "${1:-}"; }
        run_priv() { printf "CALL:helper"; printf " <%s>" "$@"; echo; }
        list_sessions_quiet() { echo CALL:sessions; }
        share_manager() { echo CALL:share-manager; }
        manage_share() { printf "CALL:share:<%s>:<%s>\n" "$1" "${2:-}"; }
        list_shares() { echo CALL:share-list; }
        share_chooser() { echo CALL:share-chooser; }
        usb_manager() { echo CALL:usb-manager; }
        manage_usb() { printf "CALL:usb:<%s>:<%s>\n" "$1" "${2:-}"; }
        list_usb() { echo CALL:usb-list; }
        wake_manager() { echo CALL:wake-manager; }
        manage_wake_claude() { printf "CALL:wake"; printf " <%s>" "$@"; echo; }
        wake_add() { printf "CALL:wake-add:<%s>\n" "$1"; }
        schedule_manager() { echo CALL:schedule-manager; }
        manage_schedule() { printf "CALL:schedule"; printf " <%s>" "$@"; echo; }
        sched_add() { printf "CALL:sched-add:<%s>\n" "$1"; }
        help_autostart() { echo CALL:help-autostart; }
        manage_autostart() { printf "CALL:autostart:<%s>\n" "${1:-}"; }
        self_update() { echo CALL:update; }
        parser_file=$1
        shift
        source "$parser_file"
    ' parser "$TMP/parser.bash" "$@"
}
parser_fails() {
    local out rc
    set +e
    out=$(run_parser "$@" 2>&1); rc=$?
    set -e
    [[ "$rc" -eq 64 ]] || fail "parser unexpectedly accepted: $* ($out)"
}
assert_has "$(run_parser start alpha)" "CALL:start:<alpha>" "named start dispatch"
assert_has "$(run_parser --gui start alpha)" "gui=1" "global flag before command"
assert_has "$(run_parser schedule-command sess 12:00 -- --gui daily)" \
    "<--gui> <daily>" "literal option-like scheduled command"
assert_has "$(run_parser schedule-command sess 12:00 "")" \
    "CALL:schedule <add> <sess> <12:00> <>" "empty Enter-only command, default mode"
assert_has "$(run_parser schedule-command sess 12:00 "" daily)" \
    "CALL:schedule <add> <sess> <12:00> <> <daily>" "mode is the optional last argument"
assert_has "$(run_parser share add "/tmp/a b")" \
    "CALL:share:<add>:</tmp/a b>" "share path containing spaces"
assert_has "$(run_parser share)" "CALL:share-chooser" "bare share asks folders or USB"
assert_has "$(run_parser share usb)" "CALL:usb-manager" "share usb opens the USB manager"
assert_has "$(run_parser share usb add)" "CALL:usb:<add>:<>" "share usb add opens the picker"
assert_has "$(run_parser share usb add 10c4:ea60)" "CALL:usb:<add>:<10c4:ea60>" "share usb add by id"
assert_has "$(run_parser share usb detach 10c4:ea60:0001:3-7)" "CALL:usb:<detach>:<10c4:ea60:0001:3-7>" \
    "share usb detach by entry"
assert_has "$(run_parser share list)" "CALL:usb-list" "share list includes USB devices"
parser_fails share usb detach
parser_fails share usb bogus
parser_fails share usb add a b
assert_has "$(run_parser autostart)" "CALL:autostart:<>" "bare autostart shows status"
assert_has "$(run_parser autostart on)" "CALL:autostart:<on>" "autostart on dispatch"
assert_has "$(run_parser autostart off)" "CALL:autostart:<off>" "autostart off dispatch"
assert_has "$(run_parser autostart --help)" "CALL:help-autostart" "autostart help"
parser_fails autostart onn
parser_fails autostart on extra
parser_fails autostart on --gui
parser_fails stop unexpected
parser_fails reset unexpected
parser_fails start alpha beta
parser_fails start --here named
parser_fails status --unsafe-host-root
parser_fails share list unexpected
parser_fails wake-claude list 12:00 daily unexpected
parser_fails schedule-command sess 12:00 once pwd
parser_fails schedule-command sess 12:00 pwd typo
parser_fails schedule-command sess 12:00 pwd daily extra
assert_has "$(run_parser schedule-command list 12:00 pwd)" \
    "CALL:schedule <add> <list> <12:00> <pwd>" "session named list"
assert_has "$(run_parser schedule-command del)" "CALL:sched-add:<del>" "session named del"
assert_has "$(run_parser wake-claude del 12:00)" \
    "CALL:wake <add> <del> <12:00>" "profile named del"
assert_has "$(run_parser wake-claude del wake-7)" \
    "CALL:wake <del> <wake-7>" "wake deletion dispatch"
assert_has "$(run_parser env)" "CALL:env" "bare env opens the menu"
assert_has "$(run_parser env list)" "CALL:env <list>" "env list"
assert_has "$(run_parser env create gaming)" "CALL:env <create> <gaming>" "env create"
assert_has "$(run_parser env rename a b)" "CALL:env <rename> <a> <b>" "env rename"
assert_has "$(run_parser env delete gaming)" "CALL:env <delete> <gaming>" "env delete"
assert_has "$(run_parser env --help)" "CALL:help-env" "env help"
assert_has "$(run_parser --env gaming stop)" "RESOLVE:gaming" "--env before the command"
assert_has "$(run_parser stop --env=gaming)" "RESOLVE:gaming" "--env= after the command"
assert_has "$(run_parser stop)" "RESOLVE:" "per-box commands always resolve an environment"
assert_has "$(run_parser status)" "CALL:status-all" "bare status summarizes every environment"
assert_has "$(run_parser status --env gaming)" "RESOLVE:gaming" "status --env shows one"
assert_has "$(run_parser start --env gaming alpha)" "CALL:start:<alpha>" "start keeps the session with --env"
assert_has "$(run_parser schedule-command --env g sess 12:00 pwd)" "RESOLVE:g" "schedule-command takes --env"
parser_fails env create
assert_has "$(run_parser env create play --game)" "CALL:env <create> <play>" "env create --game"
parser_fails env rename a b --game
parser_fails env create play --audio
parser_fails env rename a
parser_fails env delete a b
parser_fails env bogus
parser_fails env list --gui
parser_fails env --env x list
parser_fails --env gaming update
parser_fails stop --env
parser_fails stop --env=
parser_fails stop --env -bad
ok "CLI parser rejects ignored/ambiguous arguments and preserves literals after --"

# Account/profile names are embedded in helper argument vectors and systemd unit
# metadata. Leading option-like names must be rejected at creation and host/helper
# scheduling boundaries.
awk '
    /^_agent_env_valid_new_name\(\)/ { copying=1 }
    copying { print }
    copying && /^}/ { exit }
' "$WB" > "$TMP/profile-name.zsh"
if command -v zsh >/dev/null 2>&1; then
    zsh -c 'source "$1"; _agent_env_valid_new_name personal &&
            ! _agent_env_valid_new_name --user &&
            ! _agent_env_valid_new_name .hidden &&
            ! _agent_env_valid_new_name "bad/name"' zsh "$TMP/profile-name.zsh"
    ok "agent-env rejects hidden, option-like, and path-like new account names"
else
    skip_test "agent-env account-name validation (zsh unavailable)"
fi
assert_has "$(grep -m1 '^_valid_profile()' "$TMP/helper.bash")" "|-*|" \
    "privileged helper leading-hyphen profile validation"
ok "privileged wake profile validation rejects option-like names"

# A symlink anywhere in a managed path must be rejected. The root itself must also
# stay literal: allowing the NOPASSWD helper's caller to redirect it would turn
# fixed privileged writes into arbitrary host-root writes. Relocation uses a bind
# mount at ~/.waterbox, which preserves the literal path.
awk '
    /^_in_jail\(\)/ { copying=1 }
    copying && /^_guard_jail_path\(\)/ { exit }
    copying { print }
' "$WB" > "$TMP/in-jail.bash"
real_root="$TMP/real-root"
outside="$TMP/outside"
mkdir -p "$real_root/safe" "$outside"
ln -s "$real_root" "$TMP/root-link"
ln -s "$outside" "$real_root/escape"
# shellcheck disable=SC1090
source "$TMP/in-jail.bash"
JAIL_ROOT="$real_root"
_in_jail "$JAIL_ROOT/safe/file" || fail "ordinary path inside root was rejected"
if _in_jail "$JAIL_ROOT/escape/file"; then
    fail "parent symlink escape was accepted"
fi
JAIL_ROOT="$TMP/root-link"
if _in_jail "$JAIL_ROOT/safe/file"; then
    fail "redirectable root symlink was accepted"
fi
ok "host-root path guard rejects parent escapes and a redirectable root symlink"

# Host inspection of guest-controlled markers must reject FIFOs, symlinks, and
# oversized files without blocking.
awk '
    /^_in_jail\(\)/ { copying=1 }
    copying && /^wb_tee\(\)/ { exit }
    copying { print }
' "$WB" > "$TMP/safe-reader.bash"
reader_root="$TMP/reader-root"
mkdir -p "$reader_root/etc"
printf 'current\n' > "$reader_root/etc/marker"
mkfifo "$reader_root/etc/fifo"
ln -s "$outside" "$reader_root/etc/redirect"
printf '123456789\n' > "$reader_root/etc/large"
timeout 2 bash -c '
    JAIL_ROOT=$1
    source "$2"
    [[ "$(_read_jail_regular "$JAIL_ROOT/etc/marker" 64)" == current ]]
    ! _read_jail_regular "$JAIL_ROOT/etc/fifo" 64 >/dev/null 2>&1
    ! _read_jail_regular "$JAIL_ROOT/etc/redirect/file" 64 >/dev/null 2>&1
    ! _read_jail_regular "$JAIL_ROOT/etc/large" 4 >/dev/null 2>&1
' reader "$reader_root" "$TMP/safe-reader.bash" \
    || fail "bounded rootfs reader accepted unsafe input or blocked"
ok "bounded rootfs reader rejects FIFO, symlink-parent, and oversized input"

# The update path must replace atomically with the exact downloaded bytes and keep
# executable permissions; malformed downloads must not touch the installed file.
awk '
    /^_version_gt\(\)/ { copying=1 }
    copying && /^attach_session\(\)/ { exit }
    copying { print }
' "$WB" > "$TMP/update-functions.bash"
awk '/^_refresh_completion_cache\(\)/,/^}/' "$WB" >> "$TMP/update-functions.bash"
old="$TMP/update-target"
remote="$TMP/update-remote"
cache="$TMP/update-cache"
printf '#!/usr/bin/env bash\nWATERBOX_VERSION="1.0"\necho old\n' > "$old"
mkdir -p "$TMP/update-cfg"; echo stale > "$TMP/update-cfg/completion.zsh"
printf '#!/usr/bin/env bash\nWATERBOX_VERSION="9.9"\necho new\n' > "$remote"
chmod 0751 "$old"
(
    # shellcheck disable=SC1090
    source "$TMP/update-functions.bash"
    WATERBOX_VERSION=1.0
    UPDATE_URL="file://$remote"
    PROJECT_URL=https://example.invalid/project
    UPDATE_CHECK_FILE="$cache"
    SELF_PATH="$old"
    CONFIG_DIR="$TMP/update-cfg"
    log_info() { :; }
    log_success() { :; }
    log_warn() { :; }
    log_error() { printf '%s\n' "$1" >&2; exit 1; }
    self_update
)
cmp -s "$old" "$remote" || fail "self-update did not install exact remote bytes"
assert_eq new "$(cat "$TMP/update-cfg/completion.zsh")" "self-update refreshes the cached completion from the new script"
assert_eq 751 "$(stat -c %a "$old")" "updated script mode"
before=$(cksum "$old")
printf '<html>not a script</html>\n' > "$remote"
set +e
(
    # shellcheck disable=SC1090
    source "$TMP/update-functions.bash"
    WATERBOX_VERSION=9.9
    UPDATE_URL="file://$remote"
    PROJECT_URL=https://example.invalid/project
    UPDATE_CHECK_FILE="$cache"
    SELF_PATH="$old"
    CONFIG_DIR="$TMP/update-cfg"
    log_info() { :; }
    log_success() { :; }
    log_warn() { :; }
    log_error() { exit 1; }
    self_update
) >/dev/null 2>&1
bad_update_rc=$?
set -e
[[ "$bad_update_rc" -ne 0 ]] || fail "malformed update was accepted"
assert_eq "$before" "$(cksum "$old")" "malformed update preservation"
ok "self-update is exact, atomic, mode-preserving, and rejects non-scripts"

# GUI forwarding is protocol-based: a live Wayland socket is accepted, and plain
# Wayland mode must not accidentally add an X11/Xwayland bind.
awk '
    /^build_gui_bind_args\(\)/ { copying=1 }
    copying && /^container_tmux\(\)/ { exit }
    copying { print }
' "$WB" > "$TMP/gui-function.bash"
mkdir -p "$TMP/runtime"
wayland_socket="$TMP/runtime/wayland-7"
python3 -c 'import socket,sys,time
s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1); time.sleep(20)' \
    "$wayland_socket" &
socket_pid=$!
for _ in {1..50}; do [[ -S "$wayland_socket" ]] && break; sleep 0.02; done
[[ -S "$wayland_socket" ]] || fail "could not create Wayland test socket"
(
    # shellcheck disable=SC1090
    source "$TMP/gui-function.bash"
    GUI_ENV_FILE="$TMP/gui-env"
    GUI_BINDS_FILE="$TMP/gui-binds"
    CONFIG_DIR="$TMP/gui-config"
    HOST_RUNTIME_DIR="$TMP/runtime"
    WATERBOX_GUI=1
    WATERBOX_X11=0
    WAYLAND_DISPLAY="$wayland_socket"
    XDG_RUNTIME_DIR="$TMP/no-runtime-prefix"
    DISPLAY=:0
    RUN_USER=test
    HOME="$TMP/gui-home"
    mkdir -p "$CONFIG_DIR" "$HOME"
    build_gui_bind_args
    grep -Fq "$wayland_socket:/tmp/.waterbox-wayland" "$GUI_BINDS_FILE"
    ! grep -Fq '/tmp/.X11-unix/' "$GUI_BINDS_FILE"
    grep -Fq 'export GDK_BACKEND="wayland"' "$GUI_ENV_FILE"
)
kill "$socket_pid" 2>/dev/null || true
wait "$socket_pid" 2>/dev/null || true
ok "plain Wayland GUI forwarding does not expose X11"

# --x11 is an explicit request: when it cannot be honoured, say why.
(
    # shellcheck disable=SC1090
    source "$TMP/gui-function.bash"
    GUI_ENV_FILE="$TMP/x11-env" GUI_BINDS_FILE="$TMP/x11-binds" ENV_DIR="$TMP/x11-cfg"
    HOST_RUNTIME_DIR="$TMP/x11-runtime" XDG_RUNTIME_DIR="$TMP/x11-runtime"
    WATERBOX_GUI=1 WATERBOX_X11=1 WAYLAND_DISPLAY= RUN_USER=test HOME="$TMP/x11-home"
    mkdir -p "$ENV_DIR" "$HOME"
    log_warn() { printf 'WARN:%s\n' "$1"; }
    DISPLAY=
    [[ "$(build_gui_bind_args)" == *"WARN:--x11: DISPLAY is not set"* ]]
    DISPLAY=:97
    [[ "$(build_gui_bind_args)" == *"WARN:--x11: /tmp/.X11-unix/X97 does not exist"* ]]
) || fail "--x11 without a usable X display must explain itself"
ok "--x11 explains a missing DISPLAY or X socket"

# An explicit GUI request with no usable display must fail before boot instead of
# reporting success and leaving applications with dead display variables.
(
    # shellcheck disable=SC1090
    source "$TMP/gui-function.bash"
    GUI_ENV_FILE="$TMP/no-display-env"
    GUI_BINDS_FILE="$TMP/no-display-binds"
    CONFIG_DIR="$TMP/no-display-config"
    HOST_RUNTIME_DIR="$TMP/no-display-runtime"
    WATERBOX_GUI=1
    WATERBOX_X11=0
    WAYLAND_DISPLAY=wayland-0
    XDG_RUNTIME_DIR="$HOST_RUNTIME_DIR"
    DISPLAY=
    RUN_USER=test
    HOME="$TMP/no-display-home"
    mkdir -p "$CONFIG_DIR" "$HOME"
    log_warn() { :; }
    ! build_gui_bind_args
) || fail "an explicit GUI request without a display socket succeeded"
ok "explicit GUI forwarding fails fast when no display socket is usable"

# The privileged helper must derive GUI exports only from validated fixed targets.
# It must not copy a mutable caller-owned file as root, and the accepted sockets
# are limited to canonical display locations rather than arbitrary capabilities.
awk '
    /^write_gui_env\(\)/ { copying=1 }
    copying && /^clear_gui_env\(\)/ { exit }
    copying { print }
' "$TMP/helper.bash" > "$TMP/helper-gui-env.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/helper-gui-env.bash"
    JAIL_ROOT="$TMP/gui-root"
    mkdir -p "$JAIL_ROOT/etc/waterbox"
    _in_jail() { return 0; }
    GUI_TARGETS=(/tmp/.waterbox-wayland)
    write_gui_env
    grep -Fq 'export WAYLAND_DISPLAY="/tmp/.waterbox-wayland"' \
        "$JAIL_ROOT/etc/waterbox/gui-env"
    GUI_TARGETS=()
    ! write_gui_env 2>/dev/null
) || fail "helper GUI environment was not derived safely"
assert_eq 0 "$(grep -c 'WB_CFG/gui_env' "$TMP/helper.bash" || true)" \
    "privileged mutable GUI environment reads"
assert_has "$(grep -A35 '^collect_gui_mounts()' "$TMP/helper.bash")" \
    '"/run/user/$wb_uid/$src_base"' "canonical Wayland runtime restriction"
assert_has "$(grep -A35 '^collect_gui_mounts()' "$TMP/helper.bash")" \
    '[ ! -L "$src" ]' "GUI source symlink rejection"
# A user-owned X socket (per-session Xwayland, mode 0755) must be owner-mapped or
# the box cannot connect; a root-owned one must never be mapped (uid 1000 -> root).
x_case=$(awk '/^collect_gui_mounts\(\)/,/^}/' "$TMP/helper.bash" | grep -A3 '/tmp/.X11-unix/\*)$')
assert_has "$x_case" 'if [ "$(stat -c %u "$src" 2>/dev/null)" = "$wb_uid" ]; then map_uid="$wb_uid"' \
    "user-owned X socket is owner-mapped"
assert_has "$x_case" 'else map_uid="-"; fi' "other X sockets stay unmapped"
ok "privileged GUI forwarding derives trusted exports and rejects arbitrary sockets/files"

# DNS generation keeps glibc's three-server ceiling useful: at most one host
# resolver followed by the two known fallbacks, with short failover.
awk '
    /^_container_nameservers\(\)/ { copying=1 }
    copying && /^}/ { print; exit }
    copying { print }
' "$WB" > "$TMP/dns-function.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/dns-function.bash"
    HOST_IP=10.20.30.1
    DNS_SERVERS=(1.1.1.1 8.8.8.8)
    _container_nameservers
) > "$TMP/resolv.generated"
assert_eq 1 "$(grep -c '^nameserver 1[.]1[.]1[.]1$' "$TMP/resolv.generated")" "Cloudflare fallback count"
assert_eq 1 "$(grep -c '^nameserver 8[.]8[.]8[.]8$' "$TMP/resolv.generated")" "Google fallback count"
[[ "$(grep -c '^nameserver ' "$TMP/resolv.generated")" -le 3 ]] || fail "too many DNS servers"
assert_has "$(tail -n1 "$TMP/resolv.generated")" "timeout:1 attempts:2" "DNS failover options"
ok "DNS output preserves room for both public fallbacks"

# Status reports the main live limits and headroom without depending on a real
# systemd unit in the test environment.
awk '
    /^human_bytes\(\)/ { copying=1 }
    copying && /^# Attach a host path/ { exit }
    copying { print }
' "$TMP/helper.bash" > "$TMP/resource-status.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/resource-status.bash"
    _valid_id() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }
    unit_property() {
        case "$1" in
            MemoryCurrent) echo 4294967296 ;;
            MemoryMax) echo 12884901888 ;;
            TasksCurrent) echo 64 ;;
            TasksMax) echo 2048 ;;
            CPUWeight) echo 50 ;;
            CPUQuotaPerSecUSec) echo infinity ;;
        esac
    }
    slice_property() { unit_property "$@"; }
    resource_status 0
) > "$TMP/status.out"
assert_has "$(cat "$TMP/status.out")" "4.0 GiB / 12.0 GiB max" "status RAM use/max"
assert_has "$(cat "$TMP/status.out")" "8.0 GiB remaining" "status RAM remaining"
assert_has "$(cat "$TMP/status.out")" "RAM (this environment): 4.0 GiB" "status shows the environment's own RAM"
assert_has "$(cat "$TMP/status.out")" "no hard cap" "status CPU policy"
assert_has "$(cat "$TMP/status.out")" "64 / 2048" "status task use/max"
ok "resource status shows RAM, CPU, task use, limits, and remaining headroom"

# net_up must report any critical firewall/sysctl failure. A false success here
# makes start claim that a box with no working forwarding is usable.
awk '
    /^net_up\(\)/ { copying=1 }
    copying && /^net_down\(\)/ { exit }
    copying { print }
' "$TMP/helper.bash" > "$TMP/net-up.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/net-up.bash"
    VE_IFACE=ve-test HOST_IP=10.20.30.1 NET_CIDR=24
    ALLOW_CONTAINER_TO_HOST_PORTS=true
    ip() { return 0; }
    sysctl() { return 0; }
    iptables() { return 0; }
    net_up
    sysctl() { return 1; }
    ! net_up
    # The inter-environment DROP is inserted last, so it sits above every ACCEPT.
    sysctl() { return 0; }
    iptables() { printf '%s\n' "$*" >> "$TMP/ipt.log"; [[ "$1" != -C && "$1" != -D ]]; }
    : > "$TMP/ipt.log"; net_up
    [[ "$(grep -- '^-I ' "$TMP/ipt.log" | tail -n1)" == '-I FORWARD 1 -i ve-waterbox+ -o ve-waterbox+ -j DROP' ]]
) || fail "net_up swallowed a critical setup failure, or environments can reach each other"
assert_eq 0 "$(grep -c 'net_up || true' "$TMP/helper.bash" || true)" "ignored net_up call count"
ok "network setup failures propagate instead of reporting a broken boot as successful"

# Host wake installation is transactional: a timer that systemd cannot enable is
# removed rather than being listed as if it would fire.
awk '
    /^_write_host_wake\(\)/ { copying=1 }
    copying && /^_reschedule_on_limit\(\)/ { exit }
    copying { print }
' "$TMP/helper.bash" > "$TMP/host-wake.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/host-wake.bash"
    HW_ETC="$TMP/wake-units"
    wb_uid=1000 wb_env=4
    mkdir -p "$HW_ETC"
    systemctl() { return 0; }
    _write_host_wake 2 personal '*-*-* 12:00:00' 'personal @ 12:00 daily'
    grep -qx "ExecStart=$0 --env 4 wake personal --user 1000" "$HW_ETC/waterbox-hostwake-2.service"
    systemctl() {
        [[ "$1" == enable ]] && return 1
        return 0
    }
    ! _write_host_wake 1 personal '*-*-* 12:00:00' 'personal @ 12:00 daily' 2>/dev/null
    [[ ! -e "$HW_ETC/waterbox-hostwake-1.timer" ]]
    [[ ! -e "$HW_ETC/waterbox-hostwake-1.service" ]]
) || fail "failed host wake left orphan unit files (or lost its environment)"
ok "host wake creation rolls back when systemd cannot enable the timer"

# Schedule deletion must preserve failure, not print a false success.
awk '
    /^_sched_remove\(\)/ { seen++; if (seen == 2) copying=1 }
    copying { print }
    copying && /^}/ { exit }
' "$WB" > "$TMP/sched-remove.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/sched-remove.bash"
    _helper_current() { return 1; }
    run_priv() { return 0; }
    ! _sched_remove schd-com-1
    _helper_current() { return 0; }
    run_priv() { return 1; }
    ! _sched_remove schd-com-1
) || fail "schedule removal swallowed a helper failure"
ok "schedule deletion propagates missing-helper and removal failures"

# A schedule's calendar must name its zone. The box's systemd would read a bare
# wall-clock time in the box's zone and the host list in the host's zone, so a
# zone mismatch fired commands hours off or collected them before they fired.
awk '
    /^_sched_calendar\(\)/ { copying=1 }
    copying && /^_sched_install\(\)/ { exit }
    copying { print }
' "$TMP/helper.bash" > "$TMP/sched-calendar.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/sched-calendar.bash"
    export TZ=Asia/Tokyo
    [[ "$(_sched_calendar 12:00 once)" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ 03:00:00\ UTC$ ]]
    [[ "$(_sched_calendar 12:00 daily)" =~ ^\*-\*-\*\ [0-9]{2}:[0-9]{2}:00\ [A-Za-z] ]]
) || fail "schedule calendar is not zone-qualified"
awk '
    /^_sched_dump_records\(\)/ { copying=1 }
    copying && /^_sched_calendar\(\)/ { exit }
    copying { print }
' "$TMP/helper.bash" > "$TMP/sched-dump.bash"
sched_units="$TMP/sched-root/etc/systemd/system"
mkdir -p "$sched_units"
sched_timer() {
    printf '%s\n' "# waterbox: sess @ 12:00 $2" "[Timer]" "OnCalendar=$3" \
        > "$sched_units/waterbox-schd-com-$1.timer"
}
sched_timer 1 once  '2026-01-02 03:00:00 UTC'
sched_timer 2 daily '*-*-* 12:00:00 America/New_York'
sched_timer 3 once  '2026-01-02 12:00:00'
sched_timer 4 daily '*-*-* 13:00:00 America/New_York'
sched_timer 5 once  '2026-01-02 12:00:00 America/New_York'
sched_dump=$(
    # shellcheck disable=SC1090
    source "$TMP/sched-dump.bash"
    JAIL_ROOT="$TMP/sched-root" _sched_dump_records | sort | cut -f1,3
)
assert_eq "$(printf 'schd-com-%s\n' \
    $'1\tv2026-01-02 03:00:00 UTC' $'2\tv*-*-* 12:00:00 America/New_York' \
    $'3\tv2026-01-02 12:00:00' $'4\tv' $'5\tv')" "$sched_dump" \
    "schedule record calendars"
if command -v systemd-analyze >/dev/null 2>&1; then
    awk '
        /^_fmt_left\(\)/ { copying=1 }
        copying && /^HW_IDS=/ { exit }
        copying { print }
    ' "$WB" > "$TMP/timer-next.bash"
    (
        # shellcheck disable=SC1090
        source "$TMP/timer-next.bash"
        now=$(date +%s)
        _timer_next a "$(date -u -d "@$((now - 10))" '+%Y-%m-%d %H:%M:%S UTC')" "$now"
        [[ "$_TIMER_LEFT" == due && "$_TIMER_GC" == 0 ]]
        _timer_next b "$(date -u -d "@$((now - 3600))" '+%Y-%m-%d %H:%M:%S UTC')" "$now"
        [[ "$_TIMER_GC" == 1 ]]
    ) || fail "UTC one-shot was not held as due inside the accuracy grace"
else
    skip_test "UTC one-shot due/garbage-collection window (systemd-analyze unavailable)"
fi
ok "schedule calendars are zone-qualified and read consistently by the host"

# Mount-table inspection is host-side and exact. Live detach must use that result
# before changing its user-visible/persistent state.
awk '
    /^_mount_present\(\)/ { copying=1 }
    copying && /^# schedule-command timers/ { exit }
    copying { print }
' "$TMP/helper.bash" > "$TMP/mount-present.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/mount-present.bash"
    MACHINE_NAME=test
    machinectl() { printf '%s\n' "$$"; }
    _mount_present /
    ! _mount_present /definitely-not-a-waterbox-mount
) || fail "host mount-table verifier did not distinguish present/absent mountpoints"
assert_has "$(grep -A28 '^    unshare)' "$TMP/helper.bash")" \
    '_mount_present "$target"' "live detach mount verification"
ok "live detach verifies revocation against the kernel mount table"

# Exact-line bookkeeping avoids regex/path corruption, and stopped-share failures
# have a narrow marker/rollback path rather than poisoning every future boot.
awk '
    /^_remove_share_record\(\)/ { copying=1 }
    copying && /^manage_share\(\)/ { exit }
    copying { print }
' "$WB" > "$TMP/share-records.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/share-records.bash"
    CONFIG_DIR="$TMP/share-config"
    PENDING_SHARE_LIST="$CONFIG_DIR/shared_paths.pending"
    mkdir -p "$CONFIG_DIR"
    printf '%s\n' '/tmp/a[b]' '/tmp/ab' '/tmp/with space' > "$CONFIG_DIR/shared_paths"
    _remove_share_record "$CONFIG_DIR/shared_paths" '/tmp/a[b]'
    ! grep -Fxq '/tmp/a[b]' "$CONFIG_DIR/shared_paths"
    grep -Fxq '/tmp/ab' "$CONFIG_DIR/shared_paths"
    grep -Fxq '/tmp/with space' "$CONFIG_DIR/shared_paths"
) || fail "exact share-record removal damaged another path"
assert_has "$(grep -A70 'local boot_args=(boot)' "$WB")" \
    'WATERBOX_FAILED_SHARE_B64=' "stopped-share failure identity"
assert_has "$(grep -A70 'local boot_args=(boot)' "$WB")" \
    '_remove_share_record "$PENDING_SHARE_LIST" "$failed_share"' \
    "stopped-share pending rollback"
ok "share rollback is exact and stopped additions cannot permanently poison boot"

# A session rename must never claim schedule retargeting after swallowing a helper
# failure. The rename itself remains successful and is reported separately.
rename_body=$(grep -A45 '^_rename_session()' "$WB")
assert_eq 0 "$(printf '%s\n' "$rename_body" | grep -c 'sched-rename.*|| true' || true)" \
    "ignored schedule rename failure count"
assert_has "$rename_body" "scheduled commands could not be repointed" \
    "schedule rename failure warning"
ok "session rename reports schedule retargeting failures truthfully"

# Session restore. The host side only classifies the shutdown: a root-owned marker
# outside the rootfs, set by a successful COLD boot and cleared by a verified stop.
# Unattended paths never boot unsafely, and a wake boot never consumes a restore.
# The real verb: a verified stop clears the marker, --restore leaves it as "restart",
# and a failed stop changes nothing. The next boot restores only when it is there.
{ echo 'set -e; case "$verb" in'; awk '/^    down\)/,/^        ;;$/' "$TMP/helper.bash"; echo esac; } > "$TMP/down.bash"
awk '/^resume_after_boot\(\)/,/^}/' "$TMP/helper.bash" > "$TMP/resume-boot.bash"
run_down() {   # <power_off status> [option] → calls made; marker state in $TMP/marks/live
    (
        verb=down MACHINE_NAME=waterbox RESUME_MARK_DIR="$TMP/marks" RESUME_MARK="$TMP/marks/live" rc=$1; shift
        running() { return 0; }
        power_off() { echo power_off; return "$rc"; }
        timeout() { echo "$*" | grep -o 'start waterbox-resume.*' >&3; }   # the verb silences it
        install() { mkdir -p "$TMP/marks"; }
        source "$TMP/down.bash"
    ) 3>&1
}
boot_mode() {
    (
        MACHINE_NAME=waterbox RESUME_MARK_DIR="$TMP/marks" RESUME_MARK="$TMP/marks/live"
        timeout() { echo "$*" >&3; }
        install() { mkdir -p "$TMP/marks"; }
        source "$TMP/resume-boot.bash"
        resume_after_boot
    ) 3>&1
}
mkdir -p "$TMP/marks"; : > "$TMP/marks/live"
assert_eq "power_off" "$(run_down 0)" "a plain stop saves nothing"
[[ ! -e "$TMP/marks/live" ]] || fail "verified stop clears the unclean-shutdown marker"
assert_has "$(boot_mode)" 'waterbox-resume@discard.service' "a boot after a clean stop restores nothing"
assert_has "$(boot_mode)" 'did not shut down cleanly' "a boot after a crash says so"
assert_eq $'start waterbox-resume-snapshot.service\npower_off' "$(run_down 0 --restore)" "the layout is saved before the box goes down"
assert_eq restart "$(cat "$TMP/marks/live")" "a restart leaves its marker"
boot_out=$(boot_mode)
assert_has "$boot_out" 'waterbox-resume@restore.service' "the boot after such a restart restores"
assert_eq 0 "$(grep -c 'cleanly' <<< "$boot_out" || true)" "a restart is not reported as an unclean shutdown"
assert_eq "" "$(cat "$TMP/marks/live")" "the boot marks itself live again"
# Not after "!" or "||": bash would ignore the verb's own set -e there.
set +e; run_down 1 >/dev/null; down_rc=$?; set -e
[[ "$down_rc" -ne 0 ]] || fail "a failed stop must fail the verb"
[[ -e "$TMP/marks/live" ]] || fail "a failed stop must keep the marker"
! run_down 0 --bogus >/dev/null 2>&1 || fail "down accepted an unknown option"
# The question: Enter means yes, no tty cancels, and no sessions means no question.
{ awk '/^_ask_restore_sessions\(\)/,/^}/; /^stop_sandbox\(\)/,/^}/' "$WB" \
    | sed "s#> /dev/tty#>> $TMP/tty.out#; s#< /dev/tty#< $TMP/tty.in#"; } > "$TMP/restart-ask.bash"
restart_case() {   # <answer|EOF> [sessions=1] [mode=restart]
    (
        : > "$TMP/tty.out"
        if [[ "$1" == EOF ]]; then : > "$TMP/tty.in"; else printf '%s\n' "$1" > "$TMP/tty.in"; fi
        source "$TMP/restart-ask.bash"
        is_running() { return 0; }
        _print_session_impact() { [[ "$sessions" == 1 ]]; }
        _confirm_kill_sessions() { echo confirm; }
        _env_label() { echo main; }
        log_info() { :; }; log_success() { :; }; log_warn() { :; }; log_error() { exit 1; }
        run_priv() { echo "$*"; }
        _remove_all_schedules() { echo unschedule; }
        sessions=${2:-1}
        stop_sandbox "${3-restart}"
        [[ "$WB_CANCELLED" != 1 ]] || echo cancelled
    ) | paste -sd' '
}
assert_eq "down --restore" "$(restart_case '')" "restart: Enter restores and keeps the scheduled commands"
assert_has "$(cat "$TMP/tty.out")" '[Y/n]' "restart shows that yes is the default"
assert_eq "down --restore" "$(restart_case y)" "restart: yes restores"
assert_eq "down unschedule" "$(restart_case n)" "restart: no starts fresh"
assert_eq "cancelled" "$(restart_case EOF)" "restart without an answer leaves the box alone"
assert_eq "down unschedule" "$(restart_case EOF 0)" "restart without sessions asks nothing"
assert_eq "confirm down unschedule" "$(restart_case EOF 1 '')" "a plain stop still confirms and never restores"
assert_has "$(awk '/^restart_sandbox\(\)/,/^}/' "$WB")" 'stop_sandbox restart' "restart offers the restore"
assert_has "$(awk '/^    cleanup-session\)/,/^        ;;$/' "$WB")" '!= stopping ] || exit 0' \
    "a box going down keeps its sessions' scheduled commands"
assert_has "$(grep -A2 '^RESUME_MARK=' "$TMP/helper.bash")" 'RESUME_MARK="$RESUME_MARK-$wb_env"' \
    "each environment has its own restore marker (env 0 keeps live-<uid>)"
assert_eq 2 "$(grep -c 'if \[ "$BOOT_COLD" = 1 \]; then resume_after_boot; fi' "$TMP/helper.bash")" \
    "restore/discard runs after cold boots only"
assert_eq 0 "$(awk '/^boot_min\(\)/,/^}/' "$TMP/helper.bash" | grep -c resume_after_boot || true)" \
    "wake boots never consume a pending restore"
assert_has "$(grep -A5 '^    autostart)' "$TMP/helper.bash")" 'boot_full 0 0 0 0 0' \
    "autostart boots secure, without GUI, audio or gamepads (saved USB shares still attach)"
assert_has "$(grep -B1 'boot_full 0 0 0 0 0' "$TMP/helper.bash")" 'unattended_lock' "autostart waits for a wake"
assert_has "$(awk '/^    wake\)/,/boot_min/' "$TMP/helper.bash")" 'unattended_lock' \
    "wake takes the lock before it can boot"
assert_eq 1 "$(grep -c 'RESUME_MARK_DIR="/var/lib/waterbox"' "$TMP/helper.bash")" "root-owned marker directory"
assert_has "$(grep -B3 -A1 'ensure_helper$' "$WB" | grep -A1 'outdated helper')" 'ensure_helper' \
    "reset of a stopped box refreshes the helper before clearing the marker"
assert_has "$(grep -A3 '^        on)' "$WB")" '.waterbox-ready' "autostart refuses an unbuilt box"
# Autostart unit: must not hold up the host's boot, and stops at shutdown.
au_body=$(awk '/^        body=\$\(printf/,/WantedBy=multi-user.target"\)$/' "$TMP/helper.bash")
au_unit=$(wb_uid=1000 wb_env=2; eval "$(sed 's/^ *//' <<< "$au_body")"; printf '%s\n' "$body")
for line in DefaultDependencies=no Type=simple Conflicts=shutdown.target Before=shutdown.target \
        'ExecStart=* --env 2 autostart --user 1000' WantedBy=multi-user.target; do
    grep -qx -- "$line" <<< "$au_unit" || [[ "$line" == *'*'* && "$au_unit" == *" --env 2 autostart --user 1000"* ]] \
        || fail "autostart unit lacks '$line'"
done
! grep -q '^Type=oneshot' <<< "$au_unit" || fail "autostart unit is a oneshot again (blocks multi-user.target)"
assert_has "$(grep -A12 '^ensure_host_privs()' "$WB")" 'run_priv autostart-enable' \
    "start regenerates an enabled autostart unit"
# Autostart waits for a home that is mounted after the host boots.
(
    home="$TMP/late-home"; mkdir -p "$home"
    source "$TMP/env.bash"
    verb=autostart wb_uid=1000 n=0 wb_env=2
    getent() { echo "u:x:1000:1000::$home:/bin/zsh"; }
    sleep() { n=$((n + 1)); [[ "$n" -lt 3 ]] || exit 1; mkdir -p "$home/.waterbox/envs/2/root"; : > "$home/.waterbox/envs/2/root/.waterbox-ready"; }
    eval "$(awk '/^if \[ "\$verb" = autostart \]; then$/,/^fi$/' "$TMP/helper.bash")"
    [[ "$n" == 1 && "$wb_home" == "$home" ]] || { echo "waited $n, home $wb_home"; exit 1; }
) >/dev/null || fail "autostart does not wait for a home mounted later"
[[ "$(grep -n 'unattended_lock$' "$TMP/helper.bash" | head -1 | cut -d: -f1)" -gt \
   "$(grep -n '^if \[ "$verb" = autostart \]; then$' "$TMP/helper.bash" | cut -d: -f1)" ]] \
    || fail "autostart must wait for the home before taking the unattended lock"
ok "autostart never blocks the host boot and waits for a late-mounted home"
# Completion cache follows content, not dates.
(
    CONFIG_DIR="$TMP/cc"; mkdir -p "$CONFIG_DIR"
    eval "$(awk '/^_refresh_completion_cache\(\)/,/^}/' "$WB")"
    emit_completion() { echo "new $1"; }
    echo old > "$CONFIG_DIR/completion.zsh"; touch -d '+1 day' "$CONFIG_DIR/completion.zsh"
    _refresh_completion_cache
    [[ "$(cat "$CONFIG_DIR/completion.zsh")" == "new zsh" ]] || exit 1
    other() { echo "other $*"; }
    _refresh_completion_cache other completion
    [[ "$(cat "$CONFIG_DIR/completion.zsh")" == "other completion zsh" ]]
) || fail "completion cache is not refreshed by content"
ok "completion cache refreshes when its content differs, even if it looks newer"
awk '/^write_resume_helper\(\)/ { copying=1 } /^# Next free schedule-command suffix/ { exit } copying { print }' \
    "$WB" > "$TMP/write-resume.bash"
(
    # shellcheck disable=SC1090
    source "$TMP/write-resume.bash"
    JAIL_ROOT="$TMP/resume-root" USER_NAME=water
    sudo() { "$@"; }
    _guard_jail_path() { :; }
    wb_tee() { mkdir -p "$(dirname "$1")"; cat > "$1"; }
    write_resume_helper
    python3 -c 'import json,sys; h=json.load(open(sys.argv[1]))["hooks"]
assert sorted(h) == ["SessionEnd","SessionStart","Stop","UserPromptSubmit"]' \
        "$JAIL_ROOT/etc/claude-code/managed-settings.json"
    python3 -c 'import tomllib,sys; h=tomllib.load(open(sys.argv[1],"rb"))["hooks"]
assert sorted(h) == ["Interrupt","SessionEnd","SessionStart","Stop","UserPromptSubmit"]
assert all(g[0]["hooks"][0]["command"] == "/usr/local/bin/waterbox-resume hook codex" for g in h.values())' \
        "$JAIL_ROOT/etc/codex/managed_config.toml"
    grep -Fxq 'KillMode=process' "$JAIL_ROOT/etc/systemd/system/waterbox-resume@.service"
    grep -Fxq 'Before=waterbox-resume-snapshot.timer' "$JAIL_ROOT/etc/systemd/system/waterbox-resume@.service"
    grep -Fxq 'Environment=XDG_RUNTIME_DIR=/run/user/1000' "$JAIL_ROOT/etc/systemd/system/waterbox-resume@.service"
    grep -Fxq 'After=user@1000.service' "$JAIL_ROOT/etc/systemd/system/waterbox-resume@.service"
    [[ -f "$JAIL_ROOT/var/lib/systemd/linger/water" ]]
    cmp -s "$JAIL_ROOT/usr/local/bin/waterbox-resume" "$TMP/waterbox-resume"
) || fail "generated session-restore hooks/units are malformed"
ok "session restore: marker lifecycle, unattended-boot limits, and managed agent hooks"

# Functional restore against an isolated tmux server (never the developer's own):
# record a mid-turn chat through the real hook, ignore an agent run BY an agent,
# "crash", restore, and check layout, directories and what each pane reopens.
if command -v tmux >/dev/null 2>&1; then
    rt="$TMP/rt"
    mkdir -p "$rt/home" "$rt/a" "$rt/b c" "$rt/bin" "$rt/rc"
    # Fake `claude rc`: python3 under the name claude runs the script file "rc".
    ln -s "$(command -v python3)" "$rt/bin/claude"
    echo 'import time; time.sleep(60)' > "$rt/rc/rc"
    cat > "$rt/agent.py" <<'AGENT'
# Fake agent: fires the hook the way an agent does. argv: resume event sid [nested]
import json, os, subprocess, sys
resume, event, sid = sys.argv[1:4]
payload = json.dumps({"hook_event_name": event, "session_id": sid, "cwd": os.getcwd(),
                      "transcript_path": ""})
if len(sys.argv) > 4:   # e.g. Claude running `codex exec` through its shell tool
    subprocess.run(["bash", "-c", 'python3 "$0" "$1" "$2" "$3"', __file__, resume, event, sid + "-x"])
else:
    subprocess.run(["sh", "-c", 'exec python3 "$0" hook claude', resume], input=payload, text=True)
AGENT
    (
        unset TMUX TMUX_PANE AGENT_ENV_PROFILE
        export HOME="$rt/home" TMUX_TMPDIR="$rt" SHELL=/bin/sh PATH="$rt/bin:$PATH"
        R="$TMP/waterbox-resume"
        trap 'tmux kill-server 2>/dev/null || true' EXIT
        tmux -f /dev/null new-session -d -s alpha -x 120 -y 40 -c "$rt/a"
        tmux new-window -t =alpha: -c "$rt/b c"
        tmux split-window -h -t =alpha:1 -c "$rt/a"
        tmux new-session -d -s beta -c "$rt/a"
        tmux new-session -d -s delta -c "$rt/rc"
        # Eight panes in one window: splitting without re-tiling runs out of room.
        tmux new-session -d -s gamma -x 120 -y 40 -c "$rt/a"
        for _ in {1..7}; do tmux split-window -t =gamma:0 -c "$rt/a" && tmux select-layout -t =gamma:0 tiled; done
        sleep 0.3
        tmux send-keys -t =alpha:1.1 "AGENT_ENV_PROFILE=work python3 '$rt/agent.py' '$R' UserPromptSubmit aaaa-1" Enter
        tmux send-keys -t =alpha:0.0 "python3 '$rt/agent.py' '$R' UserPromptSubmit bbbb-2 nested" Enter
        tmux send-keys -t =beta:0.0 "python3 '$rt/agent.py' '$R' Stop cccc-3" Enter
        tmux send-keys -t =delta:0.0 "claude rc --name 'x y'" Enter
        for _ in {1..50}; do
            [[ $(ls "$rt/home/.local/state/waterbox-resume/now/panes" 2>/dev/null | wc -l) -ge 2 ]] && break
            sleep 0.1
        done
        # Let the fake agents exit and tmux's automatic-rename (on a timer) settle, or a
        # window name can change between the two snapshots on a slow or busy host.
        for _ in {1..50}; do
            tmux list-panes -a -F '#{pane_current_command}' | grep -qx python3 || break
            sleep 0.1
        done
        sleep 1
        python3 "$R" snapshot
        ino=$(stat -c %i "$rt/home/.local/state/waterbox-resume/now/layout.json")
        python3 "$R" snapshot
        [[ "$ino" == "$(stat -c %i "$rt/home/.local/state/waterbox-resume/now/layout.json")" ]] \
            || { echo "unchanged layout was rewritten"; exit 1; }
        before=$(tmux list-panes -a -F '#{session_name}:#{window_index}.#{pane_index} #{pane_current_path} #{window_layout}')
        tmux kill-server; sleep 0.2                    # the "power cut"
        python3 "$R" restore
        after=$(tmux list-panes -a -F '#{session_name}:#{window_index}.#{pane_index} #{pane_current_path} #{window_layout}')
        [[ "$(sed 's/%[0-9]*//g' <<< "$before")" == "$(sed 's/%[0-9]*//g' <<< "$after")" ]] \
            || { echo "layout differs: $before /// $after"; exit 1; }
        penv() { tr '\0' '\n' < "/proc/$(tmux display -p -t "$1" '#{pane_pid}')/environ" | grep -E '^(WB_RESUME|AGENT_ENV)' | sort | tr '\n' ' '; }
        [[ "$(penv =alpha:1.1)" == "AGENT_ENV_PROFILE=work WB_RESUME_AGENT=claude WB_RESUME_BUSY=1 WB_RESUME_DIR=$rt/a WB_RESUME_ID=aaaa-1 " ]] \
            || { echo "busy pane env: $(penv =alpha:1.1)"; exit 1; }
        [[ "$(penv =beta:0.0)" == *"WB_RESUME_BUSY=0"*"WB_RESUME_ID=cccc-3 " ]] || { echo "idle pane env"; exit 1; }
        [[ -z "$(penv =alpha:0.0)" ]] || { echo "nested agent was recorded"; exit 1; }
        [[ -z "$(penv =alpha:1.0)" ]] || { echo "plain pane got a chat"; exit 1; }
        # waterbox-rc: own window in the new folder, same profile, args kept intact.
        rm "$rt/bin/claude"     # the restore check above is done; now a fake that prints its args
        printf '#!/bin/sh\nprintf "<%%s>" "$@"; echo; exec sleep 60\n' > "$rt/bin/claude"; chmod +x "$rt/bin/claude"
        tmux send-keys -t =beta:0.0 "AGENT_ENV_PROFILE=work WATERBOX_RC_WAIT=1 bash '$TMP/waterbox-rc' '$rt/p q' --spawn worktree > '$rt/rc.out' 2>&1" Enter
        for _ in {1..50}; do grep -q '<remote-control>' "$rt/rc.out" 2>/dev/null && break; sleep 0.1; done
        grep -qF '<remote-control><--name><p q><--permission-mode><bypassPermissions><--spawn><worktree>' "$rt/rc.out" \
            || { echo "waterbox-rc output: $(cat "$rt/rc.out")"; exit 1; }
        [[ "$(tmux display -p -t '=beta:rc-p q' '#{pane_current_path}')" == "$rt/p q" ]] || { echo "waterbox-rc window"; exit 1; }
        [[ "$(penv '=beta:rc-p q')" == "AGENT_ENV_PROFILE=work " ]] || { echo "waterbox-rc profile"; exit 1; }
        tmux kill-window -t '=beta:rc-p q'
        [[ "$(penv =delta:0.0)" == "WB_RESUME_AGENT=claude WB_RESUME_BUSY=0 WB_RESUME_DIR=$rt/rc WB_RESUME_RUN=remote-control --name 'x y' " ]] \
            || { echo "remote control pane env: $(penv =delta:0.0)"; exit 1; }
        ! tmux show-environment -t =beta | grep -q '^WB_RESUME' || { echo "restore vars leaked into the session env"; exit 1; }
    ) || fail "tmux session restore did not reproduce the saved layout and chats"
    ok "session restore rebuilds the tmux layout and reopens only the pane's own chats and claude rc"
    if command -v zsh >/dev/null 2>&1; then
        run=$(python3 -c 'import shlex, sys; print(shlex.join(sys.argv[1:]))' remote-control --name "x 'y" '' '$HOME')
        assert_eq $'claude\nremote-control\n--name\nx \'y\n\n$HOME' \
            "$(zsh -fc 'cmd=(claude "${(@Q)${(z)1}}"); print -rl -- "${cmd[@]}"' _ "$run")" \
            "zshrc splits the saved claude rc arguments back exactly"
    fi
else
    skip_test "functional tmux session restore (tmux unavailable)"
fi

# Static boundary invariants are intentionally redundant: a future edit should
# fail loudly if either boot path loses its user namespace, device cgroup, cgroup
# limits, mount flags, or if namespace entry becomes partial.
assert_eq 2 "$(grep -c -- '--property=DevicePolicy=closed' "$WB")" "closed device policy boot count"
[[ "$(grep -c -- '--private-users=pick --private-users-ownership=map' "$WB")" -ge 2 ]] \
    || fail "private-user isolation missing from a secure path"
assert_eq 0 "$(grep -E '^[[:space:]]*nsenter ' "$WB" | grep -vc -- '--all' || true)" "partial nsenter count"
assert_eq 0 "$(grep -Ec '^[[:space:]]*machinectl status' "$TMP/helper.bash" || true)" "raw guest process-tree status count"
# sudo keeps the caller's working directory: the helper leaves it before any verb
# runs, and every Python it starts is isolated (-I), so nothing is imported from
# the caller's directory or environment as root.
assert_eq 'cd / || exit 1' "$(grep -v -e '^#' -e '^$' "$TMP/helper.bash" | head -n 1)" "the helper starts with cd /"
assert_eq 0 "$(grep 'python3' "$TMP/helper.bash" | grep -v '^[[:space:]]*#' | grep -vc 'python3 -I ' || true)" \
    "every helper Python runs isolated"
[[ "$(grep -cE 'python3 -I ' "$TMP/helper.bash")" -ge 5 ]] || fail "helper Python invocations not found"
# The share-mount shim gets the box_devnode treatment: no import after the chroot.
mib=$(awk '/^mount_into_box\(\)/,/^PY$/' "$TMP/helper.bash")
awk "/<<'PY'/{c=1; next} /^PY\$/{exit} c" <<< "$mib" > "$TMP/mountshim.py"
python3 -m py_compile "$TMP/mountshim.py"
for needle in 'signal.SIG_DFL' 'signal.SIGPIPE' 'except BaseException' 'os._exit(' 'finally:'; do
    assert_has "$mib" "$needle" "the share-mount shim hardening: $needle"
done
assert_eq 0 "$(grep -c 'print(' "$TMP/mountshim.py" || true)" "the share-mount shim never prints after the chroot"
assert_has "$(python3 -I "$TMP/mountshim.py" 0 /a /b - /w 2>&1 || true)" "idmap mount: invalid container leader" \
    "the share-mount shim still validates its arguments"
assert_has "$(grep -n 'boot-time settings' "$WB")" 'Display/GPU/audio/gamepad flags' "USB is no longer a boot flag"
for setting in TasksMax OOMPolicy; do
    [[ "$(grep -c -- "--property=$setting" "$WB")" -ge 2 ]] \
        || fail "$setting missing from a boot path"
done
# Memory, CPU and I/O limits live on the slice every environment shares, so two
# running boxes together stay inside the single-box budget.
assert_eq 2 "$(grep -c -- '--slice=waterbox.slice' "$TMP/helper.bash")" "both boot paths join the shared slice"
assert_eq 0 "$(grep -cE -- '--property=(MemoryHigh|MemoryMax|MemorySwapMax|CPUWeight|IOWeight)=' "$TMP/helper.bash" || true)" \
    "per-unit memory/CPU/IO limits would bypass the shared cap"
slice_fn=$(awk '/^ensure_slice\(\)/,/^}/' "$TMP/helper.bash")
for setting in MemoryMax MemorySwapMax CPUWeight IOWeight; do
    assert_has "$slice_fn" "\"$setting=" "shared slice sets $setting"
done
assert_eq 0 "$(grep -c 'MemoryHigh=' "$TMP/helper.bash" || true)" "no soft limit: it stalls the box instead of ending the greedy program"
assert_eq 2 "$(grep -c -- '--property=OOMScoreAdjust=500' "$TMP/helper.bash")" "a host out of RAM ends box programs first"
assert_has "$(awk '/^configure_dotfiles\(\)/,/^}/' "$WB")" 'DefaultOOMPolicy=continue' "an OOM kill does not take the tmux pane along"
# The box's /proc/meminfo: the shared limit, with MemAvailable lowered by whoever is
# using the RAM (this box, another environment, or the host), and the box's own use.
mkdir -p "$TMP/mem/own" "$TMP/mem/all"
awk '/^write_meminfo\(\)/,/^}/' "$TMP/helper.bash" > "$TMP/meminfo.bash"
mem_stat() {   # <dir> <anon MiB>
    printf '%s\n' "anon $(($2 << 20))" "file $((1024 << 20))" "kernel $((300 << 20))" "shmem $((100 << 20))" \
        "slab_reclaimable $((200 << 20))" "slab_unreclaimable $((50 << 20))" "active_anon $(($2 << 20))" \
        'inactive_anon 0' 'active_file 0' 'inactive_file 0' > "$TMP/mem/$1/memory.stat"
}
mem_case() {   # <host available MiB> <all environments' anon MiB> → "total free available anon swap" in MiB
    printf 'MemTotal: %d kB\nMemFree: 1 kB\nMemAvailable: %d kB\nAnonPages: 9 kB\nSwapTotal: 2097152 kB\nSwapFree: 2097152 kB\nHugePages_Total: 0\n' \
        $((32768 * 1024)) $(($1 * 1024)) > "$TMP/mem/host"
    echo $((20480 << 20)) > "$TMP/mem/all/memory.max"
    echo $((200 << 20)) > "$TMP/mem/all/memory.swap.max"; echo 0 > "$TMP/mem/all/memory.swap.current"
    echo $((3000 << 20)) > "$TMP/mem/own/memory.current"
    mem_stat own 2000; mem_stat all "$2"
    (source "$TMP/meminfo.bash"; write_meminfo "$TMP/mem/out" "$TMP/mem/own" "$TMP/mem/all" "$TMP/mem/host" once)
    awk '{v[$1]=$2/1024} END{print v["MemTotal:"], v["MemFree:"], v["MemAvailable:"], v["AnonPages:"], v["SwapTotal:"]}' "$TMP/mem/out"
}
assert_eq "20480 17480 18280 2000 200" "$(mem_case 30000 2000)" "box alone: what is left of the shared limit"
mem_inode=$(stat -c %i "$TMP/mem/out")
assert_eq "20480 8280 8280 2000 200" "$(mem_case 30000 12000)" "another environment's use lowers the available RAM"
assert_eq "20480 5000 5000 2000 200" "$(mem_case 5000 2000)" "the host's use lowers the available RAM"
assert_eq "$mem_inode" "$(stat -c %i "$TMP/mem/out")" "the mounted file is rewritten in place"
grep -qx 'HugePages_Total: *0' "$TMP/mem/out" || fail "unknown meminfo lines are kept"
for fn in boot_full boot_min; do
    assert_has "$(awk "/^$fn\\(\\)/,/^}/" "$TMP/helper.bash")" $'\n    start_meminfo\n' "$fn gives the box its memory figures"
done
assert_has "$(awk '/^    meminfo\)/,/^        ;;$/' "$TMP/helper.bash")" '[ -z "${SUDO_UID:-}" ]' "the memory writer is not reachable through sudo"
assert_has "$mib" 'mount_attrs |= MOUNT_ATTR_RDONLY' "the box gets its memory figures read-only"
ok "the box sees the shared RAM limit and what the host and other environments leave of it"
assert_eq 2 "$(grep -c '^    ensure_slice \\$' "$TMP/helper.bash")" "both boot paths fail closed without the slice"
assert_has "$(sed -n '1,/^verb=/p' "$TMP/helper.bash")" 'if [ "${1:-}" = --env ]; then' "helper takes --env first"
assert_has "$(grep -A4 'cat <<EOF' "$WB" | head -0; grep -F 'declare -f _valid_env_id _env_ids_apply _env_dir_for' "$WB")" \
    'declare -f' "helper receives the CLI's environment identity verbatim"
assert_has "$(grep -n 'MOUNT_ATTR_NOSUID.*MOUNT_ATTR_NODEV' "$TMP/helper.bash")" \
    "MOUNT_ATTR_NOSUID" "share mount nosuid/nodev attributes"
assert_has "$(grep -A25 'del|detach)' "$WB")" "is_running && ensure_helper" \
    "live detach helper refresh"
assert_has "$(grep -A40 'del|detach)' "$WB")" "it remains shared" \
    "live detach rollback"
assert_has "$(grep -F -A8 'if [ "$keep_shares" != 1 ]; then' "$WB")" \
    ': > "$PENDING_SHARE_LIST"' "reset pending-share cleanup"
{ cat "$TMP/env.bash"; cat "$TMP/helper.bash"; } > "$TMP/helper-run.bash"
assert_has "$(env -u SUDO_UID bash "$TMP/helper-run.bash" --env 16 state 2>&1 || true)" "bad environment id" \
    "helper rejects an out-of-range environment"
assert_has "$(env -u SUDO_UID bash "$TMP/helper-run.bash" state --env 3 2>&1 || true)" "no valid target user" \
    "helper ignores --env anywhere but first"
assert_has "$(env -u SUDO_UID bash "$TMP/helper-run.bash" --env 3 state 2>&1 || true)" "no valid target user" \
    "helper accepts a valid leading --env"
assert_eq 0 "$(grep -E 'sudo (-n )?"\$HELPER_PATH"' "$WB" | grep -vc '"\$HELPER_PATH" --env "\$WB_ENV"' || true)" \
    "every helper invocation names the active environment"
ok "primary isolation, device, namespace, resource, and share-mount invariants"

# --usb is gone: whole-bus sharing must not come back in any form.
parser_fails start --usb
assert_has "$(run_parser start --usb 2>&1 || true)" "--usb was removed; share devices with 'waterbox share usb'" \
    "--usb points to share usb"
assert_eq 0 "$(grep -cE 'char-usb_device|char-ttyUSB|char-ttyACM|--bind=/dev/bus/usb|usb_grant|WATERBOX_USB' "$TMP/helper.bash" "$WB" | awk -F: '{s+=$NF} END {print s}')" \
    "no whole-bus USB sharing remains"
assert_has "$(awk '/^power_off\(\)/,/^}/' "$TMP/helper.bash")" 'device_revoke' "stop revokes gamepad ACLs"
ok "whole-bus --usb is removed"

# Missing readiness may trigger an automatic retry only with Waterbox's separate
# host marker; deleting the in-box marker alone must never authorize a wipe.
assert_has "$(grep -F -A8 'if [ -e "$JAIL_ROOT" ] && [ ! -f "$BOOTSTRAP_IN_PROGRESS" ]; then' "$WB")" \
    "will not erase it automatically" "missing-ready refusal"
assert_has "$(grep -F -A3 '_guard_jail_path "$JAIL_ROOT/etc/pacman.conf"' "$WB")" \
    "sudo sed -i" "post-package pacman guard"
assert_has "$(grep -F -A18 'if ! ( bootstrap_sandbox ); then' "$WB")" \
    "Your original home is safe at" "failed reset home recovery"
ok "bootstrap retry and post-package host-root writes fail closed"

# --- Environments --------------------------------------------------------------
# Env identity is a pure function of the id; env 0 keeps every single-box name.
(
    log_warn() { :; }
    # shellcheck disable=SC1090
    source "$TMP/env.bash"
    HOME="$TMP/envhome"; CONFIG_DIR="$HOME/.waterbox"; ENV_REGISTRY="$CONFIG_DIR/envs.list"
    _env_ids_apply 0
    [[ "$MACHINE_NAME $VE_IFACE $HOST_IP $CONTAINER_IP" == "waterbox ve-waterbox 10.20.30.1 10.20.30.2" ]]
    _env_ids_apply 15
    [[ "$MACHINE_NAME $VE_IFACE $HOST_IP" == "waterbox-15 ve-waterbox-15 10.20.45.1" ]]
    [[ "${#VE_IFACE}" -le 15 ]]
    ! _valid_env_id 16 && ! _valid_env_id 01 && ! _valid_env_id '' && _valid_env_id 7
    _use_env 3; [[ "$JAIL_ROOT" == "$HOME/.waterbox/envs/3/root" && "$AUTOSTART_UNIT" == waterbox-autostart-3.service ]]
    _use_env 0
    [[ "$JAIL_ROOT" == "$HOME/.waterbox/root" && "$SHARE_LIST" == "$HOME/.waterbox/shared_paths" ]]
    [[ "$AUTOSTART_UNIT" == waterbox-autostart.service ]]
    # First run (no box yet): the registry starts empty, so the first environment
    # can be created interactively. An upgrade from a single box adopts it as main.
    HOME="$TMP/envfresh" CONFIG_DIR="$TMP/envfresh/.waterbox" ENV_REGISTRY="$TMP/envfresh/.waterbox/envs.list" \
        bash -c 'source "$1"; _env_registry_init; [[ -f "$ENV_REGISTRY" && -z "$(_env_rows)" ]]' _ "$TMP/env.bash"
    mkdir -p "$HOME/.waterbox/root"
    _env_registry_init; [[ "$(_env_rows)" == "0 main" ]]
    id=$(_env_create gaming); [[ "$id" == 1 ]]
    ! _env_create gaming >/dev/null 2>&1
    ! _env_create 'bad name' >/dev/null 2>&1
    ! _env_create -x >/dev/null 2>&1
    mkdir -p "$HOME/.waterbox/envs/2/root"                 # leftover rootfs: slot skipped
    mkdir -p "$HOME/.waterbox/envs/3"; : > "$HOME/.waterbox/envs/3/shared_paths"   # leftover config too
    [[ "$(_env_create third)" == 4 ]]
    _env_rename main agents
    [[ "$(_env_id_of agents)" == 0 && "$(_env_name_of 1)" == gaming ]]
    ! _env_rename agents gaming >/dev/null 2>&1
    printf 'junk\n99 x\n2 ok extra\n' >> "$ENV_REGISTRY"
    [[ "$(_env_rows | wc -l)" == 3 && "$(_env_names)" == "agents gaming third" ]]
    # Gaming kind: kept through rename/delete rewrites, invisible to _env_rows.
    play=$(_env_create play game); _env_is_game "$play"; ! _env_is_game 0
    _env_rename play arcade; _env_is_game "$(_env_id_of arcade)"
    [[ "$(_env_rows | awk -v i="$play" '$1 == i')" == "$play arcade" ]]
    out=$(_env_create 'b d' 2>/dev/null) || true; [[ -z "$out" ]]   # warnings never land in the id
) || fail "environment identity/registry"
ok "environment identity, registry migration, create and rename"

# Environment resolution for per-box commands and the cross-environment picker.
awk '/^_env_label\(\)/ { c=1 } c && /^# `waterbox env \[list/ { exit } c { print }' "$WB" > "$TMP/env-select.bash"
awk '/^_session_rows\(\)/ { c=1 } c && /^# Name a new session in the active/ { exit } c { print }' "$WB" > "$TMP/session-rows.bash"
(
    log_warn() { :; }; log_info() { :; }
    log_error() { echo "ERR:$1"; exit 64; }
    # shellcheck disable=SC1090
    source "$TMP/env.bash"; source "$TMP/env-select.bash"; source "$TMP/session-rows.bash"
    HOME="$TMP/selhome"; CONFIG_DIR="$HOME/.waterbox"; ENV_REGISTRY="$CONFIG_DIR/envs.list"
    mkdir -p "$CONFIG_DIR"; printf '0 main\n' > "$ENV_REGISTRY"
    RUNNING=" "
    is_running() { [[ "$RUNNING" == *" $WB_ENV "* ]]; }
    # One environment: always it, no question asked.
    CLI_ENV_NAME=""; WB_ENV_RESOLVED=0; _resolve_env </dev/null; [[ "$WB_ENV" == 0 ]]
    printf '0 main\n1 gaming\n2 spare\n' > "$ENV_REGISTRY"
    # The only running one wins.
    RUNNING=" 1 "; WB_ENV_RESOLVED=0; _resolve_env </dev/null; [[ "$WB_ENV" == 1 ]]
    # Ambiguous without a terminal: an error naming --env, never a guess.
    RUNNING=" 0 1 "; WB_ENV_RESOLVED=0
    [[ "$( (_resolve_env </dev/null) )" == ERR:*--env* ]]
    # --env wins; an unknown name is an error.
    CLI_ENV_NAME=spare; WB_ENV_RESOLVED=0; _resolve_env; [[ "$WB_ENV" == 2 ]]
    # A later loop over environments must not leak into the resolved choice.
    _use_env 0; _resolve_env; [[ "$WB_ENV" == 2 ]]
    CLI_ENV_NAME=nope; WB_ENV_RESOLVED=0; [[ "$( (_resolve_env) )" == ERR:*nope* ]]
    # The picker lists running environments' sessions with the environment name.
    CLI_ENV_NAME=""
    _live_sessions() { [[ "$WB_ENV" == 0 ]] && printf 'work\nbox\n'; [[ "$WB_ENV" == 1 ]] && echo box; return 0; }
    _session_rows
    [[ "${#SR_NAME[@]}" == 3 && "${SR_ENV[2]}" == 1 && "${SR_LABEL[2]}" == *"[gaming]"* ]]
    CLI_ENV_NAME=gaming; _session_rows; [[ "${#SR_NAME[@]}" == 1 ]]
    # A named start finds the environment that already has that session.
    CLI_ENV_NAME=""
    container_tmux() { [[ "$3" == "=only-gaming" && "$WB_ENV" == 1 ]] || [[ "$3" == "=box" ]]; }
    [[ "$(_session_matches only-gaming)" == 1 ]]
    [[ "$(_session_matches box | paste -sd' ')" == "0 1" ]]
    # Host wakes record their environment; units older than environments mean env 0.
    HOSTWAKE_GLOB="$TMP/selwake/waterbox-hostwake-"; mkdir -p "$TMP/selwake"
    echo 'ExecStart=/h --env 2 wake p --user 1000' > "${HOSTWAKE_GLOB}5.service"
    echo 'ExecStart=/h wake p --user 1000' > "${HOSTWAKE_GLOB}6.service"
    [[ "$(_hostwake_env 5)" == 2 && "$(_hostwake_env 6)" == 0 ]]
) || fail "environment resolution and cross-environment session rows"
start_body=$(awk '/^start_sandbox\(\)/,/^}/' "$WB")
assert_has "$start_body" '_env_ensure_one' "first start creates an environment"
assert_has "$start_body" 'exists in several environments' "an ambiguous named session is refused"
assert_has "$(awk '/^_pick_session\(\)/,/^}/' "$WB")" \
    'Select a session (↑/↓ move · Enter attach · a new · r rename · d kill · q quit):' "picker prompt kept"
assert_has "$(awk '/^_env_menu\(\)/,/^}/' "$WB")" \
    'Select an environment (↑/↓ move · Enter $verb · a new · r rename · d delete · q quit):' "environment menu"
assert_has "$(awk '/^restart_sandbox\(\)/,/^}/' "$WB")" 'CLI_ENV_NAME=' "restart comes back in its environment"
del_body=$(awk '/^_env_delete\(\)/,/^}/' "$WB")
assert_has "$del_body" 'Stop it first' "delete refuses a running environment"
assert_has "$del_body" 'Type the environment name' "delete requires the name typed back"
assert_has "$del_body" 'realpath -e -- "$JAIL_ROOT"' "delete refuses a redirected rootfs path"
[[ "$(grep -n '_remove_env_hostwakes \\' <<< "$del_body" | cut -d: -f1)" -lt \
   "$(grep -n 'sudo rm -rf -- "$JAIL_ROOT"' <<< "$del_body" | cut -d: -f1)" ]] \
    || fail "delete must drop the environment's wakes before its rootfs"
assert_has "$(awk '/^reset_sandbox\(\)/,/^}/' "$WB")" '_remove_env_hostwakes' "reset removes only its environment's wakes"
# The first environment: a question on a terminal, a plain one otherwise.
ensure_body=$(awk '/^_env_ensure_one\(\)/,/^}/' "$WB")
assert_has "$ensure_body" 'if [ -t 0 ] && [ -t 1 ] && _ask_gaming_env; then kind=game; fi' \
    "an interactive first run asks whether the first environment is for games"
(
    log_info() { :; }; log_warn() { :; }; log_error() { echo "ERR:$1"; exit 64; }
    source "$TMP/env.bash"; source "$TMP/env-select.bash"
    HOME="$TMP/ensure-home"; CONFIG_DIR="$HOME/.waterbox"; ENV_REGISTRY="$CONFIG_DIR/envs.list"
    _ask_gaming_env() { echo ASKED; return 0; }
    out=$(_env_ensure_one </dev/null)
    [[ "$out" != *ASKED* && "$(_env_rows_full)" == "0 main" ]]          # no terminal: no question
) || fail "a non-interactive first run must create a plain environment without asking"
ok "environment resolution, cross-environment picker and delete safeguards"

# --audio: the box gets only a sandboxed, module-loading-free Pulse bridge on the
# host. Never the host's PipeWire socket (clients there can make the daemon load
# plugins with their own properties) and never the host's Pulse socket.
assert_has "$(run_parser start --audio)" "CALL:start" "start accepts --audio"
assert_has "$(run_parser restart --gamepad)" "CALL:restart" "restart accepts --gamepad"
assert_has "$(run_parser start --game)" "gui=1:here=0:audio=1:gamepad=1:x11=0" \
    "--game is display + audio + gamepads, never --x11"
parser_fails status --audio
parser_fails reset --gamepad
parser_fails share list --audio
parser_fails stop --game
check_fn=$(awk '/^check_audio_host\(\)/,/^}/' "$TMP/helper.bash")
assert_has "$check_fn" 'sock="/run/user/$wb_uid/pipewire-0"' "audio checks only the host user's PipeWire socket"
assert_has "$check_fn" '[ ! -L "$sock" ]' "audio rejects a symlinked socket"
assert_has "$check_fn" '[ ! -L "$dir" ]' "audio rejects a symlinked runtime dir"
assert_eq 0 "$(grep -c 'pulse/native' "$WB" || true)" "the host Pulse socket is never mounted"
assert_eq 0 "$(grep -c 'waterbox-pipewire' "$WB" || true)" "the host PipeWire socket is never mounted"
assert_has "$(grep -F -A4 'allowed_gui = {' "$TMP/helper.bash")" '/tmp/.waterbox-pulse' "mount shim allows only the fixed audio target"
assert_has "$(awk '/^mount_audio_bridge\(\)/,/^}/' "$TMP/helper.bash")" \
    'mount_into_box "$AUDIO_SOCK" /tmp/.waterbox-pulse' "only the bridge's socket enters the box"
(
    eval "$(awk '/^audio_paths\(\)/,/^}/; /^audio_bridge_conf\(\)/,/^}/' "$TMP/helper.bash")"
    AUDIO_ROOT=/run/waterbox-pulse wb_uid=1000 wb_env=2
    audio_paths; conf=$(audio_bridge_conf)
    grep -qx '    pulse.allow-module-loading = false' <<< "$conf"
    grep -qx '    server.address = \[ "unix:/run/waterbox-pulse/1000-2/native" \]' <<< "$conf"
    grep -qx '    server.dbus-name = ""' <<< "$conf"
    ! grep -q 'tcp:' <<< "$conf"
) || fail "the audio bridge must refuse module loading and listen only on its own socket"
bridge=$(awk '/^start_audio_bridge\(\)/,/^}/' "$TMP/helper.bash")
for prop in 'NoExecPaths=/' 'ExecPaths="/usr -/lib -/lib64"' 'MemoryDenyWriteExecute=yes' \
        'RestrictAddressFamilies=AF_UNIX' 'ProtectSystem=strict' 'ProtectHome=tmpfs' \
        'ReadWritePaths="$AUDIO_DIR"' 'InaccessiblePaths="-/mnt -/media -/run/media"' \
        'BindsTo="$MACHINE_NAME.service"' '--uid="$wb_uid"'; do
    assert_has "$bridge" "$prop" "audio bridge sandbox: $prop"
done
assert_has "$(awk '/^power_off\(\)/,/^}/' "$TMP/helper.bash")" 'stop_audio_bridge' "stop removes the audio bridge"
assert_has "$(cat "$TMP/zshrc")" '[ -f /etc/waterbox/boot-env ] && source /etc/waterbox/boot-env' "shell sources the boot env"
# Functional: refresh masks the box's own PipeWire/Pulse units (absolute-target
# symlinks replaced in place, never followed), removes 1.23 development drop-ins,
# points libpulse at the bridge, and still refuses a redirected directory.
(
    log_error() { echo "ERR:$1"; exit 64; }
    eval "$(awk '/^_in_jail\(\)/,/^}/' "$WB")"
    eval "$(awk '/^_guard_jail_path\(\)/,/^}/' "$WB")"
    eval "$(awk '/^wb_tee\(\)/,/^}/' "$WB")"
    eval "$(awk '/^configure_audio_units\(\)/,/^}/' "$WB")"
    sudo() { "$@"; }
    JAIL_ROOT="$TMP/audio-root"; u="$JAIL_ROOT/etc/systemd/user"
    mkdir -p "$u/sockets.target.wants" "$u/pipewire-pulse.service.d"
    ln -s /usr/lib/systemd/user/pipewire-pulse.socket "$u/pipewire-pulse.socket"
    echo old > "$u/pipewire-pulse.service.d/waterbox.conf"
    configure_audio_units; configure_audio_units
    for unit in pipewire.service pipewire.socket wireplumber.service pipewire-pulse.service pipewire-pulse.socket; do
        [[ "$(readlink "$u/$unit")" == /dev/null ]] || { echo "not masked: $unit"; exit 1; }
    done
    [[ ! -e "$u/pipewire-pulse.service.d" ]]
    grep -qx 'default-server = unix:/tmp/.waterbox-pulse' "$JAIL_ROOT/etc/pulse/client.conf.d/50-waterbox.conf"
    rm -rf "$JAIL_ROOT/etc/systemd/user"; mkdir -p "$TMP/audio-outside"
    ln -s "$TMP/audio-outside" "$JAIL_ROOT/etc/systemd/user"
    [[ "$( (configure_audio_units) 2>&1)" == ERR:Refusing* ]]
    [[ -z "$(ls -A "$TMP/audio-outside")" ]]
) || fail "in-box audio config must survive refresh and refuse a redirected directory"
boot_env=$(awk '/^write_boot_env\(\)/,/^}/' "$TMP/helper.bash")
assert_has "$boot_env" '_in_jail "$target" && _in_jail "$old_marker"' "boot-env writes are contained"
(
    eval "$boot_env"
    _in_jail() { case "$(realpath -m "$1")" in "$JAIL_ROOT"/*) return 0 ;; *) return 1 ;; esac; }
    JAIL_ROOT="$TMP/bootenv-root"; mkdir -p "$JAIL_ROOT/etc/waterbox"
    : > "$JAIL_ROOT/etc/waterbox/audio-on"
    write_boot_env 1 0
    [[ ! -e "$JAIL_ROOT/etc/waterbox/audio-on" ]]
    grep -qx 'export PULSE_SERVER="unix:/tmp/.waterbox-pulse"' "$JAIL_ROOT/etc/waterbox/boot-env"
    write_boot_env 0 1
    ! grep -q PULSE_SERVER "$JAIL_ROOT/etc/waterbox/boot-env"
    grep -q SDL_JOYSTICK_DISABLE_UDEV "$JAIL_ROOT/etc/waterbox/boot-env"
    write_boot_env 0 0
    [[ ! -e "$JAIL_ROOT/etc/waterbox/boot-env" ]]
) || fail "the boot env must follow exactly this boot's flags"
ok "audio reaches the host only through a sandboxed Pulse bridge without module loading"

# Wayland-only GUI boots give X11 programs an X server of the box's own.
x_units=$(awk '/^configure_box_x11\(\)/,/^}/' "$WB")
assert_has "$x_units" 'ExecStart=/usr/bin/xwayland-satellite :$BOX_X11_DISPLAY' "box X server unit"
assert_has "$x_units" 'User=$USER_NAME' "box X server runs as the guest user"
(
    eval "$(awk '/^write_gui_env\(\)/,/^}/' "$TMP/helper.bash")"
    _in_jail() { return 0; }
    JAIL_ROOT="$TMP/boxx-root" BOX_X11_DISPLAY=42 BOX_X11=0
    mkdir -p "$JAIL_ROOT/etc/waterbox" "$JAIL_ROOT/usr/bin"
    GUI_TARGETS=(/tmp/.waterbox-wayland)
    write_gui_env; ! grep -q DISPLAY= "$JAIL_ROOT/etc/waterbox/gui-env"     # no satellite installed
    [[ "$BOX_X11" == 0 ]]
    : > "$JAIL_ROOT/usr/bin/xwayland-satellite"
    write_gui_env; grep -qx 'export DISPLAY=":42"' "$JAIL_ROOT/etc/waterbox/gui-env"
    [[ "$BOX_X11" == 1 ]]
    BOX_X11=0; GUI_TARGETS=(/tmp/.waterbox-wayland /tmp/.X11-unix/X1)
    write_gui_env; grep -qx 'export DISPLAY=":1"' "$JAIL_ROOT/etc/waterbox/gui-env"
    [[ "$BOX_X11" == 0 ]]                                                     # --x11 uses the host's X
) || fail "only Wayland-only boots with xwayland-satellite installed get the box's own X server"
assert_has "$(awk '/^boot_full\(\)/,/^}/' "$TMP/helper.bash")" 'systemctl -M "$MACHINE_NAME" start --no-block waterbox-xwayland.service' \
    "the helper starts the box's X server inside the box after mounting the Wayland socket"
ok "X11 programs on Wayland get an X server private to the box"

# --gamepad: joysticks and their own hidraw only, exact-path DeviceAllow, and a
# guard that revokes a node once it is unplugged (its number may go to a keyboard).
awk '/^_is_chardev\(\)/ { c=1 } c && /^# --- end gamepad collect/ { exit } c { print }' "$TMP/helper.bash" > "$TMP/pad.bash"
[[ -s "$TMP/pad.bash" ]] || fail "could not extract gamepad selection"
(
    # shellcheck disable=SC1090
    source "$TMP/pad.bash"
    S="$TMP/pad/sys" U="$TMP/pad/udev" D="$TMP/pad/dev"
    mkdir -p "$S/class/input" "$S/class/hidraw" "$U" "$D/input"
    mk() {  # node minor hid-device udev-props...
        local n=$1 m=$2 hid=$3 in="$S/devices/$3/input/input$2"; shift 3
        mkdir -p "$in/$n"
        ln -s "../../devices/$hid/input/input$m/$n" "$S/class/input/$n"
        ln -s ../.. "$in/device"; ln -s .. "$in/$n/device"
        echo "13:$m" > "$in/$n/dev"
        printf 'E:%s\n' "$@" > "$U/c13:$m"; : > "$D/input/$n"
    }
    mk event5 69 hidpad ID_INPUT=1 ID_INPUT_JOYSTICK=1
    mkdir -p "$S/devices/hidpad/input/input69/js0"; : > "$D/input/js0"
    mk event6 70 hidkbd ID_INPUT=1 ID_INPUT_KEY=1 ID_INPUT_KEYBOARD=1
    mk event7 71 hidcombo ID_INPUT=1 ID_INPUT_JOYSTICK=1 ID_INPUT_KEYBOARD=1
    mk event8 72 hidmouse ID_INPUT=1 ID_INPUT_MOUSE=1
    # A keyboard whose media collection is misdetected as a joystick: same HID
    # device (and hidraw) as its key reports, so nothing of it may pass.
    mk event9 73 hidkbd2 ID_INPUT=1 ID_INPUT_JOYSTICK=1
    mk event10 74 hidkbd2 ID_INPUT=1 ID_INPUT_KEY=1 ID_INPUT_KEYBOARD=1
    for h in 0:hidpad 1:hidkbd 2:hidcombo 3:fidokey 4:hidkbd2; do
        mkdir -p "$S/devices/${h#*:}" "$S/class/hidraw/hidraw${h%%:*}"
        ln -s "../../../devices/${h#*:}" "$S/class/hidraw/hidraw${h%%:*}/device"
        : > "$D/hidraw${h%%:*}"
    done
    _is_chardev() { [ -e "$1" ] && [ ! -L "$1" ]; }
    collect_gamepad_nodes "$S" "$U" "$D"
    [[ "${GAMEPAD_NODES[*]}" == "$D/input/event5 $D/input/js0 $D/hidraw0" ]] \
        || { echo "selected: ${GAMEPAD_NODES[*]}"; exit 1; }
    # Each pick carries the sysfs identity the guard compares against later.
    [[ "${#GAMEPAD_IDS[@]}" == 3 && "${GAMEPAD_IDS[0]}" == "$(realpath "$S/devices/hidpad/input/input69/event5")" ]]
) || fail "gamepad selection must pass only joysticks, their js nodes and their own hidraw"
assert_eq 0 "$(grep -E 'bind=.*uinput|DeviceAllow=.*uinput' "$TMP/helper.bash" | wc -l)" "uinput is never bound or allowed"
assert_eq 0 "$(grep -cE 'char-input|char-hidraw' "$TMP/helper.bash" || true)" "no whole-major input/hidraw DeviceAllow"
full_boot=$(awk '/^boot_full\(\)/,/^}/' "$TMP/helper.bash")
assert_has "$full_boot" 'props+=(--property=DeviceAllow="$n rw")' "each gamepad node is allowed by exact path"
assert_has "$full_boot" 'devguard_start "${allow_list[@]}" || { [ "$gamepad" = 1 ] && ! gamepad_grant; }' \
    "the watcher runs before pad access is granted; failure stops the box"
guard=$(awk '/^    devguard\)/,/^        ;;$/' "$TMP/helper.bash")
assert_has "$guard" '[ -z "${SUDO_UID:-}" ]' "the guard cannot be driven through sudo"
assert_has "$guard" '"UDEV - "*|ACTION=add|ACTION=remove) devices_reconcile || exit 1 ;;' \
    "the watcher reconciles once it listens and on every add/remove"
assert_has "$(awk '/^devallow_edit\(\)/,/^}/' "$TMP/helper.bash")" 'set-property --runtime "$MACHINE_NAME.service"' \
    "the guard narrows the running unit's DeviceAllow"
assert_has "$(awk '/^devguard_start\(\)/,/^}/' "$TMP/helper.bash")" '--property=BindsTo="$MACHINE_NAME.service"' \
    "the guard lives and dies with its box"
assert_has "$(awk '/^device_revoke\(\)/,/^}/' "$TMP/helper.bash")" '/dev/hidraw*' "stop revokes gamepad ACLs"
assert_has "$(awk '/^power_off\(\)/,/^}/' "$TMP/helper.bash")" 'devguard_clear' "stop removes the guard and its state"
(
    # devguard_drop rewrites the recorded list and applies all remaining entries.
    eval "$(awk '/^devallow_edit\(\)/,/^}/; /^devguard_drop\(\)/,/^}/' "$TMP/helper.bash")"
    DEVGUARD_ALLOW="$TMP/guard-allow" DEVGUARD_PADS="$TMP/guard-pads" MACHINE_NAME=waterbox-2
    printf '%s\n' 'char-pts rw' '/dev/input/event5 rw' '/dev/input/event55 rw' > "$DEVGUARD_ALLOW"
    printf '%s\n' '/dev/input/event5 /sys/a' '/dev/input/event55 /sys/b' > "$DEVGUARD_PADS"
    logger() { :; }
    # A failed narrowing stops the box and keeps the node recorded (fail closed).
    systemctl() { printf '%s\n' "$*" >> "$TMP/guard-fail"; [[ "$1" != set-property ]]; }
    ! devguard_drop /dev/input/event5
    grep -qx 'stop waterbox-2.service' "$TMP/guard-fail"
    grep -qx '/dev/input/event5 rw' "$DEVGUARD_ALLOW"
    systemctl() { printf '%s\n' "$@" > "$TMP/guard-call"; }
    devguard_drop /dev/input/event5
    [[ "$(cat "$DEVGUARD_ALLOW")" == $'char-pts rw\n/dev/input/event55 rw' ]]
    [[ "$(cat "$DEVGUARD_PADS")" == '/dev/input/event55 /sys/b' ]]
    [[ "$(cat "$TMP/guard-call")" == $'set-property\n--runtime\nwaterbox-2.service\nDeviceAllow=\nDeviceAllow=char-pts rw\nDeviceAllow=/dev/input/event55 rw' ]]
) || fail "device guard must drop exactly the removed node, and fail closed"
assert_has "$(awk '/^devguard_start\(\)/,/^}/' "$TMP/helper.bash")" 'changed device during the boot' \
    "a node that changed device before the guard started fails the boot"
assert_has "$(awk '/^devguard_start\(\)/,/^}/' "$TMP/helper.bash")" 'StartLimitIntervalSec=0' \
    "the guard is never rate-limited into staying down"
assert_has "$(awk '/^devguard_start\(\)/,/^}/' "$TMP/helper.bash")" '--property=TimeoutStopSec=5' \
    "a stuck shim in the guard's cgroup does not hold a guard restart"
ok "gamepads: joysticks only, exact-path access, guarded against minor-number reuse"

# --- USB device shares ------------------------------------------------------------
# Inside `( … ) || fail` errexit is off, so every check must exit on its own.
t_ok() { "$@" || { echo "expected success: $*" >&2; exit 1; }; }
t_no() { ! "$@" || { echo "expected failure: $*" >&2; exit 1; }; }
t_eq() { [[ "$2" == "$1" ]] || { echo "expected '$1', got '$2'" >&2; exit 1; }; }
# Fake sysfs: devices under $US/devices, bus links under $US/bus/usb/devices,
# char-device links under $US/dev/char (like /sys/dev/char).
US="$TMP/usb-sys"
usb_fake_dev() {   # port vid pid serial [class] [product]
    local d="$US/devices/pci0/usb3/$1"
    mkdir -p "$d" "$US/bus/usb/devices"
    printf '%s\n' "$2" > "$d/idVendor"; printf '%s\n' "$3" > "$d/idProduct"
    printf '%s\n' "${5:-00}" > "$d/bDeviceClass"; printf '%s\n' "${6:-Thing}" > "$d/product"
    if [ -n "$4" ]; then printf '%s\n' "$4" > "$d/serial"; fi
    ln -sfn "../../../devices/pci0/usb3/$1" "$US/bus/usb/devices/$1"
}
usb_fake_node() {   # sysfs dir under $US/devices, maj:min, DEVNAME
    local d="$US/devices/$1"
    mkdir -p "$d" "$US/dev/char"
    printf '%s\n' "$2" > "$d/dev"
    printf 'MAJOR=%s\nMINOR=%s\nDEVNAME=%s\n' "${2%:*}" "${2#*:}" "$3" > "$d/uevent"
    ln -sfn "$(realpath "$d")" "$US/dev/char/$2"
}
usb_fake_dev 3-7 10c4 ea60 0001 00 "CP2102 USB to UART Bridge Controller"
usb_fake_node pci0/usb3/3-7 189:105 bus/usb/003/105
usb_fake_node "pci0/usb3/3-7/3-7:1.0/ttyUSB0/tty/ttyUSB0" 188:0 ttyUSB0
printf 'ff\n' > "$US/devices/pci0/usb3/3-7/3-7:1.0/bInterfaceClass"
ln -sfn "../../../devices/pci0/usb3/3-7/3-7:1.0" "$US/bus/usb/devices/3-7:1.0"
usb_fake_dev 3-8 10c4 ea60 0001                       # an identical clone adapter
usb_fake_dev 3-1 05e3 0610 "" 09                      # a hub
usb_fake_dev 3-3 27c6 6584 "" 00 "Goodix MISC"        # no serial
ln -sfn ../../../devices/pci0/usb3 "$US/bus/usb/devices/usb3"   # a root hub

awk '/^# --- USB device identity/ { c=1 } c && /^# --- end usb identity/ { exit } c { print }' "$WB" > "$TMP/usbid.bash"
[[ -s "$TMP/usbid.bash" ]] || fail "could not extract the usb identity block"
(
    # shellcheck disable=SC1090
    source "$TMP/usbid.bash"
    t_ok _usb_valid_rule '10c4:ea60 serial=0001 port=* name=CP2102'
    t_ok _usb_valid_rule '10c4:ea60 serial=* port=3-7 name=CP2102'
    t_ok _usb_valid_rule '10c4:ea60 serial= port=3-1.4 name='
    t_no _usb_valid_rule '10C4:ea60 serial=0001 port=* name=x'      # uppercase hex
    t_no _usb_valid_rule '10c4:ea60 serial=* port=* name=x'         # would match anything
    t_no _usb_valid_rule '10c4:ea60 serial=0001 port=* name=a b'    # space in a field
    t_no _usb_valid_rule '10c4:ea60 serial=0001 port=../x name=x'
    t_no _usb_valid_rule '10c4:ea60 port=* serial=0001 name=x'      # field order is fixed
    t_eq '' "$(_usb_rule_field '10c4:ea60 serial= port=3-7 name=x' serial)"
    t_eq 3-7 "$(_usb_rule_field '10c4:ea60 serial= port=3-7 name=x' port)"
    t_eq 'CP2102' "$(_usb_rule_field '10c4:ea60 serial=* port=3-7 name=CP2102' name)"
    t_eq '3-3 3-7 3-8' "$(_usb_devices "$US" | sed 's#.*/##' | LC_ALL=C sort | paste -sd' ')"
    t_ok _usb_rule_matches '10c4:ea60 serial=0001 port=* name=x' "$US/bus/usb/devices/3-7"
    t_ok _usb_rule_matches '10c4:ea60 serial=* port=3-7 name=x' "$US/bus/usb/devices/3-7"
    t_no _usb_rule_matches '10c4:ea60 serial=* port=3-7 name=x' "$US/bus/usb/devices/3-8"
    t_no _usb_rule_matches '10c4:ea60 serial=0002 port=* name=x' "$US/bus/usb/devices/3-7"
    t_ok _usb_rule_matches '27c6:6584 serial= port=* name=x' "$US/bus/usb/devices/3-3"
    t_ok _usb_valid_devname ttyUSB0
    t_ok _usb_valid_devname bus/usb/003/105
    t_no _usb_valid_devname ../etc/x
    t_no _usb_valid_devname /dev/sda
    t_no _usb_valid_devname 'a//b'
    t_no _usb_valid_devname bus/./x
    t_no _usb_valid_devname ''
) || fail "usb identity: strict rule format, matching and device listing"
assert_has "$(grep -A1 'declare -f _valid_env_id' "$WB")" '_usb_rule_matches' \
    "the helper gets the usb identity functions verbatim"
ok "usb identity: strict rules, vid:pid+serial+port matching, hubs and interfaces skipped"
usb_fake_node pci0/usb3/3-8 189:106 bus/usb/003/106
usb_fake_node "pci0/usb3/3-8/3-8:1.0/host0/target0:0:0/0:0:0:0/block/sda" 8:0 sda
usb_fake_node "pci0/usb3/3-8/3-8:1.0/evil" 240:1 ../etc/x
awk '/^usb_rules_read\(\)/ { c=1 } c && /^# --- end usb nodes/ { exit } c { print }' "$TMP/helper.bash" > "$TMP/usbnodes.bash"
[[ -s "$TMP/usbnodes.bash" ]] || fail "could not extract the usb node collection block"
(
    # shellcheck disable=SC1090
    source "$TMP/usbid.bash"; source "$TMP/usbnodes.bash"
    wb_uid=$(id -u)
    logger() { :; }
    R="$TMP/usb-rules"
    printf '%s\n' '10c4:ea60 serial=* port=3-7 name=CP2102' 'garbage line' \
        '10c4:ea60 serial=* port=* name=x' > "$R"
    t_eq '10c4:ea60 serial=* port=3-7 name=CP2102' "$(usb_rules_read "$R")"
    ln -sfn "$R" "$TMP/usb-rules-link"
    t_no usb_rules_read "$TMP/usb-rules-link"
    t_eq '' "$(usb_rules_read "$TMP/usb-rules-missing")"
    cp7=$(realpath "$US/devices/pci0/usb3/3-7")
    t_eq "ttyUSB0 188:0 $cp7/3-7:1.0/ttyUSB0/tty/ttyUSB0
bus/usb/003/105 189:105 $cp7" "$(usb_desired_nodes "$R" "$US")"
    # A serial rule matches both clones; a disk and a bad DEVNAME never pass.
    printf '%s\n' '10c4:ea60 serial=0001 port=* name=x' > "$R"
    nodes=$(usb_desired_nodes "$R" "$US")
    t_ok grep -q '^bus/usb/003/106 189:106 ' <<< "$nodes"
    t_no grep -qE '^(sda|\.\./etc/x) ' <<< "$nodes"
    # A number that now resolves to another device is not offered.
    ln -sfn "$(realpath "$US/devices/pci0/usb3/3-3")" "$US/dev/char/188:0"
    t_no grep -q '^ttyUSB0 ' <<< "$(usb_desired_nodes "$R" "$US")"
    ln -sfn "$cp7/3-7:1.0/ttyUSB0/tty/ttyUSB0" "$US/dev/char/188:0"
) || fail "usb node collection: owned rules only, char nodes of matching devices only"
ok "usb node collection: rules file checked, disks/bad names/reused numbers skipped"
(
    # shellcheck disable=SC1090
    source "$TMP/usbid.bash"; source "$TMP/usbnodes.bash"
    eval "$(awk '/^devallow_edit\(\)/,/^}/; /^usb_reconcile\(\)/,/^}/' "$TMP/helper.bash")"
    wb_uid=$(id -u) MACHINE_NAME=waterbox-2 WB_CFG="$TMP/usb-cfg"
    DEVGUARD_ALLOW="$TMP/usb-allow" DEVSTATE_USB="$TMP/usb-state"
    mkdir -p "$WB_CFG"
    printf '%s\n' '10c4:ea60 serial=* port=3-7 name=CP2102' > "$WB_CFG/shared_usb"
    printf '%s\n' 'char-pts rw' > "$DEVGUARD_ALLOW"; rm -f "$DEVSTATE_USB"
    logger() { :; }
    # The shim reports the inode it created; a delete passes it back.
    node_ok() {
        printf '%s\n' "$*" >> "$TMP/usb-nodes"; printf '%s\n' "$*" >> "$TMP/usb-order"
        if [[ "$1" == create ]]; then echo "ino=$((1000 + $4))"; fi
    }
    box_devnode() { node_ok "$@"; }
    ok_ctl()   { printf '%s\n' "$*" >> "$TMP/usb-ctl"; printf '%s\n' "$*" >> "$TMP/usb-order"; }
    fail_set() { printf '%s\n' "$*" >> "$TMP/usb-ctl"; [[ "$1" != set-property ]]; }
    systemctl() { ok_ctl "$@"; }
    : > "$TMP/usb-ctl"; : > "$TMP/usb-nodes"
    t_ok usb_reconcile "$US"
    t_eq $'char-pts rw\n/dev/char/188:0 rw\n/dev/char/189:105 rw' "$(cat "$DEVGUARD_ALLOW")"
    t_eq $'create ttyUSB0 188 0\ncreate bus/usb/003/105 189 105' "$(cat "$TMP/usb-nodes")"
    t_eq 2 "$(wc -l < "$DEVSTATE_USB")"
    t_eq $'ttyUSB0 188:0 1000\nbus/usb/003/105 189:105 1105' "$(cut -d' ' -f1,2,4 "$DEVSTATE_USB")"
    # Idempotent: nothing to do the second time.
    : > "$TMP/usb-ctl"; : > "$TMP/usb-nodes"
    t_ok usb_reconcile "$US"
    t_eq '' "$(cat "$TMP/usb-ctl" "$TMP/usb-nodes")"
    # Unplug: both nodes leave the allowlist in ONE apply, before any node is
    # deleted (a hung delete must not hold back the narrowing of the others).
    mv "$US/bus/usb/devices/3-7" "$TMP/usb-unplugged"
    : > "$TMP/usb-order"
    t_ok usb_reconcile "$US"
    t_eq 'char-pts rw' "$(cat "$DEVGUARD_ALLOW")"
    t_eq $'delete ttyUSB0 188 0 1000\ndelete bus/usb/003/105 189 105 1105' "$(cat "$TMP/usb-nodes")"
    t_eq $'set-property --runtime waterbox-2.service DeviceAllow= DeviceAllow=char-pts rw\ndelete ttyUSB0 188 0 1000\ndelete bus/usb/003/105 189 105 1105' \
        "$(cat "$TMP/usb-order")"
    t_eq 0 "$(wc -l < "$DEVSTATE_USB")"
    mv "$TMP/usb-unplugged" "$US/bus/usb/devices/3-7"
    # Creating a node fails (the shim timed out): narrowed back, not recorded, box kept.
    box_devnode() { printf '%s\n' "$*" >> "$TMP/usb-nodes"; [[ "$1" != create ]] || return 137; }
    : > "$TMP/usb-ctl"; : > "$TMP/usb-nodes"
    t_ok usb_reconcile "$US"
    t_eq 'char-pts rw' "$(cat "$DEVGUARD_ALLOW")"
    t_eq 0 "$(wc -l < "$DEVSTATE_USB")"
    t_no grep -q '^stop ' "$TMP/usb-ctl"
    # The shim ran but reported no inode: treated as a failed create.
    box_devnode() { printf '%s\n' "$*" >> "$TMP/usb-nodes"; }
    t_ok usb_reconcile "$US"
    t_eq 'char-pts rw' "$(cat "$DEVGUARD_ALLOW")"
    t_eq 0 "$(wc -l < "$DEVSTATE_USB")"
    box_devnode() { node_ok "$@"; }
    # A node that cannot be neutralised and removed (box-caused: a read-only /dev, a
    # stuck shim, the node moved, replaced or deleted) is only logged: access was
    # narrowed first, every box process is under the device policy, and the box
    # keeps running. The records go.
    t_ok usb_reconcile "$US"
    t_eq 2 "$(wc -l < "$DEVSTATE_USB")"
    mv "$US/bus/usb/devices/3-7" "$TMP/usb-unplugged"
    box_devnode() {
        printf '%s\n' "$*" >> "$TMP/usb-nodes"
        if [[ "$1" == delete ]]; then echo "devnode: /dev/$2 was moved or replaced" >&2; return 1; fi
    }
    : > "$TMP/usb-ctl"
    t_ok usb_reconcile "$US"
    t_eq 'char-pts rw' "$(cat "$DEVGUARD_ALLOW")"
    t_no grep -q '^stop ' "$TMP/usb-ctl"
    t_eq 0 "$(wc -l < "$DEVSTATE_USB")"
    box_devnode() { node_ok "$@"; }
    mv "$TMP/usb-unplugged" "$US/bus/usb/devices/3-7"
    # Widening fails: nothing recorded, the box keeps running.
    systemctl() { fail_set "$@"; }
    : > "$TMP/usb-ctl"; : > "$TMP/usb-nodes"
    t_ok usb_reconcile "$US"
    t_eq 0 "$(wc -l < "$DEVSTATE_USB")"
    t_eq '' "$(cat "$TMP/usb-nodes")"
    t_no grep -q '^stop ' "$TMP/usb-ctl"
    # Narrowing fails: the box is stopped and the record is kept (fail closed).
    systemctl() { ok_ctl "$@"; }
    t_ok usb_reconcile "$US"
    systemctl() { fail_set "$@"; }
    : > "$TMP/usb-ctl"
    : > "$WB_CFG/shared_usb"
    t_no usb_reconcile "$US"
    t_ok grep -qx 'stop waterbox-2.service' "$TMP/usb-ctl"
    t_eq 2 "$(wc -l < "$DEVSTATE_USB")"
) || fail "usb reconcile must attach, detach, and fail closed"
assert_has "$(awk '/^devguard_drop\(\)/,/^}/' "$TMP/helper.bash")" 'devallow_edit "" "$node rw"' \
    "gamepad removal uses the shared allowlist editor"
ok "usb reconcile: exact-number allows, live attach/detach, fail-closed narrowing"

devnode=$(awk '/^box_devnode\(\)/,/^}/' "$TMP/helper.bash")
[[ -n "$devnode" ]] || fail "could not extract box_devnode"
awk "/<<'DEVNODEPY'/{c=1; next} /^DEVNODEPY\$/{exit} c" <<< "$devnode" > "$TMP/devnode.py"
python3 -m py_compile "$TMP/devnode.py"
assert_eq 0 "$(grep -cE 'nsenter|subprocess|os\.exec|os\.system|popen' <<< "$devnode" || true)" \
    "the node shim never runs a program from the box"
assert_has "$devnode" 'running && approved_box' "the node shim refuses an unapproved box"
assert_has "$devnode" 'os.chroot(".")' "the node shim resolves paths inside the box root"
assert_has "$devnode" 'os.O_NOFOLLOW' "the node shim never follows a planted symlink"
for bad in '../x' '/dev/sda' 'a//b' 'bus/./x'; do
    assert_has "$(python3 -I "$TMP/devnode.py" 1 create "$bad" 188 0 1000 1000 - 2>&1 || true)" \
        "devnode: bad arguments" "the node shim rejects device name '$bad'"
done
assert_has "$(python3 -I "$TMP/devnode.py" 1 chmod ttyUSB0 188 0 1000 1000 - 2>&1 || true)" \
    "devnode: bad arguments" "the node shim rejects an unknown action"
# A delete names the inode it created; a create names none.
for args in 'delete ttyUSB0 188 0 1000 1000 -' 'delete ttyUSB0 188 0 1000 1000 12x' \
            'create ttyUSB0 188 0 1000 1000 12' 'delete ttyUSB0 188 0 1000 1000'; do
    # shellcheck disable=SC2086
    assert_has "$(python3 -I "$TMP/devnode.py" 1 $args 2>&1 || true)" \
        "devnode: bad arguments" "the node shim rejects '$args'"
done
py_dev=$(awk "/<<'DEVNODEPY'/{c=1; next} /^DEVNODEPY\$/{exit} c" <<< "$devnode")
for needle in 'st.st_ino != int(ino)' 'was moved or replaced' 'os.write(1, f"ino={st.st_ino}'; do
    assert_has "$py_dev" "$needle" "a recorded node must be the inode the shim created: $needle"
done
for needle in 'signal.SIG_DFL' 'except BaseException' 'os._exit(' 'st_dev' '/proc/self/ns/mnt'; do
    assert_has "$devnode" "$needle" "the node shim hardening: $needle"
done
for needle in 'signal.SIGPIPE' 'finally:'; do
    assert_has "$devnode" "$needle" "the node shim hardening: $needle"
done
# Own PID as leader: refused before the chroot. With the stderr reader gone the shim
# must still leave through os._exit (1, or 141 if SIGPIPE ends it) and never traceback.
sp=$( { python3 -I "$TMP/devnode.py" $$ create ttyUSB0 188 0 1000 1000 - 2>&1 >/dev/null | true
        echo "${PIPESTATUS[0]}"; } )
[[ "$sp" == 1 || "$sp" == 141 ]] || fail "the node shim must exit cleanly on a closed stderr (got $sp)"
assert_has "$(python3 -I "$TMP/devnode.py" $$ create ttyUSB0 188 0 1000 1000 - 2>&1 || true)" \
    "not in a separate mount namespace" "the node shim refuses a leader in its own mount namespace"
assert_eq 0 "$(grep -c '_usb_mapped_uid' "$TMP/helper.bash" || true)" "mapped-id helper renamed"
ok "usb node shim: host code only, chrooted, no symlink following, strict arguments"
# A box can make the shim block (a FUSE mount over /dev): the shim is bounded, so a
# hung create fails (and is narrowed back) instead of holding the reconcile lock.
assert_has "$devnode" 'timeout --signal=TERM --kill-after=2s 5s' "the node shim runs under a deadline"
(
    eval "$(sed 's/--kill-after=2s 5s /--kill-after=1s 1s /' <<< "$devnode")"
    eval "$(awk '/^devguard_paths\(\)/,/^}/' "$TMP/helper.bash")"
    DEVGUARD_DIR="$TMP/shim-run"; mkdir -p "$DEVGUARD_DIR"; wb_uid=1000 wb_env=2
    running() { :; }; approved_box() { :; }; _box_mapped_id() { echo 101000; }
    machinectl() { echo 4242; }; MACHINE_NAME=waterbox-2
    mkdir -p "$TMP/hang-bin"
    printf '#!/bin/sh\nexec sleep 30\n' > "$TMP/hang-bin/python3"; chmod +x "$TMP/hang-bin/python3"
    PATH="$TMP/hang-bin:$PATH"
    start=$SECONDS
    t_no box_devnode create ttyUSB0 188 0
    t_ok test $((SECONDS - start)) -lt 5
) || fail "a hung node shim must be killed and reported as a failure"
# Removed nodes are neutralised like devtmpfs does (owner 0:0, mode 0) through a host
# /proc/self/fd handle opened before the chroot, so a hard link the box kept to the
# inode cannot open the number once another device reuses it.
py_body=$(awk "/<<'DEVNODEPY'/{c=1; next} /^DEVNODEPY\$/{exit} c" <<< "$devnode")
before_chroot=${py_body%%os.chroot(\".\")*}
assert_has "$before_chroot" 'procfd = os.open("/proc/self/fd"' "the shim opens its procfs handle before the chroot"
assert_has "$before_chroot" 'hostdev = os.stat("/dev").st_dev' "the shim records the host /dev before setns"
for needle in 'os.O_PATH | os.O_NOFOLLOW' 'os.chmod(str(lf), 0, dir_fd=procfd)' \
              'os.chown(str(lf), 0, 0, dir_fd=procfd)' 'st_rdev' 'is the host /dev'; do
    assert_has "$py_body" "$needle" "the node shim neutralises before unlink: $needle"
done
neutral=${py_body%%os.unlink(*}
assert_has "$neutral" 'os.chmod(str(lf), 0, dir_fd=procfd)' "the inode is neutralised before it is unlinked"
# Owner first: once the inode is 0:0 (unmapped in the box) box root can no longer
# chmod its hard link, so no interleaving leaves a box-owned, re-chmoddable node.
owner_first=${neutral%%os.chmod(str(lf), 0, dir_fd=procfd)*}
assert_has "$owner_first" 'os.chown(str(lf), 0, 0, dir_fd=procfd)' "the inode is chowned to 0:0 before chmod 0"
# A shim stuck in an unkillable syscall outlives timeout. It must not hold the devices
# lock (fd 9 closed), and a second shim must fail at once on the per-box shim lock.
assert_has "$devnode" 'flock -n "$DEVNODE_LOCK" timeout' "the node shim holds its own lock, never waiting for it"
assert_has "$devnode" '9>&-' "the node shim does not inherit the devices lock"
(
    # shellcheck disable=SC1090
    source "$TMP/usbid.bash"; source "$TMP/usbnodes.bash"
    eval "$devnode"
    eval "$(awk '/^devguard_paths\(\)/,/^}/; /^devallow_edit\(\)/,/^}/; /^usb_reconcile\(\)/,/^}/' "$TMP/helper.bash")"
    DEVGUARD_DIR="$TMP/stuck-run"; mkdir -p "$DEVGUARD_DIR"; wb_uid=1000 wb_env=2
    devguard_paths
    running() { :; }; approved_box() { :; }; _box_mapped_id() { echo 101000; }
    machinectl() { echo 4242; }; MACHINE_NAME=waterbox-2; logger() { :; }
    systemctl() { printf '%s\n' "$*" >> "$TMP/stuck-ctl"; }
    mkdir -p "$TMP/stuck-bin"
    printf '#!/bin/sh\necho ran >> "%s"\n' "$TMP/stuck-ran" > "$TMP/stuck-bin/python3"; chmod +x "$TMP/stuck-bin/python3"
    PATH="$TMP/stuck-bin:$PATH"
    WB_CFG="$TMP/stuck-cfg"; mkdir -p "$WB_CFG"
    printf '%s\n' '10c4:ea60 serial=* port=3-7 name=CP2102' > "$WB_CFG/shared_usb"
    printf '%s\n' 'char-pts rw' '/dev/char/188:9 rw' > "$DEVGUARD_ALLOW"
    printf '%s\n' 'ttyUSB9 188:9 /gone 7' > "$DEVSTATE_USB"
    flock "$DEVNODE_LOCK" sleep 20 & holder=$!
    sleep 0.3
    start=$SECONDS
    t_no box_devnode delete ttyUSB9 188 9 7
    t_ok usb_reconcile "$US"                            # the delete fails: logged only
    t_ok test $((SECONDS - start)) -lt 3
    t_no test -e "$TMP/stuck-ran"                       # no shim ran
    t_eq 'char-pts rw' "$(cat "$DEVGUARD_ALLOW")"       # the stale entry was narrowed first
    t_no grep -q '^stop ' "$TMP/stuck-ctl"
    t_eq 0 "$(wc -l < "$DEVSTATE_USB")"                 # record dropped
    # A create while the shim lock is busy fails fast and is narrowed back.
    : > "$DEVSTATE_USB"; : > "$TMP/stuck-ctl"
    t_ok usb_reconcile "$US"
    kill "$holder"
    t_no test -e "$TMP/stuck-ran"
    t_eq 'char-pts rw' "$(cat "$DEVGUARD_ALLOW")"
    t_eq 0 "$(wc -l < "$DEVSTATE_USB")"
    t_no grep -q '^stop ' "$TMP/stuck-ctl"
) || fail "a stuck node shim must not block revocation: later shims fail fast"
(
    # A shim that leaves an orphan (stuck in a syscall no signal ends) behind keeps
    # whatever fds it inherited. Nothing a caller waits on for EOF may be among them:
    # its output goes through files, so the reconcile still finishes and records.
    # shellcheck disable=SC1090
    source "$TMP/usbid.bash"; source "$TMP/usbnodes.bash"
    eval "$devnode"
    eval "$(awk '/^devguard_paths\(\)/,/^}/; /^devallow_edit\(\)/,/^}/; /^usb_reconcile\(\)/,/^}/' "$TMP/helper.bash")"
    DEVGUARD_DIR="$TMP/orphan-run"; mkdir -p "$DEVGUARD_DIR"; wb_uid=1000 wb_env=2
    devguard_paths
    running() { :; }; approved_box() { :; }; _box_mapped_id() { echo 101000; }
    machinectl() { echo 4242; }; MACHINE_NAME=waterbox-2; logger() { :; }
    systemctl() { :; }
    mkdir -p "$TMP/orphan-bin"
    printf '#!/bin/sh\nsleep 30 &\necho $! >> "%s"\necho ino=42\necho "devnode: note" >&2\n' "$TMP/orphan-pids" \
        > "$TMP/orphan-bin/python3"
    chmod +x "$TMP/orphan-bin/python3"
    PATH="$TMP/orphan-bin:$PATH"
    WB_CFG="$TMP/orphan-cfg"; mkdir -p "$WB_CFG"
    printf '%s\n' '10c4:ea60 serial=* port=3-7 name=CP2102' > "$WB_CFG/shared_usb"
    printf '%s\n' 'char-pts rw' > "$DEVGUARD_ALLOW"; : > "$DEVSTATE_USB"
    start=$SECONDS
    t_ok usb_reconcile "$US" 2> "$TMP/orphan-err"
    elapsed=$((SECONDS - start))
    xargs kill < "$TMP/orphan-pids" 2>/dev/null
    t_ok test "$elapsed" -lt 5
    # The first create is recorded; its orphan keeps the shim lock, so the second
    # fails at once and is narrowed back.
    t_eq 'ttyUSB0 188:0 42' "$(cut -d' ' -f1,2,4 "$DEVSTATE_USB")"
    t_eq $'char-pts rw\n/dev/char/188:0 rw' "$(cat "$DEVGUARD_ALLOW")"
    t_ok grep -q 'devnode: note' "$TMP/orphan-err"     # the shim's messages still reach stderr
    t_eq 0 "$(ls "$DEVGUARD_DIR" | grep -c devnode-out || true)"   # output files removed
) || fail "an orphaned node shim must not hold the reconcile on an output pipe"
ok "usb node shim: bounded run time, removed inodes neutralised, host /dev refused, stuck shims isolated"

(
    eval "$(awk '/^devguard_paths\(\)/,/^}/; /^devices_reconcile\(\)/,/^}/' "$TMP/helper.bash")"
    DEVGUARD_DIR="$TMP/usb-run"; mkdir -p "$DEVGUARD_DIR"; wb_uid=1000 wb_env=2
    devguard_recheck() { echo pads >> "$TMP/usb-rec"; }
    usb_reconcile() { echo usb >> "$TMP/usb-rec"; }
    : > "$TMP/usb-rec"; t_ok devices_reconcile; t_eq '' "$(cat "$TMP/usb-rec")"   # no watcher state
    : > "$DEVGUARD_DIR/devallow-1000-2"
    t_ok devices_reconcile; t_eq usb "$(cat "$TMP/usb-rec")"
    : > "$DEVGUARD_DIR/pads-1000-2"; : > "$TMP/usb-rec"
    t_ok devices_reconcile; t_eq $'pads\nusb' "$(cat "$TMP/usb-rec")"
    usb_reconcile() { return 1; }
    t_no devices_reconcile
    t_ok test -e "$DEVGUARD_DIR/devices-1000-2.lock"
    # A lock that is never released fails the reconcile instead of hanging it.
    eval "$(awk '/^devices_reconcile\(\)/,/^}/' "$TMP/helper.bash" | sed 's/flock -w 30 9/flock -w 1 9/')"
    usb_reconcile() { echo usb >> "$TMP/usb-rec"; }
    flock "$DEVGUARD_DIR/devices-1000-2.lock" sleep 20 & holder=$!
    sleep 0.3; : > "$TMP/usb-rec"
    t_no devices_reconcile
    kill "$holder"
    t_eq '' "$(cat "$TMP/usb-rec")"
) || fail "devices_reconcile: pads first, then usb, under the per-box lock"
assert_has "$(awk '/^devices_reconcile\(\)/,/^}/' "$TMP/helper.bash")" 'flock -w 30 9 || exit 1' \
    "a reconcile waits for the lock only so long"
(
    # Without the recorded list there is nothing safe to apply (DeviceAllow= plus one
    # entry would drop tun/pts/fuse): refuse without touching the unit.
    eval "$(awk '/^devallow_edit\(\)/,/^}/' "$TMP/helper.bash")"
    DEVGUARD_ALLOW="$TMP/no-such-allow" MACHINE_NAME=waterbox-2
    systemctl() { echo called >> "$TMP/noallow-ctl"; }
    t_no devallow_edit "/dev/char/188:0 rw"
    t_no devallow_edit "" "/dev/char/188:0 rw"
    t_no test -e "$TMP/noallow-ctl"
) || fail "devallow_edit must refuse when the recorded list is missing"
assert_has "$(awk '/^devguard_clear\(\)/,/^}/' "$TMP/helper.bash")" 'flock -w 30 9' "state is cleared under the lock"
assert_eq 0 "$(grep -c -- '--subsystem-match' <<< "$guard" || true)" "the watcher sees every subsystem"
# The loop runs in the guard's main process, so a failed reconcile ends the guard at
# once (systemd restarts it) instead of waiting for udevadm's next write.
assert_has "$guard" 'done < <(udevadm monitor --udev --property)' "the watcher loop is the guard's main process"
assert_eq 0 "$(grep -c '| while' <<< "$guard" || true)" "the watcher loop is not a pipeline subshell"
# A stale state from a box that died without power_off must not reach a new boot,
# the state is written under the lock, and the lock file itself is never removed.
for fn in boot_full boot_min; do
    body=$(awk "/^$fn\\(\\)/,/^}/" "$TMP/helper.bash")
    pre=${body%%systemd-run --unit=\"\$MACHINE_NAME\"*}
    [[ "$pre" != "$body" ]] || fail "$fn: no box systemd-run found"
    assert_has "$pre" 'devguard_clear' "$fn clears stale device state before the box starts"
done
assert_has "$(awk '/^devguard_start\(\)/,/^}/' "$TMP/helper.bash")" 'flock -w 30 9' "the boot writes device state under the lock"
assert_eq 0 "$(awk '/^devguard_clear\(\)/,/^}/' "$TMP/helper.bash" | grep 'rm ' | grep -c 'DEVGUARD_LOCK' || true)" \
    "the lock file is never deleted"
assert_has "$(awk '/^boot_min\(\)/,/^}/' "$TMP/helper.bash")" 'devguard_start' \
    "unattended boots start the watcher too"
assert_has "$(awk '/^devguard_start\(\)/,/^}/' "$TMP/helper.bash")" ': > "$DEVSTATE_USB"' \
    "each boot starts with an empty usb record"
assert_has "$(awk '/^devguard_clear\(\)/,/^}/' "$TMP/helper.bash")" '"$DEVSTATE_USB"' "stop removes the usb record"
sync_verb=$(awk '/^    usb-sync\)/,/^        ;;$/' "$TMP/helper.bash")
assert_has "$sync_verb" 'approved_box' "usb-sync refuses an unapproved box"
assert_has "$sync_verb" 'devices_reconcile || exit 1' "usb-sync reconciles under the lock"
users_verb=$(awk '/^    usb-users\)/,/^        ;;$/' "$TMP/helper.bash")
assert_has "$users_verb" '_usb_valid_rule "$rule"' "usb-users validates its rule"
# In-use checks run no box code: nsenter --all does not join the box's device cgroup
# or seccomp, so a replaced /bin/sh could open what the box itself cannot.
share_users_verb=$(awk '/^    share-users\)/,/^        ;;$/' "$TMP/helper.bash")
assert_has "$users_verb" 'box_proc_users dev' "usb-users checks from the host"
assert_has "$share_users_verb" 'box_proc_users path' "share-users checks from the host"
assert_eq 0 "$(grep -c nsenter <<< "$users_verb$share_users_verb" || true)" "in-use checks never enter the box"
# Box code the helper starts runs under the box's device policy: each nsenter of the
# box is started through in_box_cgroup, which moves only the child into a leaf
# cgroup of the box unit and runs nothing when that fails.
assert_eq 0 "$(grep -B1 -E '^[[:space:]]*nsenter ' "$TMP/helper.bash" | grep -E '^[[:space:]]*(timeout|in_box_cgroup)' | grep -vc in_box_cgroup || true)" \
    "every helper nsenter joins the box's cgroup"
assert_eq 2 "$(grep -cE '^[[:space:]]*in_box_cgroup timeout ' "$TMP/helper.bash")" "both box entries use in_box_cgroup"
(
    eval "$(awk '/^in_box_cgroup\(\)/,/^}/' "$TMP/helper.bash" | sed "s|/sys/fs/cgroup|$TMP/cg|")"
    MACHINE_NAME=waterbox-2
    systemctl() { echo /waterbox.slice/waterbox-2.service; }
    mkdir -p "$TMP/cg/waterbox.slice/waterbox-2.service"
    child=$(in_box_cgroup sh -c 'echo $$')
    t_eq "$child" "$(cat "$TMP/cg/waterbox.slice/waterbox-2.service/helper/cgroup.procs")"
    t_ok test "$child" != "$BASHPID"
    rm -rf "$TMP/cg/waterbox.slice/waterbox-2.service/helper"
    mkdir -p "$TMP/cg/waterbox.slice/waterbox-2.service/helper/cgroup.procs"
    t_no in_box_cgroup touch "$TMP/cg-ran" 2>/dev/null   # cannot join: runs nothing
    t_no test -e "$TMP/cg-ran"
    systemctl() { :; }
    t_no in_box_cgroup touch "$TMP/cg-ran" 2>/dev/null   # unknown cgroup: runs nothing
    t_no test -e "$TMP/cg-ran"
) || fail "box code the helper runs must join the box's cgroup first"
ok "box code the helper runs is under the box's device policy"
procusers=$(awk '/^box_proc_users\(\)/,/^}/' "$TMP/helper.bash")
assert_has "$procusers" 'cgroup.procs' "in-use checks list the box unit's cgroup"
assert_has "$procusers" 'timeout --signal=TERM --kill-after=' "in-use checks are bounded"
awk "/<<'USERSPY'/{c=1; next} /^USERSPY\$/{exit} c" <<< "$procusers" > "$TMP/users.py"
python3 -m py_compile "$TMP/users.py"
(
    # Fake cgroup tree (the payload in a child cgroup) and /proc: pid 501 holds the
    # "device" (/dev/null stands in), 502 works inside the share, 503 is elsewhere.
    C="$TMP/fake-cg"; P="$TMP/fake-proc"
    mkdir -p "$C/payload/system.slice" "$P"
    printf '501\n' > "$C/cgroup.procs"; printf '502\n503\n' > "$C/payload/system.slice/cgroup.procs"
    for p in 501 502 503; do
        mkdir -p "$P/$p/fd"; printf 'Name:\tx\nNSpid:\t%s\t%s\n' "$p" "$((p - 400))" > "$P/$p/status"
        ln -s /home/u "$P/$p/cwd"; ln -s / "$P/$p/root"
    done
    printf 'esptool\n' > "$P/501/comm"; printf 'bash\n' > "$P/502/comm"; printf 'x\033]y\n' > "$P/503/comm"
    ln -s /dev/null "$P/501/fd/3"; ln -s "$TMP" "$P/503/fd/4"
    ln -sfn /home/u/workspace/proj/src "$P/502/cwd"; ln -s /home/u/workspace/project "$P/503/fd/5"
    null=$(stat -L -c '%t:%T' /dev/null); null="$((16#${null%:*})):$((16#${null#*:}))"
    t_eq '101 esptool' "$(python3 -I "$TMP/users.py" "$C" "$P" dev "$null")"
    t_eq '' "$(python3 -I "$TMP/users.py" "$C" "$P" dev 189:105)"
    t_eq '102 bash' "$(python3 -I "$TMP/users.py" "$C" "$P" path /home/u/workspace/proj)"
    t_no python3 -I "$TMP/users.py" "$TMP/no-cgroup" "$P" dev 1:3
    t_no python3 -I "$TMP/users.py" "$C" "$P" path relative
) || fail "in-use checks: host-side pid/fd matching over the box's cgroup"
cli_usb=$(awk '/^_print_usb_in_use\(\)/,/^}/' "$WB"); cli_share=$(awk '/^_print_share_in_use\(\)/,/^}/' "$WB")
assert_has "$cli_usb" 'Could not check whether the device is in use' "a failed usb in-use check is reported"
assert_has "$cli_share" 'Could not check whether the folder is in use' "a failed share in-use check is reported"
ok "usb watcher: every boot, every event, one locked reconcile; usb-sync and usb-users"

awk '/^# --- USB device shares \(CLI\)/ { c=1 } c && /^# --- end usb cli/ { exit } c { print }' "$WB" > "$TMP/usbcli.bash"
[[ -s "$TMP/usbcli.bash" ]] || fail "could not extract the usb CLI block"
(
    # shellcheck disable=SC1090
    source "$TMP/usbid.bash"; source "$TMP/usbcli.bash"
    WB_SYSFS="$US"
    t_eq 'CP2102_USB_to_UART_Bridge_Controller' "$(_usb_sanitize 'CP2102 USB to UART Bridge Controller')"
    t_ok _usb_serial_generic "$US/bus/usb/devices/3-7" "$US"      # 0001
    t_ok _usb_serial_generic "$US/bus/usb/devices/3-3" "$US"      # no serial
    usb_fake_dev 3-9 1234 5678 A9K2Q7 00 Pad
    t_no _usb_serial_generic "$US/bus/usb/devices/3-9" "$US"
    usb_fake_dev 3-10 1234 5678 A9K2Q7 00 Pad                     # same serial on a clone
    t_ok _usb_serial_generic "$US/bus/usb/devices/3-9" "$US"
    rm "$US/bus/usb/devices/3-10"
    t_eq '10c4:ea60 serial=0001 port=3-7 name=CP2102_USB_to_UART_Bridge_Controller' \
        "$(_usb_rule_for "$US/bus/usb/devices/3-7" 1)"
    t_eq '10c4:ea60 serial=0001 port=* name=CP2102_USB_to_UART_Bridge_Controller' \
        "$(_usb_rule_for "$US/bus/usb/devices/3-7" 0)"
    printf 'bad serial\n' > "$US/devices/pci0/usb3/3-9/serial"   # unstorable: pin the port
    t_eq '1234:5678 serial=* port=3-9 name=Pad' "$(_usb_rule_for "$US/bus/usb/devices/3-9" 0)"
    t_eq '10c4:ea60:0001:3-7' "$(_usb_rule_id '10c4:ea60 serial=0001 port=3-7 name=x')"
    mkdir -p "$US/devices/pci0/usb3/3-9/3-9:1.0" "$US/devices/pci0/usb3/3-9/3-9:1.1"
    echo 03 > "$US/devices/pci0/usb3/3-9/3-9:1.0/bInterfaceClass"
    echo fe > "$US/devices/pci0/usb3/3-9/3-9:1.1/bInterfaceClass"
    echo 01 > "$US/devices/pci0/usb3/3-9/3-9:1.1/bInterfaceSubClass"
    t_eq $'HID (keyboard, mouse or security key)\nfirmware update (DFU)' "$(_usb_risky "$US/bus/usb/devices/3-9")"
    t_eq '' "$(_usb_risky "$US/bus/usb/devices/3-7")"           # vendor-specific only
    USB_SHARE_LIST="$TMP/usb-list"
    printf '%s\n' '10c4:ea60 serial=0001 port=3-7 name=x' > "$USB_SHARE_LIST"
    t_eq '10c4:ea60 serial=0001 port=3-7 name=x' "$(_usb_find_rule 10c4:ea60:0001:3-7)"
    t_no _usb_find_rule '10c4:ea60:0001:*'
    t_ok _usb_connected '10c4:ea60 serial=0001 port=3-7 name=x'
    t_no _usb_connected '10c4:ea60 serial=0001 port=3-9 name=x'
) || fail "usb CLI: rule building, generic serials, risky interfaces, lookup"
ok "usb CLI: rules built from sysfs, generic serials pinned, risky interfaces flagged"

# Tab completion covers every command, subcommand and option, including options
# placed before the command, --env values, and the gaming/device flags.
if command -v zsh >/dev/null 2>&1; then
    mkdir -p "$TMP/comp-bin" "$TMP/comp-home/.waterbox"
    printf '%s\n' '#!/bin/sh' 'case "$*" in "_sessions --env gaming") echo game-sess ;; _sessions) echo agent-sess; echo game-sess ;; esac' \
        > "$TMP/comp-bin/waterbox"
    chmod +x "$TMP/comp-bin/waterbox"
    printf '0 main\n3 gaming\n' > "$TMP/comp-home/.waterbox/envs.list"
    cat > "$TMP/comp-test.zsh" <<'ZT'
compdef() { :; }; zstyle() { :; }
source "$1"
typeset -ga OUT
compadd() {
    local arr=0
    while (( $# )); do
        case "$1" in
            -a) arr=1; shift ;;
            --) shift; OUT+=("$@"); return ;;
            -*) shift; [[ "$1" != -* ]] && (( ! arr )) && shift ;;
            *) if (( arr )); then OUT+=("${(@P)1}"); else OUT+=("$1"); fi; shift ;;
        esac
    done
}
_describe() { OUT+=("${(@P)4}"); }
_files() { OUT+=("<files>"); }
_message() { OUT+=("<message>"); }
_waterbox_time() { OUT+=("<time>"); }
check() {   # check "<expected word>" [absent=1] -- words…   (last word is the one being completed)
    local want="$1" absent="$2"; shift 3
    words=("$@"); CURRENT=$#; PREFIX="${words[CURRENT]}"; OUT=()
    _waterbox
    if (( absent )); then (( ${OUT[(Ie)$want]} == 0 )) || { print -r -- "unexpected '$want' for: $*"; exit 1; }
    else (( ${OUT[(Ie)$want]} )) || { print -r -- "missing '$want' for: $* -> ${OUT[*]}"; exit 1; }; fi
}
check env 0 -- waterbox ''
check --env 0 -- waterbox -
check --game 0 -- waterbox start -
check --audio 0 -- waterbox start -
check --gamepad 0 -- waterbox restart -
check --game 0 -- waterbox --env gaming restart -
check --env 0 -- waterbox stop -
check --env 0 -- waterbox status -
check --env 0 -- waterbox reset -
check --env 0 -- waterbox share -
check --env 0 -- waterbox schedule-command -
check --env 0 -- waterbox wake-claude -
check --game 1 -- waterbox stop -
check --game 1 -- waterbox env -
check gaming 0 -- waterbox --env ''
check gaming 0 -- waterbox stop --env ''
check gaming 0 -- waterbox env rename ''
check gaming 0 -- waterbox env delete ''
check create 0 -- waterbox env ''
check start 0 -- waterbox --env gaming ''
check game-sess 0 -- waterbox --env gaming start ''
check agent-sess 1 -- waterbox --env gaming start ''
check agent-sess 0 -- waterbox start ''
check add 0 -- waterbox --env gaming share ''
check '<files>' 0 -- waterbox share --env gaming add ''
check on 0 -- waterbox autostart --env gaming ''
check '<time>' 0 -- waterbox --env gaming schedule-command game-sess ''
check once 0 -- waterbox schedule-command --env gaming game-sess 12:00 cmd ''
check --game 0 -- waterbox env create play -
check --game 1 -- waterbox env rename -
ZT
    HOME="$TMP/comp-home" PATH="$TMP/comp-bin:$PATH" zsh -f "$TMP/comp-test.zsh" "$TMP/completion.zsh" \
        || fail "zsh completion misses a command, subcommand or option"
    ok "zsh completion covers commands, options anywhere, --env values and gaming flags"
else
    skip_test "zsh completion behaviour (zsh unavailable)"
fi

# The host-kernel placeholder: provides only NTSYNC-MODULE, ships nothing, never
# conflicts with or replaces a real kernel, and a failure cannot break bootstrap.
(
    eval "$(awk '/^HOST_KERNEL_PKGBUILD=\(/,/^\)/' "$WB")"
    printf '%s\n' "${HOST_KERNEL_PKGBUILD[@]}" > "$TMP/PKGBUILD"
    bash -n "$TMP/PKGBUILD"
    source "$TMP/PKGBUILD"
    [[ "$pkgname" == waterbox-uses-host-kernel && "${arch[*]}" == any ]]
    [[ "${provides[*]}" == NTSYNC-MODULE ]]
    [[ -z "${depends[*]:-}${conflicts[*]:-}${replaces[*]:-}${install:-}${source[*]:-}" ]]
    [[ "$(declare -f package | tr -d ' \n')" == 'package(){:}' ]]
) || fail "host-kernel placeholder must provide only NTSYNC-MODULE and ship nothing"
boot_body=$(awk '/^bootstrap_sandbox\(\)/,/^}/' "$WB")
assert_has "$boot_body" 'bash "${HOST_KERNEL_PKGBUILD[@]}" \' "bootstrap installs the host-kernel placeholder"
assert_has "$boot_body" "|| log_warn \"Could not install the host-kernel placeholder" "placeholder failure is not fatal"
assert_has "$boot_body" 'makepkg -si --noconfirm' "placeholder is installed explicitly (survives orphan cleanup)"
ok "host-kernel placeholder lets wine install without a kernel package, harmlessly"

# New boxes enable exactly [multilib] (never [multilib-testing]); an image without
# the stanza gets one appended; running it twice changes nothing.
(
    eval "$(awk '/^_enable_multilib\(\)/,/^}/' "$WB")"
    _guard_jail_path() { :; }
    sudo() { "$@"; }
    conf="$TMP/pacman.conf"
    printf '%s\n' '[core]' 'Include = /etc/pacman.d/mirrorlist' '' \
        '#[multilib-testing]' '#Include = /etc/pacman.d/mirrorlist' '' \
        '#[multilib]' '#Include = /etc/pacman.d/mirrorlist' > "$conf"
    _enable_multilib "$conf"; _enable_multilib "$conf"
    grep -qx '\[multilib\]' "$conf"
    [[ "$(grep -A1 -x '\[multilib\]' "$conf" | tail -n1)" == 'Include = /etc/pacman.d/mirrorlist' ]]
    grep -qx '#\[multilib-testing\]' "$conf"
    [[ "$(grep -c '^Include' "$conf")" == 2 ]]
    printf '%s\n' '[core]' 'Include = /etc/pacman.d/mirrorlist' > "$conf"
    _enable_multilib "$conf"; _enable_multilib "$conf"
    [[ "$(grep -cx '\[multilib\]' "$conf")" == 1 ]]
) || fail "bootstrap must enable exactly the [multilib] repository"
assert_has "$(awk '/^bootstrap_sandbox\(\)/,/^}/' "$WB")" '_enable_multilib "$JAIL_ROOT/etc/pacman.conf"' \
    "bootstrap enables multilib before the first package sync"
ok "new boxes come with the official multilib repository enabled"

# GPU-matched Vulkan drivers: the host's Mesa vendors are detected (NVIDIA left to
# the user), and the box-local "lib32-vulkan-driver" package makes pacman pick the
# right 32-bit driver instead of the alphabetically first (NVIDIA) provider.
(
    eval "$(awk '/^_host_mesa_vulkan\(\)/,/^}/' "$WB")"
    S="$TMP/gpu-sys"
    for c in card0:0x8086 card1:0x10de card0-eDP-1:0x8086 card2:0x1002; do
        mkdir -p "$S/class/drm/${c%%:*}/device"; echo "${c#*:}" > "$S/class/drm/${c%%:*}/device/vendor"
    done
    [[ "$(_host_mesa_vulkan "$S" | paste -sd' ')" == "vulkan-intel vulkan-radeon" ]]
    rm -rf "$S/class/drm/card0" "$S/class/drm/card0-eDP-1" "$S/class/drm/card2"
    [[ -z "$(_host_mesa_vulkan "$S")" ]]                     # NVIDIA only: nothing chosen
) || fail "host GPU detection must pick Mesa Vulkan drivers only"
boot_body=$(awk '/^bootstrap_sandbox\(\)/,/^}/' "$WB")
assert_has "$boot_body" '"${PKGS[@]}" "${gpu_pkgs[@]}"' "bootstrap installs the host GPU's Vulkan driver"
assert_has "$boot_body" 'bash -c "$LIB32_VULKAN_REPO_SCRIPT" bash "${gpu_pkgs[@]/#/lib32-}"' \
    "bootstrap registers the matching 32-bit driver as pacman's choice"
assert_has "$boot_body" '|| log_warn "Could not set the default 32-bit Vulkan driver' "that step is not fatal"
if command -v makepkg >/dev/null && command -v repo-add >/dev/null && command -v fakeroot >/dev/null \
   && command -v pacman >/dev/null; then
    (
        T="$TMP/prov"; mkdir -p "$T/fake" "$T/root" "$T/db" "$T/cache" "$T/shim"; cd "$T"
        mk() {
            mkdir -p "b/$1"
            printf '%s\n' "pkgname=$1" pkgver=1 pkgrel=1 'arch=(any)' 'license=(0BSD)' "$2" 'package() { :; }' > "b/$1/PKGBUILD"
            (cd "b/$1" && makepkg --nodeps --noconfirm >/dev/null 2>&1) && mv "b/$1"/*.pkg.tar.* fake/
        }
        mk aaa-nvidia 'provides=(lib32-vulkan-driver)'
        mk lib32-vulkan-intel 'provides=(lib32-vulkan-driver)'
        mk steamlike 'depends=(lib32-vulkan-driver)'
        repo-add -q fake/fake.db.tar.gz fake/*.pkg.tar.* 2>/dev/null
        printf '[options]\nArchitecture = auto\nSigLevel = Never\n[fake]\nServer = file://%s/fake\n' "$T" > pacman.conf
        P() { fakeroot pacman --root "$T/root" --dbpath "$T/db" --config "$T/pacman.conf" --cachedir "$T/cache" "$@"; }
        P -Sy >/dev/null 2>&1
        [[ "$(P -Sp --print-format %n --noconfirm steamlike 2>/dev/null | head -n1)" == aaa-nvidia ]]   # the problem
        printf '#!/bin/sh\nexec "$@"\n' > shim/sudo
        printf '#!/bin/sh\n[ "$1" = -Sy ] || exec %s "$@"\n' "$(command -v pacman)" > shim/pacman
        chmod +x shim/*
        eval "$(awk "/^LIB32_VULKAN_REPO_SCRIPT='/,/^'\$/" "$WB")"
        script=${LIB32_VULKAN_REPO_SCRIPT//\/var\/lib\/waterbox\/repo/$T\/wbrepo}
        script=${script//\/etc\/pacman.conf/$T\/pacman.conf}
        PATH="$T/shim:$PATH" bash -c "$script" bash lib32-vulkan-intel >/dev/null 2>&1
        P -Sy >/dev/null 2>&1
        picked=$(P -Sp --print-format %n --noconfirm steamlike 2>/dev/null | paste -sd' ')
        [[ " $picked " == *" lib32-vulkan-intel "* && " $picked " != *" aaa-nvidia "* ]] \
            || { echo "picked: $picked"; exit 1; }
        [[ "$(grep -c '^\[waterbox\]' pacman.conf)" == 1 ]]
    ) || fail "pacman must pick the host GPU's 32-bit Vulkan driver through the box-local repo"
    ok "new boxes get the host GPU's Vulkan driver, and pacman picks its 32-bit driver on demand"
else
    skip_test "pacman provider choice (makepkg/repo-add/fakeroot unavailable)"
fi

# Gaming environments: Wine with a ready prefix at build time (virtual desktop,
# DXVK, no Mono/Gecko prompts), --game on every cold boot, harmless when it fails.
boot_body=$(awk '/^bootstrap_sandbox\(\)/,/^}/' "$WB")
assert_has "$boot_body" 'if _env_is_game "$WB_ENV"; then' "only gaming environments get Wine at build time"
assert_has "$(grep -m1 '^WINE_GAMING_PKGS=' "$WB")" '(wine-staging winetricks)' "gaming environments use wine-staging"
assert_has "$boot_body" 'bash -c "$WINE_PREFIX_SCRIPT" bash "$WINE_DESKTOP_SIZE"' "the gaming prefix is prepared as the guest user"
[[ "$(grep -n 'Installing the host-kernel placeholder' <<< "$boot_body" | cut -d: -f1)" -lt \
   "$(grep -n 'installing Wine and preparing its prefix' <<< "$boot_body" | cut -d: -f1)" ]] \
    || fail "the NTSYNC placeholder must be installed before Wine"
wine_script=$(awk "/^WINE_PREFIX_SCRIPT='/,/^'\$/" "$WB")
for needle in 'WINEDLLOVERRIDES="mscoree=;mshtml="' 'HKCU\\Software\\Wine\\Explorer" /v Desktop /d Default' \
        'Explorer\\Desktops" /v Default /d "$1"' 'winetricks -q dxvk'; do
    assert_has "$wine_script" "$needle" "gaming prefix: $needle"
done
(
    eval "$(awk "/^WINE_PREFIX_SCRIPT='/,/^'\$/" "$WB")"
    mkdir -p "$TMP/wine-bin"; : > "$TMP/wine.calls"
    for t in wine wineboot winetricks wineserver; do
        printf '#!/bin/sh\nprintf "%%s|" "%s" "$@" >> %s; echo >> %s\n' "$t" "$TMP/wine.calls" "$TMP/wine.calls" > "$TMP/wine-bin/$t"
        chmod +x "$TMP/wine-bin/$t"
    done
    HOME="$TMP/wine-home" PATH="$TMP/wine-bin:$PATH" bash -c "$WINE_PREFIX_SCRIPT" bash 1600x900
    grep -qxF 'wine|reg|add|HKCU\Software\Wine\Explorer|/v|Desktop|/d|Default|/f|' "$TMP/wine.calls"
    grep -qxF 'wine|reg|add|HKCU\Software\Wine\Explorer\Desktops|/v|Default|/d|1600x900|/f|' "$TMP/wine.calls"
    grep -qxF 'winetricks|-q|dxvk|' "$TMP/wine.calls"
) || fail "the gaming prefix must turn on Wine's virtual desktop and DXVK"
up_body=$(awk '/^_env_up\(\)/,/^}/' "$WB")
assert_has "$up_body" 'WATERBOX_AUDIO=1; WATERBOX_GAMEPAD=1' "gaming environments boot with audio and controllers"
assert_has "$up_body" '[ "${CLI_NO_GUI:-0}" = 1 ] || WATERBOX_GUI=1' "an explicit --no-gui still wins"
assert_has "$up_body" 'its programs can see your other X11 windows' "an X11-only host gets the X11 warning"
ok "gaming environments come with Wine ready and boot with --game"

printf '# %d checks passed, %d skipped\n' "$pass" "$skip"
printf '1..%d\n' "$count"
