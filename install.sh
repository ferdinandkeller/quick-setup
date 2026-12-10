#!/bin/bash
# Quick Setup: unattended macOS developer environment
set -uo pipefail

DOTFILES_REPO="https://github.com/ferdinandkeller/dotfiles.git"
DOTFILES_DIR="$HOME/dotfiles"

# Apps pinned to the Dock, in order. Finder is always first and Trash always last.
# Missing apps are skipped.
DOCK_APPS=(
  "/System/Applications/System Settings.app"
  "/Applications/Tailscale.app"
  "/Applications/Ghostty.app"
  "/Applications/Rex.app"
  "/Applications/1Password.app"
  "/Applications/Claude.app"
  "/Applications/Google Chrome.app"
  "/System/Applications/Mail.app"
  "/System/Applications/Calendar.app"
  "/Applications/Visual Studio Code.app"
  "/Applications/Docker.app"
  "/Applications/DataGrip.app"
  "/Applications/Slack.app"
  "/Applications/Notion.app"
  "/System/Applications/Stickies.app"
)


log() { printf '\n\033[1;34m==> %s\033[0m\n' "$1"; }

# ---------------------------------------------------------------------------
# sudo: ask once up front, then keep the session alive for the whole run
# ---------------------------------------------------------------------------
log "Requesting administrator access (the only prompt of the run)"
sudo -v
# Homebrew and some cask installers call sudo throughout: refresh the cached credentials every
# 50s, and stop once this script is gone (even if killed before the EXIT trap can run)
while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done 2>/dev/null &
SUDO_KEEPALIVE_PID=$!
trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null' EXIT

# ---------------------------------------------------------------------------
# Homebrew
# ---------------------------------------------------------------------------
log "Installing Homebrew"
if [ ! -x /opt/homebrew/bin/brew ]; then
  NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
# enable brew in current shell manually
eval "$(/opt/homebrew/bin/brew shellenv)"

log "Installing CLI tools"
brew install \
  sevenzip zstd ffmpeg libmagic x264 x265 xz gmp gnupg wget tree-sitter \
  git gh jj stow just mise \
  zellij zoxide \
  neovim helix bat gcc fzf ripgrep fd httpie yq \
  dockutil

log "Installing apps"
brew install --cask \
  font-jetbrains-mono-nerd-font 1password 1password-cli ghostty visual-studio-code \
  docker-desktop google-chrome claude claude-code datagrip slack notion tailscale-app rex-app gcloud-cli

# Umbra has no Homebrew cask: install the latest DMG from its Sparkle update feed
log "Installing Umbra"
if [ ! -d /Applications/Umbra.app ]; then
  UMBRA_TMP=$(mktemp -d)
  UMBRA_URL=$(curl -fsSL https://replay-umbra-distribution.s3.amazonaws.com/changelog.xml \
    | grep -oE 'url="[^"]+\.dmg"' | head -1 | cut -d'"' -f2)
  curl -fsSL "$UMBRA_URL" -o "$UMBRA_TMP/Umbra.dmg"
  hdiutil attach -nobrowse -readonly -mountpoint "$UMBRA_TMP/mnt" "$UMBRA_TMP/Umbra.dmg" -quiet
  cp -R "$UMBRA_TMP/mnt/Umbra.app" /Applications/
  hdiutil detach "$UMBRA_TMP/mnt" -quiet
  rm -rf "$UMBRA_TMP"
fi

# ---------------------------------------------------------------------------
# Oh My Zsh: runs BEFORE stow so it won't overwrite .zshrc
# ---------------------------------------------------------------------------
log "Installing Oh My Zsh"
if [ ! -d "$HOME/.oh-my-zsh" ]; then
  RUNZSH=no CHSH=no KEEP_ZSHRC=yes \
    sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
fi

# ---------------------------------------------------------------------------
# Dotfiles: existing files are moved to a backup folder, then stow links
# ---------------------------------------------------------------------------
log "Installing dotfiles"
if [ -d "$DOTFILES_DIR/.git" ]; then
  git -C "$DOTFILES_DIR" pull --ff-only
else
  git clone "$DOTFILES_REPO" "$DOTFILES_DIR"
fi

cd "$DOTFILES_DIR"
# stow adopt handles conflicts by pulling the host's version
stow --adopt --no-folding --target="$HOME" .
# restore allows going back to the initial version we wanted
git restore .

# ---------------------------------------------------------------------------
# LazyVim (only if no nvim config exists yet, e.g. from your dotfiles)
# ---------------------------------------------------------------------------
log "Installing LazyVim"
if [ ! -e "$HOME/.config/nvim" ]; then
  git clone https://github.com/LazyVim/starter "$HOME/.config/nvim"
  rm -rf "$HOME/.config/nvim/.git"
fi

# ---------------------------------------------------------------------------
# macOS settings
# ---------------------------------------------------------------------------
log "Configuring macOS"
osascript -e 'tell application "System Settings" to quit' 2>/dev/null

# --- Dock ---
# keep the Dock visible
defaults write com.apple.dock autohide -bool false
defaults write com.apple.dock orientation -string "left"
# no suggested & recent apps
defaults write com.apple.dock show-recents -bool false
# don't reorder Spaces by recent use
defaults write com.apple.dock mru-spaces -bool false
defaults write com.apple.dock minimize-to-application -bool true
defaults write com.apple.dock tilesize -int 60
# icons grow under the cursor
defaults write com.apple.dock magnification -bool true
defaults write com.apple.dock largesize -int 70

dockutil --remove all --no-restart
for app in "${DOCK_APPS[@]}"; do
  [ -d "$app" ] && dockutil --add "$app" --no-restart
done
# Downloads: shown as a folder icon, opens as a grid, newest first
dockutil --add "$HOME/Downloads" --section others \
  --view grid --display folder --sort dateadded --no-restart

# --- Don't restore the previous session ---
# don't reopen windows at login
defaults write com.apple.loginwindow TALLogoutSavesState -bool false
defaults write com.apple.loginwindow LoginwindowLaunchesRelaunchApps -bool false
# close windows when quitting an app
defaults write NSGlobalDomain NSQuitAlwaysKeepsWindows -bool false

# --- Finder ---
# show files extensions
defaults write com.apple.finder AppleShowAllExtensions -bool true
# column view
defaults write com.apple.finder FXPreferredViewStyle -string "clmv"
 # no grouping
defaults write com.apple.finder FXPreferredGroupBy -string "None"
# sort by name
defaults write com.apple.finder FXArrangeGroupViewBy -string "Name"
# search current folder instead of "This Mac"
defaults write com.apple.finder FXDefaultSearchScope -string "SCcf"
# hide confirmation window when changing file extension
defaults write com.apple.finder FXEnableExtensionChangeWarning -bool false
# new windows open in ~
defaults write com.apple.finder NewWindowTarget -string "PfHm"
# no .DS_Store on network drives or usb drives
defaults write com.apple.desktopservices DSDontWriteNetworkStores -bool true
defaults write com.apple.desktopservices DSDontWriteUSBStores -bool true

killall Dock Finder SystemUIServer 2>/dev/null

# launch Umbra once so it lives in the menu bar, ready to pick wallpapers
open -a Umbra

# ---------------------------------------------------------------------------
# yuzu-home: cloned over SSH, so 1Password's SSH agent must be serving keys first
# ---------------------------------------------------------------------------
log "Cloning yuzu-home"
if [ ! -d "$HOME/Documents/yuzu-home" ]; then
  export SSH_AUTH_SOCK="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
  open -a 1Password
  echo "Sign in to 1Password and turn on its SSH agent (Settings > Developer) to continue."
  until ssh-add -l >/dev/null 2>&1; do sleep 5; done
  # a new machine doesn't know GitHub's host key yet
  GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=accept-new" \
    jj git clone --colocate git@github.com:yuzu-hr/yuzu-home.git "$HOME/Documents/yuzu-home" \
    && (cd "$HOME/Documents/yuzu-home" && mise trust && mise install --locked)
fi

log "Done! You should probably log out and back in."
