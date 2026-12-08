#!/usr/bin/env bash
# Unit tests for the installer helpers. No network, no root; runs on macOS and Linux.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOTFILES="$ROOT"
FIX="$ROOT/test/fixtures"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=test/assert.sh
source "$ROOT/test/assert.sh"
# shellcheck source=install/lib.sh
source "$ROOT/install/lib.sh"
# shellcheck source=install/linux.sh
source "$ROOT/install/linux.sh"

# --- version_ge / tool_version / ensure_min_version
check  "0.11.4 satisfies 0.11"                    version_ge 0.11.4 0.11
refute "0.10.4 does not satisfy 0.11"             version_ge 0.10.4 0.11
check  "0.48 satisfies 0.48.0"                    version_ge 0.48 0.48.0
check  "22.11.0 satisfies 20"                     version_ge 22.11.0 20
refute "9.0 does not satisfy 20 (numeric, not lexical)" version_ge 9.0 20
check  "anything satisfies 0"                     version_ge 0 0

mkdir -p "$TMP/bin"
printf '#!/bin/sh\necho "NVIM v0.10.4"\n' > "$TMP/bin/oldtool"
printf '#!/bin/sh\necho "newtool 0.11.4 (build abc)"\n' > "$TMP/bin/newtool"
chmod +x "$TMP/bin/oldtool" "$TMP/bin/newtool"

check "tool_version reads 'NVIM v0.10.4'" eq "$(PATH="$TMP/bin:$PATH" tool_version oldtool)" 0.10.4

INSTALLED=""
fake_install() { INSTALLED=yes; }
run_ensure() { # run_ensure <binary> <min> <expected INSTALLED>
  INSTALLED=""
  PATH="$TMP/bin:$PATH" ensure_min_version "$1" "$2" fake_install >/dev/null
  eq "$INSTALLED" "$3"
}
check "installs when the tool is too old"     run_ensure oldtool 0.11 yes
check "skips a tool that is new enough"       run_ensure newtool 0.11 ""
check "installs a missing tool"               run_ensure missingtool 0 yes
printf '#!/bin/sh\necho "no version here"\n' > "$TMP/bin/noversion"
chmod +x "$TMP/bin/noversion"
check "a tool without a version counts as too old" run_ensure noversion 0.11 yes
check "tool_version stays quiet under set -e" bash -ec "source '$ROOT/install/lib.sh'; v=\$(PATH='$TMP/bin':\$PATH tool_version noversion); [ -z \"\$v\" ]"

# --- set_zsh_theme (portable: BSD and GNU sed)
printf 'export ZSH=x\nZSH_THEME="robbyrussell"\nplugins=(git)\n' > "$TMP/zshrc"
set_zsh_theme honukai "$TMP/zshrc" >/dev/null
check "replaces an existing ZSH_THEME" eq "$(grep '^ZSH_THEME=' "$TMP/zshrc")" 'ZSH_THEME="honukai"'
check "keeps the rest of ~/.zshrc"     eq "$(wc -l < "$TMP/zshrc" | tr -d ' ')" 3
: > "$TMP/emptyrc"
set_zsh_theme honukai "$TMP/emptyrc" >/dev/null
check "appends ZSH_THEME when missing" grep -qx 'ZSH_THEME="honukai"' "$TMP/emptyrc"

# --- git credential helper per OS
# shellcheck disable=SC2088 # the literal ~ is what .gitconfig must contain
check  ".gitconfig includes ~/.gitconfig-os" eq "$(git config -f "$ROOT/.gitconfig" include.path)" '~/.gitconfig-os'
refute ".gitconfig no longer hardcodes osxkeychain" grep -q osxkeychain "$ROOT/.gitconfig"
check  "macOS keeps the keychain helper" eq "$(git config -f "$ROOT/.gitconfig-macos" credential.helper)" osxkeychain
check  "Linux uses gh as helper (works headless)" eq "$(git config -f "$ROOT/.gitconfig-linux" credential.helper)" '!gh auth git-credential'

# --- stale checkout: local repos as "origin", no network
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { git -c user.name=t -c user.email=t@t.test -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
g init --bare "$TMP/origin.git"
g clone "$TMP/origin.git" "$TMP/mine"
g -C "$TMP/mine" commit --allow-empty -m one
g -C "$TMP/mine" push -u origin main
g clone "$TMP/origin.git" "$TMP/other"
check "a checkout matching its upstream is 0 behind" eq "$(checkout_behind "$TMP/mine")" 0
check "says so"                                      has "$(warn_if_stale "$TMP/mine")" "up to date"
g -C "$TMP/other" commit --allow-empty -m two
g -C "$TMP/other" push
check "fetches and counts commits missing locally"   eq "$(checkout_behind "$TMP/mine")" 1
check "warns with the pull command"                  has "$(warn_if_stale "$TMP/mine")" "git -C $TMP/mine pull"
check "warn_if_stale does not abort under set -e"    eq "$(bash -ec "source '$ROOT/install/lib.sh'; warn_if_stale '$TMP/mine' >/dev/null; echo went-on")" went-on
g init "$TMP/loose"
refute "a checkout without upstream is unknown"      checkout_behind "$TMP/loose"
g -C "$TMP/other" remote set-url origin "$TMP/gone.git"
refute "an unreachable upstream is unknown"          checkout_behind "$TMP/other"
check  "an unknown state skips without a red warning" eq "$(warn_if_stale "$TMP/other" | grep -cF $'\033[31m')" 0
unset GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM

# --- package manager detection and names
pm_of() { eq "$(detect_pkg_manager "$FIX/os-release/$1")" "$2"; }
check  "ubuntu uses apt"                   pm_of ubuntu apt
check  "debian uses apt"                   pm_of debian apt
check  "mint (ID_LIKE ubuntu) uses apt"    pm_of mint apt
check  "fedora uses dnf"                   pm_of fedora dnf
check  "rocky (ID_LIKE rhel) uses dnf"     pm_of rocky dnf
check  "arch uses pacman"                  pm_of arch pacman
check  "manjaro (ID_LIKE arch) uses pacman" pm_of manjaro pacman
refute "alpine is unsupported"             detect_pkg_manager "$FIX/os-release/alpine"
refute "missing os-release is unsupported" detect_pkg_manager "$TMP/nope"

for pm in apt dnf pacman; do
  for pkg in zsh git curl jq tmux lsof ripgrep zoxide unzip; do
    check "$pm installs $pkg" contains "$(pkg_names $pm)" $pkg
  done
done
check  "apt brings the C toolchain"         contains "$(pkg_names apt)" build-essential
check  "apt brings venv for pdm"            contains "$(pkg_names apt)" python3-venv
check  "dnf brings chsh"                    contains "$(pkg_names dnf)" util-linux-user
check  "pacman names gh github-cli"         contains "$(pkg_names pacman)" github-cli
refute "unknown manager has no package list" pkg_names zypper
check  "RHEL rebuilds need EPEL for ripgrep/zoxide/gh" needs_epel "$FIX/os-release/rocky"
refute "Fedora ships them itself"                     needs_epel "$FIX/os-release/fedora"
refute "apt distros never need EPEL"                  needs_epel "$FIX/os-release/ubuntu"

# --- as_root: no sudo when already root (servers, containers)
# shellcheck disable=SC2329 # id/sudo stubs are called by as_root
as_uid() { local uid="$1"; ( id() { echo "$uid"; }; sudo() { echo "sudo $*"; }; as_root echo hi ); }
check "root runs commands without sudo" eq "$(as_uid 0)" hi
check "a normal user goes through sudo" eq "$(as_uid 1000)" "sudo echo hi"

# --- release assets
check  "x86_64 also matches amd64/x64 spellings" eq "$(arch_regex x86_64)" 'x86_64|amd64|x64'
check  "aarch64 also matches arm64"              eq "$(arch_regex aarch64)" 'aarch64|arm64'
refute "riscv64 is unsupported"                  arch_regex riscv64

github_release_json() { cat "$FIX/release.json"; }
asset() { release_asset_url some/repo "$1" 2>/dev/null; }
check  "picks the x86_64 neovim tarball, not .zsync/.appimage" \
  eq "$(asset "^nvim-linux-($(arch_regex x86_64))\.tar\.gz$")" https://example.test/nvim-linux-x86_64.tar.gz
check  "picks the arm64 neovim tarball" \
  eq "$(asset "^nvim-linux-($(arch_regex aarch64))\.tar\.gz$")" https://example.test/nvim-linux-arm64.tar.gz
check  "matches asset names case-insensitively (lazygit's Linux_)" \
  eq "$(asset "^lazygit_.*_linux_($(arch_regex x86_64))\.tar\.gz$")" https://example.test/lazygit_linux.tar.gz
gitleaks_asset() ( # gitleaks_asset <machine>: the URL install_gitleaks would download on that CPU
  machine="$1"
  uname() { echo "$machine"; }
  install_release_binary() { release_asset_url "$1" "$2"; }
  install_gitleaks 2>/dev/null
)
check  "finds the gitleaks asset for x86_64"        eq "$(gitleaks_asset x86_64)" https://example.test/gitleaks_8.30.1_linux_x64.tar.gz
check  "and for arm64"                              eq "$(gitleaks_asset aarch64)" https://example.test/gitleaks_8.30.1_linux_arm64.tar.gz
defined() { declare -F "$1" >/dev/null; }
check  "install_gitleaks is defined"                defined install_gitleaks
check  "Linux gets a gitleaks that knows [[allowlists]]" \
  grep -q '^  ensure_min_version gitleaks 8\.25 install_gitleaks' "$ROOT/install/linux.sh"
check  "macOS gets gitleaks from Homebrew"          grep -q '^  ensure_tool gitleaks gitleaks' "$ROOT/install/macos.sh"
refute "fails when no asset matches" asset '^nope$'
check  "a missing asset warns on stderr, not into the captured URL" eq "$(asset '^nope$')" ""

# --- a failed download keeps the existing install
mkdir -p "$TMP/home/.local/opt/nvim/bin"
echo old > "$TMP/home/.local/opt/nvim/bin/nvim"
# shellcheck disable=SC2329 # stubs are called by install_neovim
broken_nvim_download() { # <how>: noasset | curlfail
  local how="$1"
  ( LOCAL_OPT="$TMP/home/.local/opt"; LOCAL_BIN="$TMP/home/.local/bin"
    if [ "$how" = noasset ]; then release_asset_url() { return 1; }
    else release_asset_url() { echo https://example.test/x.tar.gz; }; curl() { return 22; }; fi
    install_neovim ) >/dev/null 2>&1
}
refute "install_neovim fails without a matching asset" broken_nvim_download noasset
refute "install_neovim fails when the download breaks" broken_nvim_download curlfail
check  "a failed neovim install leaves the old one in place" eq "$(cat "$TMP/home/.local/opt/nvim/bin/nvim")" old
check  "a failed neovim install leaves no temp dirs behind" eq "$(ls -A "$TMP/home/.local/opt")" nvim

# --- GUI detection
printf 'Linux version 6.8.0-45-generic (buildd@lcy02)\n' > "$TMP/proc-native"
printf 'Linux version 5.15.167.4-microsoft-standard-WSL2\n' > "$TMP/proc-wsl"
gui() { DISPLAY="$1" WAYLAND_DISPLAY="$2" is_gui_session "$TMP/proc-$3"; }
check  "an X11 desktop is a GUI session"           gui :0 "" native
check  "a Wayland desktop is a GUI session"        gui "" wayland-0 native
refute "ssh/headless is no GUI session"            gui "" "" native
refute "WSLg sets DISPLAY but is no Linux desktop" gui :0 wayland-0 wsl

# --- preflight aborts before changing anything
preflight_with() { OS_RELEASE="$FIX/os-release/$1" bash -c "$(declare -f die warn detect_pkg_manager arch_regex platform_preflight); platform_preflight; echo \"pm=\$PM\"" 2>&1; }
check  "preflight picks the package manager" has "$(preflight_with fedora)" pm=dnf
check  "preflight rejects unknown distros"   has "$(preflight_with alpine)" "Unsupported distro"
quiet_preflight() { preflight_with "$1" >/dev/null; }
refute "preflight on an unknown distro exits non-zero" quiet_preflight alpine

# --- PATH line reaches every upstream install location
# shellcheck disable=SC2016 # the line must contain the literal, unexpanded $HOME
{
check "PATH line covers ~/.local/bin"      contains "$(echo "$LOCAL_PATH_LINE" | tr ':"' '  ')" '$HOME/.local/bin'
check "PATH line covers node"              contains "$(echo "$LOCAL_PATH_LINE" | tr ':"' '  ')" '$HOME/.local/opt/node/bin'
check "PATH line covers pnpm's bin layout" contains "$(echo "$LOCAL_PATH_LINE" | tr ':"' '  ')" '$HOME/.local/share/pnpm/bin'
}
# shellcheck disable=SC2016 # $PNPM_HOME must expand in the child shell
check "PATH line exports PNPM_HOME (oh-my-zsh replaces the ~/.zshrc pnpm wrote it to)" \
  eq "$(env -i HOME=/home/u PATH=/usr/bin:/bin bash -c "$LOCAL_PATH_LINE"$'\n''echo "$PNPM_HOME"')" /home/u/.local/share/pnpm

# --- opencode config: mirrored allow list, guard table shared with guard-bash.sh
OC="$ROOT/opencode/opencode.json"
claude_allow() { jq -r '.permissions.allow[] | select(startswith("Bash(")) | .[5:-1] | sub(":\\*$"; " *")' "$ROOT/claude/settings.json" | sort; }
oc_allow() { jq -r '.permissions[] | select(.action == "shell" and .effect == "allow") | .resource' "$OC" | sort; }
valid_json() { jq -e . "$1" >/dev/null 2>&1; }
guard_allows() { jq -n --arg c "$1" '{tool_input:{command:$c}}' | "$ROOT/claude/hooks/guard-bash.sh" 2>/dev/null; }
# glob_match <value> <glob>: whole-value match; a glob ending in " *" also matches the bare command
glob_match() {
  # shellcheck disable=SC2254 # the glob is meant to expand
  case "$1" in $2) return 0 ;; esac
  case "$2" in *" *") [ "$1" = "${2% \*}" ] ;; *) return 1 ;; esac
}
# policy_denies <shell|shell-opencode|read> <value>: a tool.use deny policy of that kind matches (shell: any sub-command)
policy_denies() {
  local kind=${1%-opencode} part glob
  while IFS= read -r part; do
    part="${part#"${part%%[![:space:]]*}"}"; part="${part%"${part##*[![:space:]]}"}"
    while IFS= read -r glob; do
      glob_match "$part" "$glob" && return 0
    done < <(jq -r --arg k "$kind:" '.policies[] | select(.resource | startswith($k)) | .resource[($k | length):]' "$OC")
  done < <(if [ "$kind" = shell ]; then printf '%s\n' "$2" | sed -e 's/&&/\n/g' -e 's/||/\n/g' -e 's/;/\n/g' -e 's/|/\n/g'; else printf '%s\n' "$2"; fi)
  return 1
}

check "opencode.json is valid JSON" valid_json "$OC"
check "formatters are on" eq "$(jq -r .formatter "$OC")" true
check "Context7 points at the remote MCP server" eq "$(jq -r .mcp.servers.context7.url "$OC")" https://mcp.context7.com/mcp
check "Context7 reads its key from the environment" \
  eq "$(jq -r .mcp.servers.context7.headers.CONTEXT7_API_KEY "$OC")" '{env:CONTEXT7_API_KEY}'
check "shell asks by default (first rule)" \
  eq "$(jq -c '.permissions[0]' "$OC")" '{"action":"shell","resource":"*","effect":"ask"}'
check "the shell allow list mirrors claude/settings.json" eq "$(oc_allow)" "$(claude_allow)"
CS="$ROOT/claude/settings.json"
# shellcheck disable=SC2088  # the tilde is the literal value in the JSON; Claude Code expands it, not the shell
check "notes go to the shared folder"              eq "$(jq -r .autoMemoryDirectory "$CS")" '~/Development/claude-setup/notes'
check "a session start pulls the notes"             has "$(jq -r '.hooks.SessionStart[].hooks[].command' "$CS")" 'notes-sync" pull || true'
check "a written note is pushed"                    has "$(jq -r '.hooks.PostToolUse[].hooks[].command' "$CS")" 'notes-sync" push --hook || true'
check "a session end pushes what is left"           has "$(jq -r '.hooks.SessionEnd[].hooks[].command' "$CS")" 'notes-sync" push --detach || true'
check "a notes hook does nothing without the script" \
  eq "$(jq '[.hooks[][].hooks[].command | select(test("notes-sync")) | select(startswith("[ -x ") | not)] | length' "$CS")" 0
check "opencode loads the notes index"              eq "$(jq -c .instructions "$OC")" '["~/Development/claude-setup/notes/MEMORY.md"]'
check "permissions carry no deny: the guard lives in policies, a repo cannot lift it" \
  eq "$(jq '[.permissions[] | select(.effect == "deny")] | length' "$OC")" 0
check "every policy is a tool.use deny" \
  eq "$(jq '[.policies[] | select(.action != "tool.use" or .effect != "deny")] | length' "$OC")" 0
check "policy globs use only * and ?" eq "$(jq -r '.policies[].resource' "$OC" | grep -c '[][]')" 0

while IFS=$'\t' read -r kind verdict value; do
  if [ "$verdict" = deny ]; then check "policy blocks $kind: $value" policy_denies "$kind" "$value"
  else refute "policy lets through $kind: $value" policy_denies "$kind" "$value"; fi
  [ "$kind" = shell ] || continue # shell-opencode rows are opencode-only
  if [ "$verdict" = deny ]; then refute "guard-bash.sh blocks: $value" guard_allows "$value"
  else check "guard-bash.sh lets through: $value" guard_allows "$value"; fi
done < "$FIX/guard-cases.tsv"

# --- install_opencode: official installer, PATH stays ours
run_install_opencode() { # run_install_opencode <present|missing|broken>
  rm -f "$TMP/oc-curl" "$TMP/oc-bash"
  rm -rf "$TMP/ocbin" "$TMP/ochome"
  mkdir -p "$TMP/ocbin" "$TMP/ochome"
  if [ "$1" = present ]; then
    printf '#!/bin/sh\necho "opencode v2.4.1"\n' > "$TMP/ocbin/opencode"
    chmod +x "$TMP/ocbin/opencode"
  fi
  (
    export HOME="$TMP/ochome" PATH="$TMP/ocbin:/usr/bin:/bin"
    set -o pipefail
    curl() { printf '%s\n' "$*" > "$TMP/oc-curl"; [ "${OC_MODE:-}" != broken ]; }
    bash() { cat >/dev/null; printf '%s\n' "$*" > "$TMP/oc-bash"; }
    OC_MODE="$1"
    install_opencode
  )
}
broken_opencode_install() { run_install_opencode broken >/dev/null 2>&1; }

check  "an opencode already on PATH is kept, whatever installed it" has "$(run_install_opencode present)" "2.4.1 is already installed"
refute "then nothing is downloaded"                test -e "$TMP/oc-curl"
run_install_opencode missing >/dev/null
check  "a missing opencode comes from the official installer" has "$(cat "$TMP/oc-curl")" https://opencode.ai/v2/install
check  "the installer may not touch shell rc files" has "$(cat "$TMP/oc-bash")" "--no-modify-path"
refute "a failed download fails the step"           broken_opencode_install

# --- link_abs / link_agent_hub
mkdir -p "$TMP/abs/src" "$TMP/abs/home"
printf 'x\n' > "$TMP/abs/src/file"
link_abs "$TMP/abs/src/file" "$TMP/abs/home/.local/bin/file" >/dev/null
check "link_abs links a file from outside the repository" eq "$(readlink "$TMP/abs/home/.local/bin/file")" "$TMP/abs/src/file"
check "link_abs keeps a link that is already right" has "$(link_abs "$TMP/abs/src/file" "$TMP/abs/home/.local/bin/file")" "already linked"
printf 'mine\n' > "$TMP/abs/home/real"
link_abs "$TMP/abs/src/file" "$TMP/abs/home/real" >/dev/null
check "link_abs backs up a real file"              eq "$(cat "$TMP/abs/home/real.bak")" mine
check "and puts the link in its place"             eq "$(readlink "$TMP/abs/home/real")" "$TMP/abs/src/file"

run_link_agent_hub() ( HOME="$1"; link_agent_hub )
mkdir -p "$TMP/nohub"
run_link_agent_hub "$TMP/nohub" >/dev/null
refute "without ~/agent-hub no skill is linked"    test -e "$TMP/nohub/.claude"
refute "and no hub command"                        test -e "$TMP/nohub/.local"
mkdir -p "$TMP/withhub/agent-hub/skill/local-workers" "$TMP/withhub/agent-hub/bin"
: > "$TMP/withhub/agent-hub/bin/hub"
run_link_agent_hub "$TMP/withhub" >/dev/null
check "with ~/agent-hub the skill is linked"       eq "$(readlink "$TMP/withhub/.claude/skills/local-workers")" "$TMP/withhub/agent-hub/skill/local-workers"
check "and the hub command"                        eq "$(readlink "$TMP/withhub/.local/bin/hub")" "$TMP/withhub/agent-hub/bin/hub"

# --- link_claude_setup
run_link_claude_setup() ( HOME="$1"; link_claude_setup )
present() { [ -e "$1" ] || [ -L "$1" ]; } # test -e alone is false for a dead link
mkdir -p "$TMP/nosetup"
out="$(run_link_claude_setup "$TMP/nosetup")"
refute "without claude-setup no rules are linked"   present "$TMP/nosetup/.claude/CLAUDE.md"
check  "and the installer says what to clone"       has "$out" "Development/claude-setup not found"
alarms() { case "$1" in *$'\033[31m'*) return 0 ;; esac; return 1; } # red: test/in-container.sh fails a second run that prints any
refute "a missing claude-setup is a notice, no alarm" alarms "$out"
cs="$TMP/withsetup/Development/claude-setup"
mkdir -p "$cs/hooks"; git init -q -b main "$cs"; printf 'rules\n' > "$cs/CLAUDE.md"
run_link_claude_setup "$TMP/withsetup" >/dev/null
check  "with claude-setup the rules are linked"     eq "$(readlink "$TMP/withsetup/.claude/CLAUDE.md")" "$cs/CLAUDE.md"
check  "and its commits run the secret scan"        eq "$(git -C "$cs" config core.hooksPath)" hooks
plain="$TMP/plain/Development/claude-setup"; mkdir -p "$plain"; printf 'rules\n' > "$plain/CLAUDE.md"
out="$(run_link_claude_setup "$TMP/plain")"
check  "a clone that is no repository still gives the rules" eq "$(readlink "$TMP/plain/.claude/CLAUDE.md")" "$plain/CLAUDE.md"
check  "and the installer says the scan is off"     has "$out" "is not a git repository"
mkdir -p "$TMP/dangling/.claude"; ln -s "$TMP/gone/CLAUDE.md" "$TMP/dangling/.claude/CLAUDE.md"
out="$(run_link_claude_setup "$TMP/dangling")"
check  "a link to rules that are gone is reported"  has "$out" "points at a file that is gone"
check  "and that is an alarm"                       alarms "$out"
refute "the rules no longer live in this repository" present "$ROOT/claude/CLAUDE.md"
check  "install.sh links the rules through link_claude_setup" grep -q '^  link_claude_setup$' "$ROOT/install.sh"
refute "and links no rules file of its own"         grep -q 'claude/CLAUDE\.md' "$ROOT/install.sh"

# fix 2 and 3: machines that were installed before, or hold a folder that is no clone
up="$TMP/upgrade"; cs="$up/Development/claude-setup"
mkdir -p "$cs" "$up/.claude"; git init -q -b main "$cs"; printf 'rules\n' > "$cs/CLAUDE.md"
ln -s "$TMP/gone/CLAUDE.md" "$up/.claude/CLAUDE.md"; printf 'mine\n' > "$up/.claude/CLAUDE.md.bak"
out="$(run_link_claude_setup "$up")"
check  "a dead link from an earlier install is replaced" eq "$(readlink "$up/.claude/CLAUDE.md")" "$cs/CLAUDE.md"
check  "and an earlier backup keeps its content"    eq "$(cat "$up/.claude/CLAUDE.md.bak" 2>/dev/null)" mine
refute "and replacing a dead link is no alarm"      alarms "$out"
own="$TMP/ownrules"; cs="$own/Development/claude-setup"
mkdir -p "$cs" "$own/.claude"; git init -q -b main "$cs"; printf 'rules\n' > "$cs/CLAUDE.md"
printf 'other\n' > "$own/other.md"; ln -s "$own/other.md" "$own/.claude/CLAUDE.md"
run_link_claude_setup "$own" >/dev/null
check  "a link to other rules that exist is backed up" eq "$(readlink "$own/.claude/CLAUDE.md.bak")" "$own/other.md"
mkdir -p "$TMP/half/Development/claude-setup/notes"
out="$(run_link_claude_setup "$TMP/half")"
check  "a folder in its place that is no clone is reported" has "$out" "holds no CLAUDE.md"
check  "and that needs the user"                    alarms "$out"
refute "and no rules are linked then"               present "$TMP/half/.claude/CLAUDE.md"
check  "the installer says to run it again after cloning" has "$(run_link_claude_setup "$TMP/nosetup")" "run this installer again"

finish_tests
