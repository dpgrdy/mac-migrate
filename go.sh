#!/usr/bin/env bash
# Mac M1 migration bootstrap — run with:
#   bash <(curl -fsSL https://raw.githubusercontent.com/dpgrdy/mac-migrate/master/go.sh)
#
# Three interactive prompts:
#   1. gh auth login → browser OAuth
#   2. age decrypt password (the one you set on Windows)
#   3. sudo password (for /etc/hosts entry)

set -uo pipefail

step() { printf "\n\033[1;36m═══ %s ═══\033[0m\n" "$*"; }
ok()   { printf "  \033[1;32m✓\033[0m %s\n" "$*"; }
warn() { printf "  \033[1;33m!\033[0m %s\n" "$*"; }
err()  { printf "  \033[1;31m✗\033[0m %s\n" "$*"; }

[ "$(uname)" = "Darwin" ] || { err "macOS only"; exit 1; }
[ "$(uname -m)" = "arm64" ] && ok "Apple Silicon detected" || warn "Not arm64 — script assumes M1, some installs may differ"

# ─── 1. Homebrew ───────────────────────────────────────────────
step "1/9 Homebrew"
if ! command -v brew &>/dev/null; then
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  eval "$(/opt/homebrew/bin/brew shellenv)"
  echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile
else
  ok "brew already present"
fi

# ─── 2. Core tools ─────────────────────────────────────────────
step "2/9 Core tools (brew)"
brew install age jq gh git node python@3.13 go rust shellcheck prettier pipx 2>/dev/null
brew install --cask docker 2>/dev/null
ok "brew installs done"

step "    Python linters via pipx"
pipx ensurepath &>/dev/null
export PATH="$HOME/.local/bin:$PATH"
pipx install ruff 2>/dev/null
pipx install mypy 2>/dev/null
pipx install uv 2>/dev/null
ok "ruff/mypy/uv installed"

step "    Global npm packages"
npm install -g @anthropic-ai/claude-code eslint typescript pnpm 2>/dev/null
ok "npm globals installed"

# ─── 3. GitHub auth ────────────────────────────────────────────
step "3/9 GitHub auth"
if ! gh auth status &>/dev/null; then
  echo "  Opening browser for GitHub OAuth — accept the device code"
  gh auth login -h github.com -p https -w
else
  ok "gh already authenticated"
fi

# ─── 4. Clone config repos ─────────────────────────────────────
step "4/9 Cloning dotfiles + secrets bundle"
rm -rf ~/migration ~/sec-tmp 2>/dev/null
gh repo clone dpgrdy/dotfiles-claude ~/migration
gh repo clone dpgrdy/migration-secrets ~/sec-tmp
ok "cloned"

# ─── 5. Lay out dotfiles ───────────────────────────────────────
step "5/9 Layout: ~/.claude + ~/.codex + ~/Documents/all-claude"
mkdir -p ~/.claude ~/.codex ~/Documents/all-claude
cp -R ~/migration/claude/. ~/.claude/
cp -R ~/migration/codex/. ~/.codex/
cp -R ~/migration/all-claude/. ~/Documents/all-claude/
find ~/.claude/hooks -name "*.sh" -exec chmod +x {} \;
ok "dotfiles placed"

# ─── 6. Decrypt secrets ────────────────────────────────────────
step "6/9 Decrypting secrets bundle"
echo "  Enter the age password you set on Windows:"
mkdir -p ~/restore
if age -d ~/sec-tmp/secrets.tar.gz.age | tar -xz -C ~/restore; then
  ok "decrypted to ~/restore/sb/"
else
  err "decrypt failed. Check the password and re-run this step:"
  echo "    age -d ~/sec-tmp/secrets.tar.gz.age | tar -xz -C ~/restore"
  exit 1
fi

# SSH keys
mkdir -p ~/.ssh && chmod 700 ~/.ssh
cp ~/restore/sb/ssh/id_ed25519     ~/.ssh/
cp ~/restore/sb/ssh/id_ed25519.pub ~/.ssh/
cp ~/restore/sb/ssh/known_hosts    ~/.ssh/
[ -f ~/restore/sb/ssh/id_ed25519.old-disk ] && cp ~/restore/sb/ssh/id_ed25519.old-disk ~/.ssh/id_ed25519_olddisk
chmod 600 ~/.ssh/id_ed25519 ~/.ssh/id_ed25519_olddisk 2>/dev/null
ok "SSH keys placed"

# MCP into ~/.claude.json (Mac side has it from Claude Code login)
if [ -f ~/.claude.json ]; then
  jq --argjson m "$(cat ~/restore/sb/mcp/from-claude-json.json)" \
    '.mcpServers = $m' ~/.claude.json > /tmp/cj.json && mv /tmp/cj.json ~/.claude.json
  ok "MCP servers merged into ~/.claude.json"
else
  warn "~/.claude.json missing — open Claude Code once, then re-run this script"
fi

# all-claude workspace secrets
cp ~/restore/sb/mcp/all-claude-mcp.json      ~/Documents/all-claude/.mcp.json
cp ~/restore/sb/mcp/all-claude-settings.json ~/Documents/all-claude/settings.json
cp ~/restore/sb/mcp/SECRETS.md               ~/Documents/all-claude/SECRETS.md

# CLI auth
mkdir -p ~/.config/gh ~/.docker
cp ~/restore/sb/cli-auth/gh-hosts.yml     ~/.config/gh/hosts.yml
cp ~/restore/sb/cli-auth/docker-config.json ~/.docker/config.json
ok "MCP keys + gh + docker auth placed"

# /etc/hosts (needs sudo)
if ! grep -q "teleraptor.org" /etc/hosts; then
  echo "  Sudo password needed to add hosts entry:"
  sudo sh -c "cat $HOME/restore/sb/hosts-entry.txt >> /etc/hosts" && ok "hosts entry added"
fi

# ─── 7. Clone projects ─────────────────────────────────────────
step "7/9 Cloning 6 projects"
mkdir -p ~/projects
cd ~/projects
for repo in price-monitor uniqualizator barcelona-realtor-kit franchise-parser club-system savbot; do
  if [ -d "$repo" ]; then
    ok "$repo already cloned"
  else
    gh repo clone "dpgrdy/$repo" && ok "$repo"
  fi
done

# ─── 8. Distribute .env files ──────────────────────────────────
step "8/9 Distributing .env files"
cp -R ~/restore/sb/envs/barcelona-realtor-kit/. ~/projects/barcelona-realtor-kit/
[ -f ~/restore/sb/envs/parsehub/.env ]    && cp ~/restore/sb/envs/parsehub/.env    ~/projects/franchise-parser/.env
[ -f ~/restore/sb/envs/club-system/.env ] && cp ~/restore/sb/envs/club-system/.env ~/projects/club-system/.env
[ -f ~/restore/sb/envs/savbot/.env ]      && cp ~/restore/sb/envs/savbot/.env      ~/projects/savbot/.env
ok "local .env files placed"

# Pull .env for uniqualizator and price-monitor from VPS
echo "  Testing SSH to 31.220.15.166 (мониторинг цен + уникализатор VPS)..."
if ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes root@31.220.15.166 "true" 2>/dev/null; then
  scp root@31.220.15.166:/opt/uniqualizator/.env ~/projects/uniqualizator/.env 2>/dev/null && ok "uniqualizator .env pulled from VPS"
  scp root@31.220.15.166:/opt/price-monitor/.env ~/projects/price-monitor/.env 2>/dev/null && ok "price-monitor .env pulled from VPS"
else
  warn "VPS SSH not yet working — pull these later:"
  echo "    scp root@31.220.15.166:/opt/uniqualizator/.env ~/projects/uniqualizator/.env"
  echo "    scp root@31.220.15.166:/opt/price-monitor/.env ~/projects/price-monitor/.env"
fi

# ─── 9. Install dependencies ───────────────────────────────────
step "9/9 Installing project dependencies (this is the long one)"
for p in ~/projects/*/; do
  name=$(basename "$p")
  cd "$p"
  printf "\n  \033[1;34m▸ %s\033[0m\n" "$name"
  if [ -f package.json ]; then
    if command -v pnpm &>/dev/null && [ -f pnpm-lock.yaml ]; then
      pnpm install 2>&1 | tail -2
    else
      npm install 2>&1 | tail -2
    fi
  fi
  [ -f pyproject.toml ] && uv sync 2>&1 | tail -2
  [ -f Cargo.toml ] && cargo build 2>&1 | tail -2
  [ -f go.mod ] && go mod download 2>&1 | tail -2
done

# ─── Done ──────────────────────────────────────────────────────
step "DONE"
ok "All steps finished"
echo ""
echo "What to verify:"
echo "  • claude              # launch Claude Code in any project"
echo "  • gh auth status      # should show dpgrdy"
echo "  • ssh root@31.220.15.166 \"docker ps | head\""
echo "  • cd ~/projects/price-monitor && uv run pytest -x"
echo ""
echo "Cleanup when verified working:"
echo "  rm -rf ~/sec-tmp ~/restore ~/migration"
echo "  gh repo delete dpgrdy/migration-secrets --yes   # encrypted bundle no longer needed"
echo ""
echo "Side note: uniqualizator-worker-1/2 was in restart loop when I stopped mesh."
echo "Check logs after setup:  ssh root@31.220.15.166 \"docker logs --tail 100 uniqualizator-worker-1\""
