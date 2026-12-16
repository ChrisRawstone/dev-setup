#!/bin/zsh
# Set up this Mac from the repo: link/render configs, and optionally install Homebrew +
# Brewfile (--brew) and tool-specific extras (--extras). Safe to re-run: finished steps
# are skipped, and anything a link would replace is moved to <dest>.pre-dotfiles-<timestamp>.
# Ends with a recap of what was installed, skipped and failed, with a suggested fix for each.

# Parse arguments
CLEAN_CACHE=false
INSTALL_BREW=false
INSTALL_EXTRAS=false
while [[ "$#" -gt 0 ]]; do
  case $1 in
    --clean) CLEAN_CACHE=true ;;
    --brew) INSTALL_BREW=true ;;
    --extras) INSTALL_EXTRAS=true ;;
    --all) INSTALL_BREW=true; INSTALL_EXTRAS=true ;;
    *) echo "Unknown option: $1 (use --clean, --brew, --extras, --all)"; exit 1 ;;
  esac
  shift
done

# Absolute path of this repo, so it works from any directory
DOTFILES_DIR=$(cd "$(dirname "$0")" && pwd)
STAMP=$(date +%Y%m%d-%H%M%S)

# Everything printed also goes to a log file, named in the recap
LOG_DIR="$HOME/.local/state/dev-setup"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/init-$STAMP.log"
exec > >(tee -a "$LOG") 2>&1

# ---------------------------------------------------------------------------
# Bookkeeping for the recap
# ---------------------------------------------------------------------------
DONE=()      # installed / set up this run
SKIPPED=()   # already there
FAILED=()    # "what<TAB>suggested fix"
TODO=()      # things only you can do
LINKED=0; RENDERED=0; MOVED_ASIDE=0

ok()     { DONE+=("$1"); }
skipped(){ SKIPPED+=("$1"); }
failed() { FAILED+=("$1"$'\t'"$2"); echo "    FAILED: $1"; }
todo()   { TODO+=("$1"); }

STEP_LOG=$(mktemp)
# extra <what> <suggested fix> <command...>: run one install step quietly; on failure
# show the end of its output and record it for the recap.
extra() {
  local what="$1" fix="$2"; shift 2
  echo "  $what"
  if "$@" </dev/null >"$STEP_LOG" 2>&1; then
    ok "$what"
  else
    tail -8 "$STEP_LOG" | sed 's/^/      /'
    failed "$what" "$fix"
    return 1
  fi
}

# clone_repo <dest> <ssh-url> <owner/repo> [override-url]: SSH first, then the GitHub CLI
clone_repo() {
  local dest="$1" url="$2" slug="$3" override="$4"
  [[ -d "$dest/.git" ]] && return 0
  if [[ -n "$override" ]]; then
    # An explicit URL is cloned as given: the gitconfig's insteadOf would turn https into SSH.
    extra "clone $slug" "git clone $override $dest" env GIT_CONFIG_GLOBAL=/dev/null git clone "$override" "$dest"; return
  fi
  echo "  clone $slug"
  if GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=10" git clone -q "$url" "$dest" >"$STEP_LOG" 2>&1; then
    ok "clone $slug (SSH)"
  elif command -v gh >/dev/null && gh auth status &>/dev/null && gh repo clone "$slug" "$dest" >"$STEP_LOG" 2>&1; then
    ok "clone $slug (GitHub CLI fallback; SSH didn't work)"
  else
    tail -4 "$STEP_LOG" | sed 's/^/      /'
    failed "clone $slug" "Restore ~/.ssh from the backup (then: chmod 600 ~/.ssh/id_*) and check 'ssh -T git@github-chrisrawstone', or run 'gh auth login'; then re-run --extras"
    return 1
  fi
}

echo "Setting up configs from: $DOTFILES_DIR"
echo "Log: $LOG"

# ---------------------------------------------------------------------------
# Preflight: catch the usual blockers before spending time installing
# ---------------------------------------------------------------------------
if [[ "$INSTALL_BREW" == true || "$INSTALL_EXTRAS" == true ]]; then
  echo "Preflight..."
  [[ "$(uname -s)" == Darwin ]] || echo "  WARNING: not macOS; Homebrew casks and app steps won't work here"
  curl -fsS --max-time 10 -o /dev/null https://github.com \
    || echo "  WARNING: can't reach github.com; installs will fail until the network works"
  xcode-select -p &>/dev/null \
    || echo "  WARNING: Xcode Command Line Tools missing; run 'xcode-select --install' first"
  if [[ "$INSTALL_EXTRAS" == true && ! -f ~/.ssh/id_ed25519_chrisrawstone ]]; then
    echo "  WARNING: personal SSH key (~/.ssh/id_ed25519_chrisrawstone) not found; private repos"
    echo "           (Macchiato, AgentsCompare) will try the GitHub CLI instead. Restore ~/.ssh from the backup."
  fi
fi

# ---------------------------------------------------------------------------
# --brew: Homebrew + Brewfile
# ---------------------------------------------------------------------------
if [[ "$INSTALL_BREW" == true ]]; then
  if ! command -v brew >/dev/null && [[ ! -x /opt/homebrew/bin/brew ]]; then
    echo "Installing Homebrew (asks for an admin password / elevation)..."
    if /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; then
      ok "Homebrew"
    else
      failed "Homebrew" "Needs admin: Company Portal -> 'Promote user to Admin for 10 minutes', then re-run with --brew"
    fi
  fi
  [[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv)"

  if command -v brew >/dev/null; then
    # Apps already installed outside Homebrew (Company Portal, App Store, a manual
    # download) make `brew install --cask` fail with "already an App at ...": skip them.
    cask_skip=()
    for cask in $(awk -F'"' '/^cask /{print $2}' "$DOTFILES_DIR/Brewfile"); do
      brew list --cask "$cask" &>/dev/null && continue
      for app in ${(f)"$(brew info --cask --json=v2 "$cask" 2>/dev/null | python3 -c '
import json, sys
for c in json.load(sys.stdin)["casks"]:
    for a in c.get("artifacts", []):
        if isinstance(a, dict) and "app" in a:
            print(a["app"][0] if isinstance(a["app"][0], str) else a["app"][0].get("target", ""))')"}; do
        if [[ -n "$app" && ( -e "/Applications/$app" || -e "$HOME/Applications/$app" ) ]]; then
          echo "  $app is already installed (not via Homebrew), skipping cask $cask"
          skipped "$app (installed outside Homebrew)"
          cask_skip+=("$cask")
        fi
      done
    done

    # Without admin rights /Applications isn't writable: put apps in ~/Applications instead.
    # They work the same, and update themselves without elevation prompts.
    if [[ ! -w /Applications || -n "${DEV_SETUP_USER_APPDIR:-}" ]]; then
      mkdir -p ~/Applications
      export HOMEBREW_CASK_OPTS="--appdir=$HOME/Applications ${HOMEBREW_CASK_OPTS:-}"
      echo "  No write access to /Applications (not admin right now): installing apps to ~/Applications"
      ok "Apps installed to ~/Applications (no admin rights needed)"
    fi
    echo "Installing Brewfile packages..."
    HOMEBREW_BUNDLE_CASK_SKIP="${cask_skip[*]} ${HOMEBREW_BUNDLE_CASK_SKIP:-}" \
      brew bundle --file="$DOTFILES_DIR/Brewfile"

    # Recap per entry: whatever `brew bundle check` still reports missing
    missing=$(brew bundle check --file="$DOTFILES_DIR/Brewfile" --verbose 2>/dev/null \
      | sed -n 's/^→ \(.*\) needs to be installed or updated\.$/\1/p')
    total=$(grep -cE '^(brew|cask|mas|npm|uv) ' "$DOTFILES_DIR/Brewfile")
    n_missing=0
    while IFS= read -r entry; do
      [[ -z "$entry" ]] && continue
      kind="${entry% *}"; name="${entry##* }"
      case "$kind" in
        Cask) (( ${cask_skip[(Ie)$name]} )) && continue
              failed "Brewfile cask $name" "brew install --cask $name (the log above shows why it failed)" ;;
        Formula) failed "Brewfile formula $name" "brew install $name" ;;
        *App\ Store*|*Mas*|*mas*)
              todo "Sign in to the App Store app, then re-run './init_script.sh --brew' for: $name" ;;
        *)    failed "Brewfile $entry" "brew bundle --file=$DOTFILES_DIR/Brewfile, and read its output" ;;
      esac
      (( n_missing++ ))
    done <<< "$missing"
    ok "Brewfile: $(( total - n_missing - ${#cask_skip[@]} )) of $total entries installed or up to date"
    if [[ -d ~/Applications/1Password.app && ! -d /Applications/1Password.app ]]; then
      todo "1Password's browser extension wants the app in /Applications: during an admin window, drag ~/Applications/1Password.app there"
    fi
  fi
fi

# Clear Neovim caches/state for a clean reinstall (only with --clean flag)
if [[ "$CLEAN_CACHE" == true ]]; then
  echo "Cleaning Neovim cache and data..."
  rm -rf ~/.local/share/nvim ~/.local/state/nvim ~/.cache/nvim
fi

# ---------------------------------------------------------------------------
# Configs (always)
# ---------------------------------------------------------------------------
# Move whatever is at $1 out of the way
backup() {
  local dest="$1"
  if [[ -e "$dest" || -L "$dest" ]]; then
    mv "$dest" "$dest.pre-dotfiles-$STAMP"
    echo "  moved existing $dest aside"
    (( MOVED_ASIDE++ ))
  fi
}

# Symlink a repo path into place. For files edited by hand.
# Usage: link_config <repo_path> <dest>
link_config() {
  local src="$DOTFILES_DIR/$1"
  local dest="$2"
  mkdir -p "$(dirname "$dest")"
  if [[ -L "$dest" && "$(readlink "$dest")" == "$src" ]]; then
    return
  fi
  backup "$dest"
  echo "Linking $src -> $dest"
  ln -s "$src" "$dest" && (( LINKED++ ))
}

# Copy a repo file into place with __HOME__ replaced by $HOME. For files that apps
# rewrite themselves (a symlink would get replaced) or that need absolute paths.
# Usage: render_config <repo_path> <dest> [--if-missing]
render_config() {
  local src="$DOTFILES_DIR/$1"
  local dest="$2"
  mkdir -p "$(dirname "$dest")"
  if [[ "$3" == "--if-missing" && -e "$dest" ]]; then
    echo "Keeping existing $dest"
    return
  fi
  # Byte-exact (keeps a missing trailing newline), so sync.sh round-trips cleanly
  local tmp=$(mktemp)
  sed "s#__HOME__#$HOME#g" "$src" > "$tmp"
  if [[ -f "$dest" && ! -L "$dest" ]] && cmp -s "$tmp" "$dest"; then
    rm -f "$tmp"
    return
  fi
  if [[ -f "$dest" && ! -L "$dest" ]]; then
    todo "${dest/#$HOME/~} had changes not in the repo (probably made by the app). The repo version was applied;
      yours is saved as ${dest/#$HOME/~}.pre-dotfiles-$STAMP. To keep them: copy it back, run ./sync.sh, commit."
  fi
  backup "$dest"
  echo "Rendering $src -> $dest"
  mv "$tmp" "$dest" && (( RENDERED++ ))
  [[ -x "$src" ]] && chmod +x "$dest" || chmod 644 "$dest"
}

# Editors, shell, terminal
link_config "nvim" "$HOME/.config/nvim"
link_config "dotfiles/zshrc" "$HOME/.zshrc"
link_config "ghostty" "$HOME/.config/ghostty"
link_config "zellij" "$HOME/.config/zellij"
link_config "starship/starship.toml" "$HOME/.config/starship.toml"
link_config "worktrunk/config.toml" "$HOME/.config/worktrunk/config.toml"
link_config "herdr/config.toml" "$HOME/.config/herdr/config.toml"
link_config "herdr/auto-title.env" "$HOME/.config/herdr-auto-title/config.env"
link_config "herdr/new-worktree.sh" "$HOME/.config/herdr/new-worktree.sh"
link_config "herdr/dev-stack" "$HOME/.config/herdr/dev-stack"
link_config "herdr/dev-stack-fmt" "$HOME/.config/herdr/dev-stack-fmt"
link_config "herdr/dev-browser" "$HOME/.config/herdr/dev-browser"
link_config "herdr/refresh-client" "$HOME/.config/herdr/refresh-client"
link_config "herdr/plugins/dev-servers/dev-servers" "$HOME/.config/herdr/dev-servers"
link_config "herdr/worktrees" "$HOME/.config/herdr/worktrees"
link_config "herdr/open-paths" "$HOME/.config/herdr/open-paths"
link_config "herdr/fit-stack" "$HOME/.config/herdr/fit-stack"
# herdr-app: keys and popup mods linked; settings.json rendered once, since the app rewrites it
link_config "herdr-app/keys.json" "$HOME/.config/herdr-app/keys.json"
render_config "herdr-app/settings.json" "$HOME/.config/herdr-app/settings.json" --if-missing
# Hide herdr-app's bottom status bar (kept with the layout's clicks; needs the app running)
if command -v herdr-app >/dev/null && herdr-app status >/dev/null 2>&1; then herdr-app do layout.hide --id status >/dev/null
else todo "Open Herdr, then run: herdr-app do layout.hide --id status   (hides its bottom bar)"; fi
for m in "$DOTFILES_DIR"/herdr-app/mods/*/; do m=${m%/}; link_config "herdr-app/mods/${m##*/}" "$HOME/.config/herdr-app/mods/${m##*/}"; done

# Claude Code
link_config "agents/global/AGENTS.md" "$HOME/.claude/CLAUDE.md"
link_config "agents/global/AGENTS.md" "$HOME/.codex/AGENTS.md"
link_config "agents/personal/AGENTS.md" "$HOME/Repos/personal/AGENTS.md"
link_config "agents/work/AGENTS.md" "$HOME/Repos/work/AGENTS.md"
link_config "agents/personal/AGENTS.md" "$HOME/scratch/AGENTS.md"
touch "$HOME/Repos/personal/.codex-root" "$HOME/Repos/work/.codex-root"  # Codex reads AGENTS.md from here down
link_config "claude/statusline.sh" "$HOME/.claude/statusline.sh"
link_config "claude/turn-timer.sh" "$HOME/.claude/turn-timer.sh"
link_config "claude/hooks/herdr-agent-state.sh" "$HOME/.claude/hooks/herdr-agent-state.sh"
link_config "claude/hooks/allow-personal-deploys.py" "$HOME/.claude/hooks/allow-personal-deploys.py"
link_config "claude/hooks/blocked-fetch-hint.py" "$HOME/.claude/hooks/blocked-fetch-hint.py"
link_config "claude/hooks/usage-guard.sh" "$HOME/.claude/hooks/usage-guard.sh"
link_config "claude/hooks/fork-to-herdr-space.py" "$HOME/.claude/hooks/fork-to-herdr-space.py"
link_config "claude/hooks/hc-bg-agents.py" "$HOME/.claude/hooks/hc-bg-agents.py"
link_config "claude/agents/codex-run.md" "$HOME/.claude/agents/codex-run.md"
render_config "claude/settings.json" "$HOME/.claude/settings.json"

# Codex
link_config "codex/herdr-agent-state.sh" "$HOME/.codex/herdr-agent-state.sh"
link_config "codex/rules/default.rules" "$HOME/.codex/rules/default.rules"
render_config "codex/hooks.json" "$HOME/.codex/hooks.json"
render_config "codex/config.base.toml" "$HOME/.codex/config.toml" --if-missing

# Cursor
link_config "cursor/herdr-agent-state.sh" "$HOME/.cursor/herdr-agent-state.sh"
render_config "cursor/hooks.json" "$HOME/.cursor/hooks.json"
# Cursor reads folder AGENTS.md files and ~/.claude/skills itself, but not ~/.claude/CLAUDE.md:
# give it the global instructions as an always-on user rule (only Cursor reads .cursor/rules).
mkdir -p "$HOME/.cursor/rules"
{ printf -- '---\ndescription: Global instructions (dev-setup agents/global/AGENTS.md)\nalwaysApply: true\n---\n\n'
  cat "$DOTFILES_DIR/agents/global/AGENTS.md"; } > "$HOME/.cursor/rules/global.mdc"
# Cursor CLI rewrites cli-config.json (temp file + rename), so merge the status line into it, not link it.
# A timed-out render is not retried until the session changes: give a slow (busy Mac) start room.
CCFG="$HOME/.cursor/cli-config.json"
[[ -s "$CCFG" ]] || echo '{"version":1}' > "$CCFG"
command -v jq >/dev/null && jq --arg c "/usr/bin/env STATUSLINE_AGENT=cursor $HOME/.claude/statusline.sh" \
  '.statusLine = {type: "command", command: $c, timeoutMs: 10000}' "$CCFG" > "$CCFG.tmp" && mv "$CCFG.tmp" "$CCFG"
rm -f "$CCFG.tmp"

# Statuslines
link_config "ccstatusline/settings.json" "$HOME/.config/ccstatusline/settings.json"
link_config "cxstatusline/render.sh" "$HOME/.config/cxstatusline/render.sh"
link_config "bin/cxstatusline" "$HOME/.local/bin/cxstatusline"

# Git and SSH (host aliases only; keys never live in this repo)
link_config "git/gitconfig" "$HOME/.gitconfig"
link_config "git/gitconfig-personal" "$HOME/.gitconfig.personal"
link_config "git/gitconfig-work" "$HOME/.gitconfig.work"
link_config "bin/gh" "$HOME/.local/bin/gh"  # gh picks the GitHub account by folder
# terminal-browser shim: `action` works with a long home path and in herdr-app panes
link_config "bin/terminal-browser" "$HOME/.local/bin/terminal-browser"
link_config "bin/terminal-browser-agent" "$HOME/.local/bin/terminal-browser-agent"
if ! git config --file ~/.gitconfig.local user.email &>/dev/null; then
  todo "Set your work git email: git config --file ~/.gitconfig.local user.email you@company.com"
fi
mkdir -p ~/.ssh && chmod 700 ~/.ssh
render_config "ssh/config" "$HOME/.ssh/config"
chmod 600 ~/.ssh/config

# Editors (macOS paths)
for editor in "vscode:Code" "cursor:Cursor"; do
  user_dir="$HOME/Library/Application Support/${editor#*:}/User"
  link_config "${editor%%:*}/User/settings.json" "$user_dir/settings.json"
  link_config "${editor%%:*}/User/keybindings.json" "$user_dir/keybindings.json"
  [[ -d "$DOTFILES_DIR/${editor%%:*}/User/snippets" ]] && link_config "${editor%%:*}/User/snippets" "$user_dir/snippets"
done

# Own skills (third-party ones are installed by --extras)
link_config "skills/web-preview" "$HOME/.agents/skills/web-preview"
link_config "skills/web-preview" "$HOME/.claude/skills/web-preview"
link_config "skills/pre-pr" "$HOME/.claude/skills/pre-pr"
link_config "skills/pr" "$HOME/.claude/skills/pr"
link_config "skills/blocked-fetch" "$HOME/.claude/skills/blocked-fetch"
link_config "skills/blocked-fetch" "$HOME/.agents/skills/blocked-fetch"
link_config "skills/notes" "$HOME/.claude/skills/notes"
link_config "skills/notes" "$HOME/.agents/skills/notes"
link_config "codex/skills/claude-skill" "$HOME/.codex/skills/claude-skill"

# ---------------------------------------------------------------------------
# --extras: things installed through each tool's own CLI. Every step is skipped
# when it's already done or its tool is missing, so re-running is cheap.
# ---------------------------------------------------------------------------
if [[ "$INSTALL_EXTRAS" == true ]]; then
  echo "Installing extras..."
  [[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv)"
  export PATH="$HOME/.local/bin:$PATH"

  # Agent CLIs (official installers)
  if command -v claude >/dev/null; then skipped "Claude Code CLI"
  else extra "Claude Code CLI" "curl -fsSL https://claude.ai/install.sh | bash" bash -c 'curl -fsSL https://claude.ai/install.sh | bash'; fi
  if command -v cursor-agent >/dev/null; then skipped "Cursor CLI"
  else extra "Cursor CLI" "curl -fsS https://cursor.com/install | bash" bash -c 'curl -fsS https://cursor.com/install | bash'; fi

  # Codex CLI comes as cxstatusline's patched build + wrapper (~/.local/bin/codex)
  if ! command -v cxstatusline >/dev/null; then
    failed "Codex CLI" "cxstatusline is missing (Brewfile npm entry, needs node): npm install -g cxstatusline, then re-run --extras"
  elif grep -qs cxstatusline-wrapper ~/.local/bin/codex; then
    skipped "Codex CLI (cxstatusline)"
  else
    extra "Codex CLI (cxstatusline install)" "cxstatusline install -y; 'cxstatusline doctor' explains what's wrong" cxstatusline install -y
  fi
  # Ignore app-bundled alphas, which have no statusline prebuilt.
  extra "Codex stable updates" "cxstatusline policy set stable-minors" cxstatusline policy set stable-minors

  # Editor extensions
  for editor in "code:vscode:VS Code" "cursor:cursor:Cursor"; do
    cli="${editor%%:*}"; rest="${editor#*:}"; list="${rest%%:*}"; label="${rest#*:}"
    if ! command -v "$cli" >/dev/null; then
      failed "$label extensions" "$label isn't installed (or its '$cli' command isn't on PATH); install it, then re-run --extras"
      continue
    fi
    installed="${(L)$("$cli" --list-extensions 2>/dev/null)}"
    n_have=0; n_new=0
    while read -r ext; do
      [[ -z "$ext" ]] && continue
      grep -qixF "$ext" "$DOTFILES_DIR/local-extensions.txt" && continue
      if [[ "$installed" == *"${(L)ext}"* ]]; then (( n_have++ )); continue; fi
      # Listed one by one only when they fail; successes are summed up below
      extra "$label extension $ext" "$cli --install-extension $ext (it may not exist in ${label}'s extension store)" \
        "$cli" --install-extension "$ext" && { DONE[-1]=(); (( n_new++ )); }
    done < "$DOTFILES_DIR/$list/extensions.txt"
    (( n_new > 0 )) && ok "$label: $n_new extensions installed"
    (( n_have > 0 )) && skipped "$n_have $label extensions"
  done

  # Claude Code plugins: marketplaces + plugins listed in claude/settings.json
  if command -v claude >/dev/null; then
    have_markets="$(claude plugin marketplace list 2>/dev/null)"
    have_plugins="$(claude plugin list 2>/dev/null)"
    python3 -c "
import json, os, sys
s = json.load(open(sys.argv[1]))
# a github repo, or this repo's own marketplace (its mods), from wherever it is checked out
markets = [m['source'].get('repo') or sys.argv[2] for m in s.get('extraKnownMarketplaces', {}).values()]
if any(p.endswith('@claude-plugins-official') for p in s.get('enabledPlugins', {})):
    markets.insert(0, 'anthropics/claude-plugins-official')
for m in dict.fromkeys(markets): print('marketplace', m)
for p, on in s.get('enabledPlugins', {}).items():
    if on: print('plugin', p)" "$DOTFILES_DIR/claude/settings.json" "$DOTFILES_DIR" | while read -r kind name; do
      if [[ "$kind" == marketplace && "$have_markets" == *"$name"* ]]; then
        skipped "Claude marketplace $name"
      elif [[ "$kind" == plugin && "$have_plugins" == *"$name"* ]]; then
        skipped "Claude plugin $name"
      elif [[ "$kind" == marketplace ]]; then
        extra "Claude marketplace $name" "claude plugin marketplace add $name" claude plugin marketplace add "$name"
      else
        extra "Claude plugin $name" "claude plugin install $name (run 'claude' once and /login first if it asks)" claude plugin install "$name"
      fi
    done
  fi

  # Third-party agent skills (source + name per line)
  if command -v npx >/dev/null; then
    while read -r source skill; do
      [[ -z "$source" ]] && continue
      if [[ -e "$HOME/.agents/skills/$skill" ]]; then skipped "skill $skill"; continue; fi
      extra "skill $skill ($source)" "npx skills add $source -g -s $skill -a '*'" \
        npx -y skills add "$source" -g -y -s "$skill" -a '*'
    done < "$DOTFILES_DIR/skills/third-party.txt"
  fi

  # terminal-browser's own agent skills/config
  command -v terminal-browser >/dev/null \
    && extra "terminal-browser setup" "terminal-browser setup (run it by hand to see its prompts)" terminal-browser setup

  # herdr plugin
  if command -v herdr >/dev/null; then
    if herdr plugin list 2>/dev/null | grep -q auto-title; then skipped "herdr Auto Title plugin"
    else extra "herdr Auto Title plugin" "herdr plugin install kryptamine/herdr-auto-title --yes (needs 'go' from the Brewfile)" \
      herdr plugin install kryptamine/herdr-auto-title --yes; fi
    if herdr plugin list 2>/dev/null | grep -q dev-servers; then skipped "herdr Dev servers plugin"
    else extra "herdr Dev servers plugin" "herdr plugin link herdr/plugins/dev-servers" \
      herdr plugin link "$DOTFILES_DIR/herdr/plugins/dev-servers"; fi
    if herdr plugin list 2>/dev/null | grep -q keep-awake; then skipped "herdr Keep awake plugin"
    else extra "herdr Keep awake plugin" "herdr plugin link herdr/plugins/keep-awake" \
      herdr plugin link "$DOTFILES_DIR/herdr/plugins/keep-awake"; fi
  fi

  # Xcode from the App Store isn't the active developer dir until selected (admin prompt)
  if [[ -d /Applications/Xcode.app && "$(xcode-select -p 2>/dev/null)" != /Applications/Xcode.app/* ]]; then
    echo "  Selecting Xcode and accepting its licence (admin prompt)..."
    if sudo xcode-select -s /Applications/Xcode.app/Contents/Developer && sudo xcodebuild -license accept; then
      ok "Xcode selected as developer directory"
    else
      failed "select Xcode" "Get admin (Company Portal -> Promote user to Admin), then: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer && sudo xcodebuild -license accept"
    fi
  fi
  # Xcode claims .py, .json, .yaml… on install: hand them to Cursor
  [[ -d /Applications/Xcode.app ]] && swift "$DOTFILES_DIR/scripts/no-xcode-defaults.swift" >/dev/null && ok "code files open in Cursor, not Xcode"

  # Macchiato: own fork, built from source (needs Xcode)
  app_dir=/Applications; [[ -w /Applications && -z "${DEV_SETUP_USER_APPDIR:-}" ]] || app_dir="$HOME/Applications"
  if [[ -d /Applications/Macchiato.app || -d ~/Applications/Macchiato.app ]]; then
    skipped "Macchiato"
  elif xcodebuild -version &>/dev/null; then
    src="$HOME/Repos/personal/Macchiato"
    if clone_repo "$src" git@github-chrisrawstone:ChrisRawstone/Macchiato.git ChrisRawstone/Macchiato "${MACCHIATO_REPO:-}"; then
      extra "build Macchiato" "Open ~/Repos/personal/Macchiato/Macchiato.xcodeproj in Xcode and build (Xcode may need to finish installing components)" \
        xcodebuild -project "$src/Macchiato.xcodeproj" -scheme Macchiato -configuration Release \
        -destination 'platform=macOS,arch=arm64' SYMROOT="$src/build" build \
      && extra "install Macchiato" "ditto ~/Repos/personal/Macchiato/build/Release/Macchiato.app $app_dir/Macchiato.app" \
        ditto "$src/build/Release/Macchiato.app" "$app_dir/Macchiato.app"
    fi
  else
    todo "Macchiato needs Xcode: once Xcode is installed (App Store), re-run './init_script.sh --extras'. Or unzip Macchiato.app.zip from the backup"
  fi

  # AgentsCompare: own VS Code/Cursor extension (not on the Marketplace), built from source
  ac_targets=()
  for cli in code cursor; do
    command -v "$cli" >/dev/null || continue
    if "$cli" --list-extensions 2>/dev/null | grep -qix chrisrawstone.agentscompare; then skipped "AgentsCompare in $cli"
    else ac_targets+=("$cli"); fi
  done
  if [[ ${#ac_targets[@]} -gt 0 && -n "${SKIP_AGENTSCOMPARE:-}" ]]; then
    skipped "AgentsCompare (SKIP_AGENTSCOMPARE set)"
  elif [[ ${#ac_targets[@]} -gt 0 ]]; then
    ac="$HOME/Repos/personal/AgentsCompare"
    if clone_repo "$ac" git@github-chrisrawstone:ChrisRawstone/AgentsCompare.git ChrisRawstone/AgentsCompare "${AGENTSCOMPARE_REPO:-}" \
       && extra "build AgentsCompare" "cd ~/Repos/personal/AgentsCompare && npm ci && npm run package" \
            bash -c "cd '$ac' && npm ci --no-audit --no-fund && npm run package"; then
      vsix=$(ls -t "$ac"/agentscompare-*.vsix 2>/dev/null | head -1)
      for cli in "${ac_targets[@]}"; do
        extra "AgentsCompare in $cli" "$cli --install-extension $vsix" "$cli" --install-extension "$vsix"
      done
    fi
  fi

  # Azure CLI extensions
  if command -v az >/dev/null; then
    have="$(az extension list --query '[].name' -o tsv 2>/dev/null)"
    while read -r ext; do
      [[ -z "$ext" ]] && continue
      if [[ "$have" == *"$ext"* ]]; then skipped "az extension $ext"; continue; fi
      extra "az extension $ext" "az extension add --name $ext" az extension add --name "$ext" --yes
    done < "$DOTFILES_DIR/azure-cli-extensions.txt"
  fi
fi

# ---------------------------------------------------------------------------
# Recap
# ---------------------------------------------------------------------------
(( LINKED + RENDERED > 0 )) && ok "Configs: $LINKED linked, $RENDERED rendered"
(( MOVED_ASIDE > 0 )) && ok "$MOVED_ASIDE existing files moved aside as *.pre-dotfiles-$STAMP"

# Sign-ins only you can do, for what's actually installed
logins=()
command -v claude >/dev/null && logins+=("Claude Code: run 'claude', then /login")
[[ -d /Applications/Claude.app ]] && logins+=("Claude app")
[[ -d /Applications/ChatGPT.app ]] && logins+=("ChatGPT app (also signs in Codex)")
[[ -d /Applications/Cursor.app ]] && logins+=("Cursor")
[[ -d /Applications/1Password.app ]] && logins+=("1Password (Secret Key, or 'Set up another device' from your phone)")
[[ -d "/Applications/Google Chrome.app" ]] && logins+=("Chrome (turn on sync)")
[[ -d /Applications/Notion.app ]] && logins+=("Notion")
command -v gh >/dev/null && ! gh auth status &>/dev/null && logins+=("GitHub CLI: gh auth login")
command -v az >/dev/null && ! az account show &>/dev/null && logins+=("Azure CLI: az login")
# Only after an install run: the script can't tell whether an app is already signed in
if [[ "$INSTALL_BREW" == true || "$INSTALL_EXTRAS" == true ]] && (( ${#logins[@]} > 0 )); then
  signin="Sign in (skip any you already did):"
  for l in "${logins[@]}"; do signin+=$'\n      - '"$l"; done
  todo "$signin"
fi

echo
echo "=================================== Recap ==================================="
if (( ${#DONE[@]} > 0 )); then
  echo "Done (${#DONE[@]}):"
  for d in "${DONE[@]}"; do echo "  ✓ $d"; done
else
  echo "Nothing to do: everything was already in place."
fi
if (( ${#SKIPPED[@]} > 0 )); then
  echo "Already there, skipped (${#SKIPPED[@]}):"
  echo "  ${(j:, :)SKIPPED}" | fold -s -w 78 | sed '2,$s/^/  /'
fi
if (( ${#FAILED[@]} > 0 )); then
  echo "FAILED (${#FAILED[@]}):"
  for f in "${FAILED[@]}"; do
    echo "  ✗ ${f%%$'\t'*}"
    echo "      fix: ${f#*$'\t'}"
  done
fi
if (( ${#TODO[@]} > 0 )); then
  echo "Needs you (${#TODO[@]}):"
  for t in "${TODO[@]}"; do echo "  → $t"; done
fi
[[ "$INSTALL_EXTRAS" != true ]] && echo "Tip: --extras installs editor extensions, agent CLIs, plugins, skills and own apps."
echo "Full log: $LOG"
echo "Everything is safe to re-run: './init_script.sh --all' only redoes what's missing."
echo "============================================================================="

if (( ${#FAILED[@]} > 0 )); then
  echo "Finished with ${#FAILED[@]} failure(s). Fix them (see above) and re-run."
  exit 1
fi
echo "Setup complete! Open a new terminal (or run 'source ~/.zshrc')."
