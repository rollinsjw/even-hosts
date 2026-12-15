#!/bin/zsh
# Installs (or updates) Even Hosts from source.
#
#   curl -fsSL https://raw.githubusercontent.com/rollinsjw/even-hosts/main/install.sh | zsh
#
# Clones the repo to ~/Library/Application Support/Even Hosts/src, builds it with the Swift
# toolchain from Xcode or the Command Line Tools, and installs ~/Applications/Even Hosts.app.
#   --uninstall   quit and delete the app (hosts you set up keep running; remove them in the menu first)
set -euo pipefail

repo="https://github.com/rollinsjw/even-hosts.git"
source_dir="$HOME/Library/Application Support/Even Hosts/src"
app="$HOME/Applications/Even Hosts.app"

say() { print -P "%F{cyan}==>%f $*"; }
die() { print -P "%F{red}error:%f $*" >&2; exit 1; }

if [[ "${1:-}" == "--uninstall" ]]; then
  pkill -x EvenHosts 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/io.github.rollinsjw.even-hosts.manager.plist"
  rm -rf "$app" "${source_dir:h}"
  say "Removed Even Hosts. Hosts already set up are still LaunchAgents in ~/Library/LaunchAgents (io.github.rollinsjw.even-hosts.host.*)."
  exit 0
fi

[[ "$(uname -s)" == "Darwin" ]] || die "Even Hosts is a macOS app."
macos_major=$(sw_vers -productVersion | cut -d. -f1)
(( macos_major >= 15 )) || die "Even Hosts needs macOS 15 or later (this is $(sw_vers -productVersion))."

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
  say "Installing the Command Line Tools (needed to build). Finish the dialog, then run this again."
  xcode-select --install 2>/dev/null || true
  exit 1
fi
command -v git >/dev/null 2>&1 || die "git is missing."

if [[ -d "$source_dir/.git" ]]; then
  say "Updating source in $source_dir"
  git -C "$source_dir" pull --ff-only --quiet
else
  say "Downloading source to $source_dir"
  mkdir -p "${source_dir:h}"
  git clone --quiet --depth 1 "$repo" "$source_dir"
fi

say "Building (the first build takes a minute)"
"$source_dir/build.sh" --open

if ! zsh -lic 'whence -p even-terminal' >/dev/null 2>&1; then
  print
  say "Even Hosts is installed, but even-terminal isn't on your PATH yet. Install it with:"
  print "    npm install -g @evenrealities/even-terminal"
fi
say "Done. Look for the glasses icon in the menu bar."
