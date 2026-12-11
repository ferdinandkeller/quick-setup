#!/bin/bash
# shellcheck disable=SC2088  # "~/..." in messages is display text
# Quick Setup: macOS developer environment
#
# Made for a freshly set up Mac. Asks a few questions up front, installs everything unattended
# (including a copy of the dotfiles repo in ~/dotfiles, linked with stow), then, unless you configure
# git yourself, writes your name, email and GitHub SSH keys (picked in 1Password) straight into that
# copy: it's yours from then on.
# Re-running is how you change your name, email or keys.
#
# Written for macOS's /bin/bash 3.2: no associative arrays, no ${var,,}, no mapfile.
set -uo pipefail

DOTFILES_REPO="https://github.com/ferdinandkeller/dotfiles.git"
DOTFILES_DIR="$HOME/dotfiles"

YUZU_HOME_REPO="git@github.com:yuzu-hr/yuzu-home.git"
YUZU_HOME_DIR="$HOME/Documents/yuzu-home"

OP_AGENT_SOCK="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
TAILSCALE="/Applications/Tailscale.app/Contents/MacOS/Tailscale"
# 1Password vaults that belong to one person (the default vault of personal and business accounts)
PERSONAL_VAULTS='^(Private|Personal|Employee)$'

# Apps pinned to the Dock, in order. Finder is always first and Trash always last.
# Missing apps are skipped.
DOCK_APPS=(
  "/System/Applications/System Settings.app"
  "/Applications/1Password.app"
  "/Applications/Tailscale.app"
  "/Applications/Ghostty.app"
  "/Applications/Rex.app"
  "/Applications/Claude.app"
  "/Applications/Google Chrome.app"
  "/System/Applications/Mail.app"
  "/System/Applications/Calendar.app"
  "/Applications/Visual Studio Code.app"
  "/Applications/Docker.app"
  "/Applications/UTM.app"
  "/Applications/DataGrip.app"
  "/Applications/Slack.app"
  "/Applications/Notion.app"
  "/System/Applications/Stickies.app"
)

# Homebrew: never stop to ask "Do you want to proceed with the installation?".
# NONINTERACTIVE only covers Homebrew's own installer; HOMEBREW_NO_ASK covers `brew install`.
export NONINTERACTIVE=1
export HOMEBREW_NO_ASK=1
export HOMEBREW_NO_ENV_HINTS=1
unset HOMEBREW_ASK

# ---------------------------------------------------------------------------
# helpers: every prompt reads from the terminal, so the script also works when piped from curl
# ---------------------------------------------------------------------------
TTY=/dev/tty
log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$1"; }
info() { printf '    %s\n' "$1"; }
warn() { printf '\033[1;33m    ! %s\033[0m\n' "$1"; }

# ask VAR "Question" [default] [example]: non-empty answer stored in VAR
ask() {
  local __var=$1 __prompt=$2 __default=${3-} __example=${4-} __reply
  while true; do
    if [ -n "$__default" ]; then
      printf '%s [%s]: ' "$__prompt" "$__default" >"$TTY"
    elif [ -n "$__example" ]; then
      printf '%s (e.g. %s): ' "$__prompt" "$__example" >"$TTY"
    else
      printf '%s: ' "$__prompt" >"$TTY"
    fi
    IFS= read -r __reply <"$TTY" || __reply=""
    __reply=${__reply:-$__default}
    [ -n "$__reply" ] && break
    printf '    (an answer is needed)\n' >"$TTY"
  done
  printf -v "$__var" '%s' "$__reply"
}

# ask_yn "Question" y|n: returns 0 for yes
ask_yn() {
  local prompt=$1 default=${2:-y} hint reply
  if [ "$default" = y ]; then hint="Y/n"; else hint="y/N"; fi
  while true; do
    printf '%s [%s]: ' "$prompt" "$hint" >"$TTY"
    IFS= read -r reply <"$TTY" || reply=""
    reply=$(printf '%s' "${reply:-$default}" | tr '[:upper:]' '[:lower:]')
    case "$reply" in
      y|yes) return 0 ;;
      n|no)  return 1 ;;
    esac
  done
}

# wait_until "what we wait for" command...: polls the command; Enter skips (returns 1)
wait_until() {
  local msg=$1 __key
  shift
  "$@" >/dev/null 2>&1 && return 0
  printf '    %s\n    (waiting... press Enter to skip)\n' "$msg" >"$TTY"
  until "$@" >/dev/null 2>&1; do
    if read -r -t 3 __key <"$TTY"; then return 1; fi
  done
  return 0
}

# escape a value for a TOML basic string
toml_str() { printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"; }

# ===========================================================================
# 1. Questions (the only input needed until the end)
# ===========================================================================
log "A few questions first"

CONFIGURE_GIT=0 FULL_NAME="" EMAIL=""
ask_yn "Configure git for you: name, email and GitHub SSH keys from 1Password? (strongly recommended)" y && CONFIGURE_GIT=1

if [ "$CONFIGURE_GIT" = 1 ]; then
  # if git is already set up on this Mac, offer its name and email as the defaults.
  # (only ask git if the Command Line Tools exist: on a fresh Mac, /usr/bin/git pops up an install dialog)
  CURRENT_NAME="" CURRENT_EMAIL=""
  if xcode-select -p >/dev/null 2>&1 && [ -e "$HOME/.gitconfig" ]; then
    CURRENT_NAME=$(git config --global user.name 2>/dev/null || true)
    CURRENT_EMAIL=$(git config --global user.email 2>/dev/null || true)
  fi

  ask FULL_NAME "Full name" "$CURRENT_NAME" "John Doe"

  ask EMAIL "GitHub email" "$CURRENT_EMAIL" "john.doe@example.com"
fi

INSTALL_UMBRA=0
ask_yn "Install a dark mode wallpaper manager?" y && INSTALL_UMBRA=1

IS_YUZU=0
ask_yn "Are you part of Yuzu?" y && IS_YUZU=1

# only for a new copy of the dotfiles: an existing ~/dotfiles is left as it is
VERSION_DOTFILES=0
if [ ! -d "$DOTFILES_DIR" ]; then
  ask_yn "Track the changes you make to your config files (~/dotfiles) with git?" y && VERSION_DOTFILES=1
fi

# ===========================================================================
# 2. Administrator password: asked once, then handed to sudo for the installs
#    Homebrew and its installers call `sudo -A` when SUDO_ASKPASS is set, so they never prompt.
#    The askpass helper reads the password from a named pipe, fed by a background loop that holds
#    it in memory: it is never written to disk.
# ===========================================================================
if ! groups | grep -qw admin; then
  warn "Your account is not an administrator on this Mac: ask IT to make it one, then re-run."
  exit 1
fi
for attempt in 1 2 3; do
  printf 'Requesting admin access (for installing applications). Mac password: ' >"$TTY"
  IFS= read -r -s SUDO_PASSWORD <"$TTY" || SUDO_PASSWORD=""
  printf '\n' >"$TTY"
  printf '%s\n' "$SUDO_PASSWORD" | sudo -S -k -v -p '' 2>/dev/null && break
  warn "That password didn't work."
  [ "$attempt" = 3 ] && exit 1
done

ASKPASS_DIR=$(mktemp -d)
mkfifo -m 600 "$ASKPASS_DIR/password"
# each write blocks until a reader opens the pipe: one password per askpass call
( while :; do printf '%s\n' "$SUDO_PASSWORD" >"$ASKPASS_DIR/password"; done ) 2>/dev/null &
ASKPASS_FEEDER=$!
unset SUDO_PASSWORD
printf '#!/bin/sh\ncat "%s/password"\n' "$ASKPASS_DIR" >"$ASKPASS_DIR/askpass"
chmod 700 "$ASKPASS_DIR/askpass"
export SUDO_ASKPASS="$ASKPASS_DIR/askpass"

stop_askpass() {
  kill "$ASKPASS_FEEDER" 2>/dev/null
  rm -rf "$ASKPASS_DIR"
  unset SUDO_ASKPASS
  sudo -k 2>/dev/null
}
trap stop_askpass EXIT
trap 'exit 130' INT TERM HUP

log "Thanks${FULL_NAME:+, $FULL_NAME}. Installing everything now: no more questions until the end."

# ===========================================================================
# 3. Homebrew and apps
# ===========================================================================
log "Installing Homebrew"
if [ ! -x /opt/homebrew/bin/brew ]; then
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
# enable brew in current shell manually
eval "$(/opt/homebrew/bin/brew shellenv)"

log "Installing CLI tools"
brew install \
  sevenzip zstd ffmpeg libmagic x264 x265 xz gmp gnupg wget tree-sitter \
  git gh jj stow just mise jq \
  zellij zoxide \
  neovim helix bat gcc fzf ripgrep fd httpie yq \
  dockutil

log "Installing apps"
brew install --cask \
  font-jetbrains-mono-nerd-font 1password 1password-cli ghostty visual-studio-code \
  docker-desktop google-chrome claude claude-code datagrip slack notion tailscale-app rex-app gcloud-cli utm

# Umbra has no Homebrew cask: install the latest DMG from its Sparkle update feed
if [ "$INSTALL_UMBRA" = 1 ] && [ ! -d /Applications/Umbra.app ]; then
  log "Installing Umbra (dark mode wallpaper manager)"
  UMBRA_TMP=$(mktemp -d)
  UMBRA_URL=$(curl -fsSL https://replay-umbra-distribution.s3.amazonaws.com/changelog.xml \
    | grep -oE 'url="[^"]+\.dmg"' | head -1 | cut -d'"' -f2)
  curl -fsSL "$UMBRA_URL" -o "$UMBRA_TMP/Umbra.dmg"
  hdiutil attach -nobrowse -readonly -mountpoint "$UMBRA_TMP/mnt" "$UMBRA_TMP/Umbra.dmg" -quiet
  cp -R "$UMBRA_TMP/mnt/Umbra.app" /Applications/
  hdiutil detach "$UMBRA_TMP/mnt" -quiet
  rm -rf "$UMBRA_TMP"
fi

# nothing below needs admin rights: stop handing out the password
stop_askpass

# ===========================================================================
# 4. Dotfiles: a copy of the dotfiles repo in ~/dotfiles (made once, then yours), linked into ~
#    with stow. Your name, email and keys are written into it at the end.
# ===========================================================================
log "Installing dotfiles"

if [ ! -d "$DOTFILES_DIR" ]; then
  git clone "$DOTFILES_REPO" "$DOTFILES_DIR"

  # a new copy is cut from the dotfiles repo: keep its history only if asked, never its remote
  if [ "$VERSION_DOTFILES" = 1 ]; then
    git -C "$DOTFILES_DIR" remote remove origin
  else
    rm -rf "$DOTFILES_DIR/.git"
  fi

  # configuring git yourself: drop the dotfiles owner's identity, signing and 1Password keys,
  # before stow links them (without agent.toml, 1Password's agent offers all your personal keys)
  if [ "$CONFIGURE_GIT" = 0 ]; then
    git config --file "$DOTFILES_DIR/.gitconfig" --remove-section user
    git config --file "$DOTFILES_DIR/.gitconfig" --unset commit.gpgsign
    git config --file "$DOTFILES_DIR/.gitconfig" --unset tag.gpgsign
    for key in user.name user.email signing.behavior signing.backend signing.key; do
      JJ_CONFIG="$DOTFILES_DIR/.config/jj/config.toml" jj config unset --user "$key"
    done
    rm -f "$DOTFILES_DIR/.config/1Password/ssh/agent.toml"
  fi
fi

# files in the way of the dotfiles go to the Trash (listed at the end)
TRASHED=""
while IFS= read -r rel; do
  case "$rel" in README* | LICENSE* | COPYING | .gitignore) continue ;; esac  # stow doesn't link these
  if { [ -e "$HOME/$rel" ] || [ -L "$HOME/$rel" ]; } && [ ! "$HOME/$rel" -ef "$DOTFILES_DIR/$rel" ]; then
    trash "$HOME/$rel" && TRASHED="$TRASHED ~/$rel"
  fi
done < <(cd "$DOTFILES_DIR" && find . -type f ! -path './.git/*' | sed 's|^\./||')
stow --no-folding --dir="$DOTFILES_DIR" --target="$HOME" .

# ===========================================================================
# 5. Oh My Zsh: after the dotfiles, so it finds their .zshrc and keeps it
# ===========================================================================
log "Installing Oh My Zsh"
if [ ! -d "$HOME/.oh-my-zsh" ]; then
  RUNZSH=no CHSH=no KEEP_ZSHRC=yes \
    sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
fi

# ===========================================================================
# 6. LazyVim (only if no nvim config exists yet, e.g. from your dotfiles)
# ===========================================================================
log "Installing LazyVim"
if [ ! -e "$HOME/.config/nvim" ]; then
  git clone https://github.com/LazyVim/starter "$HOME/.config/nvim"
  rm -rf "$HOME/.config/nvim/.git"
fi

# ===========================================================================
# 7. macOS settings
# ===========================================================================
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
# minimized windows shrink (scale effect) into the Dock next to Downloads, not into their app's icon
defaults write com.apple.dock minimize-to-application -bool false
defaults write com.apple.dock mineffect -string "scale"
defaults write com.apple.dock tilesize -int 60
# icons grow under the cursor
defaults write com.apple.dock magnification -bool true
defaults write com.apple.dock largesize -int 80

dockutil --remove all --no-restart
for app in "${DOCK_APPS[@]}"; do
  [ -d "$app" ] && dockutil --add "$app" --no-restart
done
# Downloads: shown as a folder icon, opens as a grid, newest first
dockutil --add "$HOME/Downloads" --section others \
  --view grid --display folder --sort dateadded --no-restart

# --- Desktop ---
# no widgets on the desktop
defaults write com.apple.WindowManager StandardHideWidgets -bool true
defaults write com.apple.WindowManager StageManagerHideWidgets -bool true
# icons hidden until you click the wallpaper, which moves windows aside and shows them
defaults write com.apple.WindowManager StandardHideDesktopIcons -bool true
defaults write com.apple.WindowManager HideDesktop -bool true
defaults write com.apple.WindowManager EnableStandardClickToShowDesktop -bool true
# View Options of the desktop (Cmd+J on it): no stacks, snap to grid, 64px icons, tight spacing.
# Written exactly as Finder saves them when set by hand: Finder discards the whole block on its
# next start if any key is missing (even the background color).
defaults write com.apple.finder DesktopViewSettings -dict-add GroupBy -string "None"
defaults write com.apple.finder DesktopViewSettings -dict-add IconViewSettings '<dict>
  <key>arrangeBy</key><string>grid</string>
  <key>iconSize</key><real>64</real>
  <key>gridSpacing</key><real>16</real>
  <key>gridOffsetX</key><real>0</real>
  <key>gridOffsetY</key><real>0</real>
  <key>textSize</key><real>12</real>
  <key>labelOnBottom</key><true/>
  <key>showIconPreview</key><true/>
  <key>showItemInfo</key><false/>
  <key>backgroundType</key><integer>0</integer>
  <key>backgroundColorRed</key><real>1</real>
  <key>backgroundColorGreen</key><real>1</real>
  <key>backgroundColorBlue</key><real>1</real>
  <key>viewOptionsVersion</key><integer>1</integer>
</dict>'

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
defaults write com.apple.finder StandardViewOptions -dict-add ColumnViewOptions '<dict>
  <key>ArrangeBy</key><string>dnam</string>
  <key>ColumnShowFolderArrow</key><true/>
  <key>ColumnShowIcons</key><true/>
  <key>ColumnWidth</key><integer>245</integer>
  <key>FontSize</key><integer>13</integer>
  <key>PreviewDisclosureState</key><true/>
  <key>ShowIconThumbnails</key><true/>
  <key>ShowPreview</key><true/>
</dict>'
# toolbar: the usual items, with "New Folder" and a space after back/forward
defaults write com.apple.finder "NSToolbar Configuration Browser" -dict-add "TB Item Identifiers" '<array>
  <string>com.apple.finder.BACK</string>
  <string>com.apple.finder.NFLD</string>
  <string>NSToolbarSpaceItem</string>
  <string>com.apple.finder.SWCH</string>
  <string>NSToolbarSpaceItem</string>
  <string>com.apple.finder.ARNG</string>
  <string>NSToolbarSpaceItem</string>
  <string>com.apple.finder.SHAR</string>
  <string>com.apple.finder.LABL</string>
  <string>com.apple.finder.ACTN</string>
  <string>NSToolbarSpaceItem</string>
  <string>com.apple.finder.SRCH</string>
</array>'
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
[ "$INSTALL_UMBRA" = 1 ] && open -a Umbra

# Chrome as default browser: macOS always asks to confirm this, in a dialog
open -a "Google Chrome" --args --make-default-browser
info "If macOS asks, confirm Chrome as your default browser."

# ===========================================================================
# 8. Tailscale: block incoming connections. Its CLI only answers once the app runs and macOS
#    allowed its VPN configuration; the setting is saved even before you log in.
# ===========================================================================
log "Configuring Tailscale"
open -a Tailscale
info "Open Tailscale and allow its VPN configuration when macOS asks (no need to log in yet)."
wait_until "Waiting for Tailscale..." "$TAILSCALE" set --shields-up=true \
  || warn "Skipped Tailscale: turn on \"Block incoming connections\" in its settings."

# ===========================================================================
# 9. 1Password: wait for the app (SSH agent) and the CLI integration
# ===========================================================================
log "Connecting 1Password"
export SSH_AUTH_SOCK="$OP_AGENT_SOCK"
# op finds out whether the CLI integration is on by reading 1Password's settings file, which macOS
# hides from the terminal until it is granted "Data shared by 1Password", and then only once the
# terminal restarts. This tells op directly, so it never reads that file.
export OP_BIOMETRIC_UNLOCK_ENABLED=true
open -a 1Password
info "In 1Password: sign in, then Settings > Developer, turn on:"
info "  - Use the SSH agent"
[ "$CONFIGURE_GIT" = 1 ] && info "  - Integrate with 1Password CLI"

# ssh-add exits 2 when no agent answers, 1 when the agent has no keys yet (fine for a new hire)
op_agent_running() { ssh-add -l >/dev/null 2>&1; [ $? -ne 2 ]; }
op_cli_ready() { op account list --format=json 2>/dev/null | jq -e 'length > 0' >/dev/null; }

# the CLI is only needed to pick the GitHub keys
OP_READY=1
wait_until "Waiting for the 1Password SSH agent..." op_agent_running || OP_READY=0
if [ "$OP_READY" = 1 ] && [ "$CONFIGURE_GIT" = 1 ]; then
  wait_until "Waiting for the 1Password CLI integration..." op_cli_ready || OP_READY=0
fi
if [ "$OP_READY" = 0 ]; then
  warn "Skipped 1Password. If it never connected: System Settings > Privacy & Security > Files and"
  warn "Folders, under your terminal turn on \"Data shared by 1Password\", quit and reopen the terminal,"
  warn "then re-run this script."
fi

# ===========================================================================
# 10. Pick the two GitHub keys in 1Password: one to authenticate, one to sign commits
# ===========================================================================
AUTH_ID="" AUTH_ACC="" AUTH_TITLE="" AUTH_PUB=""
SIGN_ID="" SIGN_ACC="" SIGN_TITLE="" SIGN_PUB=""

if [ "$OP_READY" = 1 ] && [ "$CONFIGURE_GIT" = 1 ]; then
  log "Choosing your GitHub SSH keys"
  info "1Password may ask you to approve the CLI (Touch ID)."
  OP_ACCOUNTS=$(op account list --format=json)

  # the SSH keys in the personal vault of every signed-in account (shared vaults hold servers' keys)
  KEYS='[]'
  for acc in $(jq -r '.[].account_uuid' <<<"$OP_ACCOUNTS"); do
    url=$(jq -r --arg a "$acc" '.[] | select(.account_uuid == $a) | .url' <<<"$OP_ACCOUNTS")
    items=$(op item list --categories "SSH Key" --account "$acc" --format=json 2>/dev/null)
    [ -z "$items" ] && items='[]'
    KEYS=$(jq -c --argjson add "$items" --arg acc "$acc" --arg url "$url" \
      --arg re "$PERSONAL_VAULTS" \
      '. + ($add | map(select(.vault.name | test($re))) | map({id, title, vault: .vault.name, account: $acc, account_url: $url}))' <<<"$KEYS")
  done

  # pick_account: sets PICKED_ACC (asks only if signed in to several accounts)
  pick_account() {
    local n i choice
    n=$(jq 'length' <<<"$OP_ACCOUNTS")
    if [ "$n" -le 1 ]; then PICKED_ACC=$(jq -r '.[0].account_uuid' <<<"$OP_ACCOUNTS"); return; fi
    echo "    Which 1Password account should hold the new key?"
    i=0
    while [ "$i" -lt "$n" ]; do
      printf '     %d) %s\n' $((i + 1)) "$(jq -r --argjson i "$i" '.[$i] | "\(.url)  (\(.email))"' <<<"$OP_ACCOUNTS")"
      i=$((i + 1))
    done
    while true; do
      ask choice "    Account" 1
      if [ "$choice" -ge 1 ] 2>/dev/null && [ "$choice" -le "$n" ]; then break; fi
    done
    PICKED_ACC=$(jq -r --argjson i $((choice - 1)) '.[$i].account_uuid' <<<"$OP_ACCOUNTS")
  }

  # create_key "Title": new ed25519 key in the account's private vault; sets PICKED_ID/PICKED_ACC
  create_key() {
    local title=$1 vaults vault json
    pick_account
    # the personal vault, which 1Password's SSH agent uses by default
    vaults=$(op vault list --account "$PICKED_ACC" --format=json 2>/dev/null || echo '[]')
    vault=$(jq -r --arg re "$PERSONAL_VAULTS" '[.[] | select(.name | test($re))][0].id // empty' <<<"$vaults")
    if ! json=$(op item create --category "SSH Key" --title "$title" --ssh-generate-key ed25519 \
        --account "$PICKED_ACC" ${vault:+--vault "$vault"} --format=json); then
      warn "Could not create the key in 1Password."
      return 1
    fi
    PICKED_ID=$(jq -r '.id' <<<"$json")
    KEYS=$(jq -c --argjson item "$json" --arg acc "$PICKED_ACC" \
      '. + [{id: $item.id, title: $item.title, vault: $item.vault.name, account: $acc, account_url: "new"}]' <<<"$KEYS")
  }

  # choose_key "authentication" "Title for a new key": sets PICKED_ID/PICKED_ACC/PICKED_TITLE
  choose_key() {
    local role=$1 new_title=$2 n i choice
    PICKED_ID="" PICKED_ACC="" PICKED_TITLE=""
    n=$(jq 'length' <<<"$KEYS")
    echo
    echo "    Which 1Password key should GitHub use for $role?"
    i=0
    while [ "$i" -lt "$n" ]; do
      printf '     %d) %s\n' $((i + 1)) \
        "$(jq -r --argjson i "$i" '.[$i] | "\(.title)  (\(.vault), \(.account_url))"' <<<"$KEYS")"
      i=$((i + 1))
    done
    echo "     n) Create a new key \"$new_title\""
    while true; do
      ask choice "    Choice"
      case "$choice" in
        n|N) create_key "$new_title" && break || continue ;;
        *)
          if [ "$choice" -ge 1 ] 2>/dev/null && [ "$choice" -le "$n" ]; then
            PICKED_ID=$(jq -r --argjson i $((choice - 1)) '.[$i].id' <<<"$KEYS")
            PICKED_ACC=$(jq -r --argjson i $((choice - 1)) '.[$i].account' <<<"$KEYS")
            break
          fi ;;
      esac
    done
    PICKED_TITLE=$(jq -r --arg id "$PICKED_ID" '.[] | select(.id == $id) | .title' <<<"$KEYS" | head -1)
  }

  op_pubkey() {
    op item get "$1" --account "$2" --format=json \
      | jq -r '[.fields[] | select(.id == "public_key" or ((.label // "") | ascii_downcase) == "public key") | .value][0] // empty'
  }
  # the account's display name, as 1Password's agent.toml refers to it (else its ID)
  op_account_name() {
    op account get --account "$1" --format=json 2>/dev/null | jq -r --arg id "$1" '.name // $id'
  }

  choose_key "authentication (push/pull)" "GitHub Authentication Key"
  AUTH_ID=$PICKED_ID AUTH_ACC=$PICKED_ACC AUTH_TITLE=$PICKED_TITLE
  choose_key "signing commits" "GitHub Signing Key"
  SIGN_ID=$PICKED_ID SIGN_ACC=$PICKED_ACC SIGN_TITLE=$PICKED_TITLE

  AUTH_PUB=$(op_pubkey "$AUTH_ID" "$AUTH_ACC")
  SIGN_PUB=$(op_pubkey "$SIGN_ID" "$SIGN_ACC")
  [ -z "$AUTH_PUB" ] && warn "Could not read the public key of \"$AUTH_TITLE\"."
  [ -z "$SIGN_PUB" ] && warn "Could not read the public key of \"$SIGN_TITLE\"."
fi

# ===========================================================================
# 11. Write your name, email and keys straight into the dotfiles clone (linked into ~)
# ===========================================================================
if [ "$CONFIGURE_GIT" = 1 ]; then
  log "Configuring git and 1Password for $FULL_NAME"

  GITCONFIG="$DOTFILES_DIR/.gitconfig"
  # the dotfiles also configure jj, a git-compatible tool: keep its identity in sync with git's
  export JJ_CONFIG="$DOTFILES_DIR/.config/jj/config.toml"  # `jj config set --user` writes there

  git config --file "$GITCONFIG" user.name "$FULL_NAME"
  git config --file "$GITCONFIG" user.email "$EMAIL"
  jj config set --user user.name "$FULL_NAME"
  jj config set --user user.email "$EMAIL"

  if [ -n "$SIGN_PUB" ]; then
    git config --file "$GITCONFIG" user.signingkey "$SIGN_PUB"
    git config --file "$GITCONFIG" commit.gpgsign true
    git config --file "$GITCONFIG" tag.gpgsign true
    jj config set --user signing.behavior own
    jj config set --user signing.backend ssh
    jj config set --user signing.key "$SIGN_PUB"
  else
    # no key picked: turn signing off rather than sign with the dotfiles owner's key
    git config --file "$GITCONFIG" --unset user.signingkey
    git config --file "$GITCONFIG" commit.gpgsign false
    git config --file "$GITCONFIG" tag.gpgsign false
    jj config unset --user signing.key 2>/dev/null
    jj config set --user signing.behavior drop
  fi
  unset JJ_CONFIG

  # 1Password agent: the GitHub keys first (servers stop after a few tries), then every other key
  if [ -n "$AUTH_PUB" ] && [ -n "$SIGN_PUB" ]; then
    {
      echo "[[ssh-keys]]"
      echo "item = \"$AUTH_ID\" # auth key"
      echo "account = $(toml_str "$(op_account_name "$AUTH_ACC")")"
      echo
      echo "[[ssh-keys]]"
      echo "item = \"$SIGN_ID\" # signing key"
      echo "account = $(toml_str "$(op_account_name "$SIGN_ACC")")"
      # the account holding the auth key first, then the others
      for acc in "$AUTH_ACC" $(jq -r --arg a "$AUTH_ACC" '.[] | select(.account_uuid != $a) | .account_uuid' <<<"$OP_ACCOUNTS"); do
        echo
        echo "[[ssh-keys]]"
        echo "account = $(toml_str "$(op_account_name "$acc")")"
      done
    } >"$DOTFILES_DIR/.config/1Password/ssh/agent.toml"
    printf '%s\n' "$AUTH_PUB" >"$DOTFILES_DIR/.ssh/public_keys/github_auth.pub"
    # link agent.toml if it's new: a copy made when you chose to configure git yourself has none
    stow --no-folding --dir="$DOTFILES_DIR" --target="$HOME" .
  fi
fi

# ===========================================================================
# 12. Add the keys to the GitHub account (needs a GitHub login with key-admin scopes)
# ===========================================================================
if [ -n "$AUTH_PUB" ] || [ -n "$SIGN_PUB" ]; then
  if ask_yn "Add these keys to your GitHub account now? (opens github.com to sign in)" y; then
    GH_SCOPES="admin:public_key,admin:ssh_signing_key"
    if gh auth status --hostname github.com >/dev/null 2>&1; then
      gh auth refresh --hostname github.com --scopes "$GH_SCOPES" <"$TTY"
    else
      gh auth login --hostname github.com --git-protocol ssh --skip-ssh-key --web --scopes "$GH_SCOPES" <"$TTY"
    fi

    # gh_add_key PUB TYPE ENDPOINT TITLE: skips keys GitHub already has
    gh_add_key() {
      local pub=$1 type=$2 endpoint=$3 title=$4 tmp
      [ -z "$pub" ] && return 0
      if gh api "$endpoint" --jq '.[].key' 2>/dev/null | grep -qF "$(printf '%s' "$pub" | cut -d' ' -f1,2)"; then
        info "GitHub already has your $type key."
        return 0
      fi
      tmp=$(mktemp)
      printf '%s\n' "$pub" >"$tmp"
      if gh ssh-key add "$tmp" --type "$type" --title "$title"; then
        info "Added your $type key to GitHub."
      else
        warn "Could not add the $type key: add it at https://github.com/settings/keys"
      fi
      rm -f "$tmp"
    }
    gh_add_key "$AUTH_PUB" authentication user/keys "1Password: $AUTH_TITLE"
    gh_add_key "$SIGN_PUB" signing user/ssh_signing_keys "1Password: $SIGN_TITLE"
  fi
fi

# ===========================================================================
# 13. yuzu-home (Yuzu only): cloned over SSH through 1Password's agent
# ===========================================================================
if [ "$IS_YUZU" = 1 ] && [ "$OP_READY" = 1 ] && [ ! -d "$YUZU_HOME_DIR" ]; then
  log "Cloning yuzu-home"
  # a new machine doesn't know GitHub's host key yet
  if GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=accept-new" \
    git clone "$YUZU_HOME_REPO" "$YUZU_HOME_DIR"; then
    (cd "$YUZU_HOME_DIR" && mise trust && mise install --locked)
  else
    warn "Clone failed: check that your authentication key is on GitHub and that you have access to yuzu-hr."
  fi
fi

# ===========================================================================
# Summary
# ===========================================================================
log "Done!"
if [ "$CONFIGURE_GIT" = 1 ]; then
  info "Name:    $FULL_NAME <$EMAIL>"
  info "Auth:    ${AUTH_TITLE:-unchanged}"
  info "Signing: ${SIGN_TITLE:-off}"
else
  info "Git:     not configured: set your name, email and keys in ~/.gitconfig and ~/.config/jj/config.toml"
fi
if [ -n "$TRASHED" ]; then
  warn "These files were in the way of the dotfiles and are now in the Trash (Cmd+Shift+. shows hidden files there):"
  for f in $TRASHED; do info "  $f"; done
fi

# keep in sync with the aliases in the dotfiles' .zshrc
log "Handy in the terminal (open a new one first)"
info "h / hc        go to ~/Documents/yuzu-home / and start Claude Code there"
info "c             claude (Claude Code)"
info "nv / hx       Neovim (LazyVim) / Helix"
info "ff            open the current folder in Finder"
info "j             just (run a project's recipes)"
info "k             kubectl"
info "z <dir>       jump to a folder you've visited (zoxide)"
info "Ctrl+R        search your command history (fzf)"
info "rg / fd       search file contents / file names (ripgrep, fd)"
info "bat           cat with syntax highlighting"
info "jq / yq       read and edit JSON / YAML and TOML"
info "http          send HTTP requests (httpie)"
info "gh            GitHub from the terminal: PRs, issues, ..."
info "zellij        split one terminal into panes and tabs"
info "mise          install the tools a project pins in its mise.toml"

log "Re-run this script any time to change your name, email or keys. You should probably log out and back in."
