# shellcheck shell=bash
# Helpers shared by every platform module. Sourced by install.sh and the tests.

# shellcheck disable=SC2034 # used by install.sh and test/verify.sh
MASON_PKGS="typescript-language-server eslint_d basedpyright json-lsp html-lsp css-lsp tailwindcss-language-server lua-language-server bash-language-server yaml-language-server stylua ruff prettier"

info()  { printf '\033[36m%s\033[0m\n' "$1"; }
ok()    { printf '\033[32m%s\033[0m\n' "$1"; }
warn()  { printf '\033[31m%s\033[0m\n' "$1"; }
die()   { warn "$1"; exit 1; }

link_abs() { # link_abs <absolute source> <target>
  local src="$1" dst="$2"
  mkdir -p "$(dirname "$dst")"
  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    ok "  $dst already linked"
    return
  fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    warn "  backing up $dst -> $dst.bak"
    rm -rf "$dst.bak"
    mv "$dst" "$dst.bak"
  fi
  ln -s "$src" "$dst"
  ok "  linked $dst -> $src"
}

link() { # link <repo path> <target>
  link_abs "$DOTFILES/$1" "$2"
}

link_agent_hub() { # the hub (~/agent-hub) is a repository of its own; without it nothing is linked
  [ -d "$HOME/agent-hub" ] || return 0
  info "Linking the agent hub..."
  link_abs "$HOME/agent-hub/skill/local-workers" "$HOME/.claude/skills/local-workers"
  link_abs "$HOME/agent-hub/bin/hub"             "$HOME/.local/bin/hub"
}

link_claude_setup() { # the global rules and the shared notes (~/Development/claude-setup) are a repository of their own
  local cs="$HOME/Development/claude-setup" rules="$HOME/.claude/CLAUDE.md" dead=0
  if [ -L "$rules" ] && [ ! -e "$rules" ]; then dead=1; fi
  if [ ! -e "$cs/CLAUDE.md" ]; then
    if [ -e "$cs" ]; then
      warn "  $cs exists but holds no CLAUDE.md: move it aside, clone the repository there, copy its notes into the clone, then run this installer again"
    else
      info "  $cs not found: clone it there for the global rules and the shared notes, then run this installer again"
    fi
    [ "$dead" = 0 ] || warn "  $rules points at a file that is gone"
    return 0
  fi
  [ "$dead" = 0 ] || rm -f "$rules" # a dead link holds nothing; backing it up would overwrite an earlier backup
  link_abs "$cs/CLAUDE.md" "$rules"
  if [ -e "$cs/.git" ]; then
    git -C "$cs" config core.hooksPath hooks
  else
    warn "  $cs is not a git repository: the secret scan is not switched on"
  fi
}

ensure_line() { # ensure_line <file> <grep pattern> <line to append>
  touch "$1"
  if grep -q "$2" "$1"; then
    ok "  $1 already contains '$2'"
  else
    printf '\n%s\n' "$3" >> "$1"
    ok "  added '$3' to $1"
  fi
}

reload_tmux() { # a running tmux server reads ~/.tmux.conf only at start; linking alone changes nothing
  tmux list-sessions >/dev/null 2>&1 || return 0
  if tmux source-file "$HOME/.tmux.conf" >/dev/null 2>&1; then
    ok "  reloaded the running tmux server"
  else
    warn "  the running tmux server rejected ~/.tmux.conf; restart it with 'tmux kill-server'"
  fi
}

checkout_behind() ( # checkout_behind <repo>: upstream commits missing locally; fails when that is unknown
  [ -n "$(git -C "$1" rev-parse --abbrev-ref '@{u}' 2>/dev/null)" ] || exit 1
  # Never wait for a password or host-key prompt; keep a custom core.sshCommand
  [ -n "$(git -C "$1" config core.sshCommand)" ] || export GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o ConnectTimeout=5}"
  GIT_TERMINAL_PROMPT=0 git -C "$1" fetch --quiet 2>/dev/null || exit 1
  git -C "$1" rev-list --count 'HEAD..@{u}'
)

warn_if_stale() { # warn_if_stale <repo>: installing from an old checkout links old configs
  local behind
  info "Checking whether $1 is up to date..."
  if ! behind="$(checkout_behind "$1")"; then
    info "  upstream not reachable, skipping"
  elif [ "$behind" -gt 0 ]; then
    warn "  $behind commit(s) behind upstream: run 'git -C $1 pull' and install again"
  else
    ok "  up to date"
  fi
}

set_zsh_theme() { # set_zsh_theme <theme name> [rc file]: replaces or appends ZSH_THEME
  local rc="${2:-$HOME/.zshrc}" tmp
  touch "$rc"
  if grep -q "^ZSH_THEME=\"$1\"" "$rc"; then
    ok "  ZSH_THEME is already $1"
  elif grep -q '^ZSH_THEME=' "$rc"; then
    # No `sed -i`: BSD and GNU sed disagree on its syntax. `cat >` keeps the file's mode.
    tmp="$(mktemp)"
    sed "s/^ZSH_THEME=.*/ZSH_THEME=\"$1\"/" "$rc" > "$tmp" && cat "$tmp" > "$rc"
    rm -f "$tmp"
    ok "  ZSH_THEME set to $1"
  else
    printf '\nZSH_THEME="%s"\n' "$1" >> "$rc"
    ok "  ZSH_THEME=$1 added to $rc"
  fi
}

version_ge() { # version_ge <have> <want>: true when have >= want, compared field by field
  local IFS=. i h w
  local -a have want
  read -ra have <<< "$1"
  read -ra want <<< "$2"
  for ((i = 0; i < ${#want[@]} || i < ${#have[@]}; i++)); do
    h="${have[i]:-0}"; h="${h%%[!0-9]*}"; h="${h:-0}"
    w="${want[i]:-0}"; w="${w%%[!0-9]*}"; w="${w:-0}"
    ((10#$h > 10#$w)) && return 0
    ((10#$h < 10#$w)) && return 1
  done
  return 0
}

tool_version() { # tool_version <binary>: first x.y[.z] in its --version output, empty if none
  "$1" --version 2>/dev/null | head -1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1 || true
}

ensure_min_version() { # ensure_min_version <binary> <min version, 0 = any> <install function>
  local have label="$1"
  [ "$2" = 0 ] || label="$1 >= $2"
  info "Checking for $label..."
  if command -v "$1" >/dev/null 2>&1; then
    have="$(tool_version "$1")"
    if version_ge "${have:-0}" "$2"; then
      ok "  $1 ${have:-} is already installed"
      return
    fi
    warn "  $1 ${have:-?} is too old, installing the upstream release"
  else
    warn "  installing $1"
  fi
  "$3"
}

install_opencode() {
  info "Checking for opencode..."
  export PATH="$HOME/.opencode/bin:$PATH"
  if command -v opencode >/dev/null 2>&1; then
    ok "  opencode $(tool_version opencode) is already installed"
  else
    warn "  installing opencode (official installer -> ~/.opencode/bin)"
    curl -fsSL https://opencode.ai/v2/install | bash -s -- --no-modify-path
  fi
}
