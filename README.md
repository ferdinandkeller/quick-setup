# Quick Setup

Set up a freshly installed Mac with the following command:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/ferdinandkeller/quick-setup/HEAD/install.sh)"
```

What it does:

1. Asks a few questions up front: whether to configure git for you (strongly recommended, then your name and email), whether to install a dark mode wallpaper manager (Umbra), and whether to track changes to your config files with git
2. Installs all required tooling, and does very light macOS configuration (mostly adding said apps to the dock)
3. Turns on Tailscale's "Block incoming connections" (shields up) for additional security
4. If it configures git, asks you to chose two SSH keys from 1Password: one to authenticate to GitHub, and one to sign commits. Otherwise, the dotfiles come without their owner's git identity, signing key and 1Password agent config, for you to set up

Re-run it any time to change your name, email or SSH keys.
