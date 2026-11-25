#!/usr/bin/env bash
# Tests the `dev` tmux layout (.zsh-tools), the Ctrl-a v toggle (.tmux.conf), the
# Ctrl-a a agent swap (bin/dev-agent) and the installer's tmux reload on a private
# tmux server: own HOME and TMUX_TMPDIR, stubbed nvim/claude/opencode.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
# shellcheck source=test/assert.sh
source "$ROOT/test/assert.sh"

# The invoking user's own tool directories (what install.sh put there, e.g. dev-agent)
# must not leak into the test: it stubs everything it needs from $TMP/bin.
clean_path=""
while IFS= read -r dir; do
  case "$dir" in "$HOME/.local/bin"|"$HOME/.opencode/bin") ;; *) clean_path="${clean_path:+$clean_path:}$dir" ;; esac
done < <(printf '%s\n' "$PATH" | tr ':' '\n')
PATH="$clean_path"
export HOME="$TMP/home" TMUX_TMPDIR="$TMP/sock" SHELL=/bin/sh
unset TMUX
mkdir -p "$HOME" "$TMUX_TMPDIR" "$TMP/bin" "$TMP/repo"
ln -s "$ROOT/.tmux.conf" "$HOME/.tmux.conf"
# tmux starts the panes' shell as a login shell; Debian's /etc/profile resets PATH
# and would hide the stubs.
# shellcheck disable=SC2016 # $PATH must expand in the login shell, not here
printf 'PATH="%s/bin:$PATH"\nexport PATH\n' "$TMP" > "$HOME/.profile"
mkdir -p "$HOME/.local/bin" && ln -s "$ROOT/bin/dev-agent" "$HOME/.local/bin/dev-agent"
# dev types `nvim` and `claude --ide` into the panes; keep them inert. The agents
# log each start as one line to $TMP/started.
printf '#!/bin/sh\nexec sleep 600\n' > "$TMP/bin/nvim"
for agent in claude opencode; do
  # shellcheck disable=SC2016 # ${*:+ $*} is for the stub, not for this shell
  printf '#!/bin/sh\necho "%s${*:+ $*}" >> "%s/started"\nexec sleep 600\n' "$agent" "$TMP" > "$TMP/bin/$agent"
done
chmod +x "$TMP/bin/nvim" "$TMP/bin/claude" "$TMP/bin/opencode"
export PATH="$TMP/bin:$PATH"
trap 'tmux kill-server 2>/dev/null; rm -rf "$TMP"' EXIT

# kill-server returns before the server is gone; a new-session right after it can
# connect to the dying server ("server exited unexpectedly").
stop_server() {
  local i
  tmux kill-server 2>/dev/null
  for i in $(seq 100); do tmux has-session 2>/dev/null || return 0; sleep 0.05; done
}

run_dev() { # run_dev <cols> <lines> [dev args...] -> session name "repo"
  stop_server
  : > "$TMP/started"
  zsh -c 'source "$1"; shift; COLUMNS=$1 LINES=$2; shift 2; dev "$@"' _ \
    "$ROOT/.zsh-tools" "$@" "$TMP/repo" >/dev/null 2>&1
}
# dev again on the session that is already running; output is passed through
dev_again() { zsh -c 'source "$1"; shift; dev "$@"' _ "$ROOT/.zsh-tools" "$@" "$TMP/repo"; }

# "<left> <top> <width> <height>" of a pane in the edit window (0 = nvim, 1 = claude)
pane() { tmux list-panes -t '=repo:edit' -F '#{pane_left} #{pane_top} #{pane_width} #{pane_height}' | sed -n "$(($1 + 1))p"; }
# shellcheck disable=SC2046 # word-splitting the four numbers per pane is the point
side_by_side() { set -- $(pane 0) $(pane 1); [ $# -eq 8 ] && [ "$1" -eq 0 ] && [ "$5" -gt "$1" ] && [ "$6" -eq "$2" ]; }
# shellcheck disable=SC2046
stacked()      { set -- $(pane 0) $(pane 1); [ $# -eq 8 ] && [ "$2" -eq 0 ] && [ "$6" -gt "$2" ] && [ "$5" -eq "$1" ]; }
width_pct()  { local w ww; w=$(pane 0 | cut -d' ' -f3); ww=$(tmux display -p -t '=repo:edit' '#{window_width}'); echo $(( w * 100 / ww )); }
height_pct() { local h wh; h=$(pane 0 | cut -d' ' -f4); wh=$(tmux display -p -t '=repo:edit' '#{window_height}'); echo $(( h * 100 / wh )); }
# send-keys bypasses key bindings, so run the command bound to `prefix <key>` instead
press_prefix() {
  tmux list-keys -T prefix | sed -n "s/^bind-key  *-T prefix $1  *//p" > "$TMP/binding"
  [ -s "$TMP/binding" ] && tmux source-file "$TMP/binding"
}
press_prefix_v() { press_prefix v; }
# tmux up to 3.2 (Rocky 9: 3.2a) ignores new-session -x/-y without a client terminal:
# the window stays 80x23, where 60% of the height is 13 rows + border + 9 = 56%.
# Newer tmux honours the size and is checked against the real 60%.
height_goal() {
  local v major minor
  v="$(tmux -V | grep -oE '[0-9]+\.[0-9]+' | head -1)"; major="${v%%.*}"; minor="${v#*.}"
  if [ "$major" -lt 3 ] || { [ "$major" -eq 3 ] && [ "$minor" -le 2 ]; }; then echo 56; else echo 60; fi
}
near() { [ "$1" -ge $(($2 - 2)) ] && [ "$1" -le $(($2 + 2)) ] || { printf '     %s is not ~%s\n' "$1" "$2"; return 1; }; }

toggle()   { "$ROOT/bin/dev-agent" toggle "${1:-=repo}"; }
# pane id of the n-th pane in the edit window (0 = nvim, 1 = agent)
pane_id()  { tmux list-panes -t '=repo:edit' -F '#{pane_id}' | sed -n "$(($1 + 1))p"; }
agent_of() { tmux display -p -t "$1" '#{@agent}'; }
eq_agent() { eq "$(agent_of "$(pane_id "$1")")" "$2"; }
parked()   { tmux list-windows -t '=repo' -F '#{@parked} #{window_name}' | sed -n 's/^1 //p'; }
windows()  { tmux list-windows -t '=repo' | wc -l | tr -d ' '; }
started()  { grep -qxF -- "$1" "$TMP/started"; }
eventually() { # retries a check for up to 5 s; only the last try reports
  local i
  for i in $(seq 49); do "$@" >/dev/null 2>&1 && return 0; sleep 0.1; done
  "$@"
}
# a session as `dev` built it before the agent pane was marked
old_session() {
  tmux new-session -d -s repo -n edit -x 240 -y 60 -c "$TMP/repo"
  tmux split-window -t '=repo:edit' -c "$TMP/repo"
  tmux select-layout -t '=repo:edit' main-vertical
  tmux new-window -d -t '=repo:' -n shell -c "$TMP/repo"
}

run_dev 240 60
check "a wide terminal puts nvim and claude side by side" side_by_side
check "nvim gets ~55% of the width"                      near "$(width_pct)" 55
check "the shell window still exists"                    tmux has-session -t '=repo:shell'

run_dev 100 80
check "a portrait terminal stacks nvim above claude" stacked
check "nvim gets ~60% of the height"                 near "$(height_pct)" "$(height_goal)"

run_dev 240 60 -v
check "dev -v stacks even on a wide terminal" stacked
run_dev 100 80 -h
check "dev -h goes side by side even in portrait" side_by_side

run_dev 240 60
check "Ctrl-a v is bound"                       press_prefix_v
check "Ctrl-a v flips side by side to stacked" stacked
check "nvim keeps ~60% after flipping"         near "$(height_pct)" "$(height_goal)"
press_prefix_v
check "Ctrl-a v flips back"                    side_by_side
check "nvim is back at ~55% of the width"      near "$(width_pct)" 55

# --- Ctrl-a a swaps the agent next to nvim; the other one keeps running parked
run_dev 240 60
claude_pane="$(pane_id 1)"
check "Ctrl-a a runs dev-agent"                        has "$(tmux list-keys -T prefix)" "dev-agent toggle"
toggle
opencode_pane="$(pane_id 1)"
check "the first toggle puts opencode next to nvim"    eq "$(agent_of "$opencode_pane")" opencode
check "it typed opencode into the new pane"            eventually started "opencode"
check "the new pane starts in the session directory"   has "$(tmux display -p -t "$opencode_pane" '#{pane_current_path}')" /repo
check "claude is parked in a window named claude"      eq "$(parked)" claude
check "the claude pane was moved, not restarted"       eq "$(tmux display -p -t "$claude_pane" '#{window_name}')" claude
check "nvim keeps ~55% of the width"                   near "$(width_pct)" 55
check "the edit window is selected"                    eq "$(tmux display -p -t '=repo:' '#{window_name}')" edit
check "focus is on the agent pane"                     eq "$(tmux display -p -t '=repo:edit' '#{pane_id}')" "$opencode_pane"
toggle
check "the second toggle brings the same claude pane back" eq "$(pane_id 1)" "$claude_pane"
check "the parked window is now named opencode"        eq "$(parked)" opencode
check "no further window was created"                  eq "$(windows)" 3

run_dev 100 80
toggle
check "a stacked layout stays stacked"                 stacked
check "nvim keeps ~60% of the height"                  near "$(height_pct)" "$(height_goal)"

run_dev 240 60
press_prefix v
toggle
check "toggling after Ctrl-a v keeps the stacked layout" stacked

run_dev 240 60
tmux select-window -t '=repo:shell'
toggle
check "from the shell window it lands in the edit window" eq "$(tmux display -p -t '=repo:' '#{window_name}')" edit

run_dev 240 60
toggle
tmux select-window -t '=repo:claude'
toggle
check "from the parked window it swaps and lands in the edit window" eq "$(tmux display -p -t '=repo:' '#{window_name}')" edit
check "claude is back next to nvim"                    eq "$(agent_of "$(pane_id 1)")" claude

run_dev 240 60
old="$(pane_id 1)"
toggle
tmux kill-pane -t "$old"
toggle
check "a closed parked agent is started again"         eq "$(agent_of "$(pane_id 1)")" claude
check "it is a new pane"                               test "$(pane_id 1)" != "$old"

run_dev 240 60
parked_pane="$(pane_id 1)"
toggle
tmux kill-pane -t "$(pane_id 1)"
toggle
check "a closed visible agent creates nothing"         eq "$(windows)" 3
check "the parked agent stays untouched"               eq "$(agent_of "$parked_pane")" claude

stop_server; old_session
toggle
check "a session from before this change is adopted"   eq "$(agent_of "$(pane_id 1)")" opencode
check "its second pane counted as claude"              eq "$(parked)" claude

stop_server; old_session
tmux split-window -t '=repo:edit'
toggle
check "an unmarked edit window with three panes is not adopted" eq "$(windows)" 2

stop_server
tmux new-session -d -s plain
toggle '=plain'
check "a session without an agent pane gets no new window" eq "$(tmux list-windows -t '=plain' | wc -l | tr -d ' ')" 1

run_dev 240 60
press_prefix a
check "the key itself swaps the agent"                 eventually eq_agent 1 opencode
agent_pane="$(pane_id 1)"
rm "$HOME/.local/bin/dev-agent"
press_prefix a
sleep 0.5 # run-shell is asynchronous; here the test waits for nothing to happen
check "without the installed script the key changes nothing" eq_agent 1 opencode
check "the same pane stays next to nvim"               eq "$(pane_id 1)" "$agent_pane"
check "and the binding names install.sh"               has "$(tmux list-keys -T prefix)" "install.sh"
ln -s "$ROOT/bin/dev-agent" "$HOME/.local/bin/dev-agent"

# --- dev -o starts with opencode; plain dev is unchanged
run_dev 240 60
check  "plain dev types claude --ide"            eventually started "claude --ide"
check  "plain dev marks the pane as claude"      eq "$(agent_of "$(pane_id 1)")" claude
refute "plain dev starts no opencode"            started "opencode"

run_dev 240 60 -o
check  "dev -o types opencode"                   eventually started "opencode"
check  "dev -o marks the pane as opencode"       eq "$(agent_of "$(pane_id 1)")" opencode
refute "dev -o starts no claude"                 started "claude --ide"
check  "dev -o keeps the side-by-side layout"    side_by_side

run_dev 240 60 -o -v
check "dev -o -v stacks"                         stacked
check "dev -o -v runs opencode"                  eq "$(agent_of "$(pane_id 1)")" opencode
run_dev 100 80 -h -o
check "dev -h -o goes side by side"              side_by_side
check "dev -h -o runs opencode"                  eq "$(agent_of "$(pane_id 1)")" opencode

run_dev 240 60
dev_again -o >/dev/null 2>&1
check "dev -o on a running claude session switches it" eq "$(agent_of "$(pane_id 1)")" opencode
dev_again -o >/dev/null 2>&1
check "a second dev -o does not switch back"     eq "$(agent_of "$(pane_id 1)")" opencode
dev_again >/dev/null 2>&1
check "plain dev leaves a running session as it is" eq "$(agent_of "$(pane_id 1)")" opencode

stop_server; old_session
dev_again -o >/dev/null 2>&1
check "dev -o adopts and switches a session from before this change" eq "$(agent_of "$(pane_id 1)")" opencode

run_dev 240 60
rm "$HOME/.local/bin/dev-agent"
check "dev -o without the installed script names install.sh" has "$(dev_again -o 2>&1)" "install.sh"
ln -s "$ROOT/bin/dev-agent" "$HOME/.local/bin/dev-agent"

mkdir -p "$TMP/my repo.v2"
stop_server
zsh -c 'source "$1"; COLUMNS=240 LINES=60; dev -o "$2"' _ "$ROOT/.zsh-tools" "$TMP/my repo.v2" >/dev/null 2>&1
check "a directory with a space and a dot gets a session" tmux has-session -t '=my repo_v2'
"$ROOT/bin/dev-agent" toggle '=my repo_v2'
check "its second agent starts in that directory" \
  has "$(tmux list-panes -s -t '=my repo_v2' -F '#{@agent} #{pane_current_path}' | grep '^claude ')" "my repo.v2"

# shellcheck disable=SC2088,SC2016 # the tilde is prose; $HOME must expand in the child zsh
check "~/.opencode/bin is on PATH after sourcing .zsh-tools" \
  zsh -c 'source "$1"; case ":$PATH:" in *":$HOME/.opencode/bin:"*) ;; *) exit 1 ;; esac' _ "$ROOT/.zsh-tools"

# --- install.sh reloads a tmux server that was started with an older config
# shellcheck source=install/lib.sh
source "$ROOT/install/lib.sh"
stop_server
check  "reload_tmux is a quiet no-op without a running server" eq "$(reload_tmux 2>&1)" ""
tmux -f /dev/null new-session -d -s old
refute "a server started without the config lacks Ctrl-a v" press_prefix_v
reload_tmux >/dev/null
check  "reload_tmux makes the running server pick up Ctrl-a v" \
  has "$(tmux list-keys -T prefix)" "select-layout main-horizontal"

finish_tests
