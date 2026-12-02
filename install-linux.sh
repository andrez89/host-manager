#!/usr/bin/env bash
set -Eeuo pipefail

readonly PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly APP_ID="it.local.host-manager"
readonly APP_BINARY="host_manager"
readonly ICON_NAME="host-manager"
readonly PREFIX="/usr/local"
readonly BIN_PATH="$PREFIX/bin/$APP_BINARY"
readonly DESKTOP_PATH="$PREFIX/share/applications/$APP_ID.desktop"
readonly ICON_PATH="$PREFIX/share/pixmaps/$ICON_NAME.svg"
DESKTOP_TMP=""

cleanup() {
    [[ -z "$DESKTOP_TMP" ]] || rm -f -- "$DESKTOP_TMP"
}
trap cleanup EXIT

usage() {
    cat <<EOF
Usage:
  $0 [path-to-executable]  Install Host Manager (builds a release by default)
  $0 uninstall             Remove Host Manager; shared APT packages are kept
EOF
}

run_root() {
    if (( EUID == 0 )); then
        "$@"
    else
        sudo "$@"
    fi
}

require_privileges() {
    if (( EUID != 0 )); then
        command -v sudo >/dev/null 2>&1 || {
            echo "Error: sudo is required for a system-wide installation." >&2
            exit 1
        }
        sudo -v
    fi
}

check_distro() {
    [[ -r /etc/os-release ]] || {
        echo "Error: cannot identify the Linux distribution." >&2
        exit 1
    }
    # shellcheck disable=SC1091
    . /etc/os-release
    case "${ID:-}" in
        ubuntu|debian) ;;
        *)
            echo "Error: this installer supports Ubuntu and Debian only." >&2
            exit 1
            ;;
    esac
    command -v apt-get >/dev/null 2>&1 || {
        echo "Error: apt-get is required on Ubuntu and Debian." >&2
        exit 1
    }
}

ensure_packages() {
    local packages=(libgtk-4-1)
    local missing=()
    local package candidate
    if [[ "$1" == build ]]; then
        packages+=(build-essential pkg-config libgtk-4-dev)
        for package in cargo rustc; do
            if command -v "$package" >/dev/null 2>&1; then
                check_rust_tool_version "$package"
            else
                packages+=("$package")
            fi
        done
    fi
    for package in "${packages[@]}"; do
        if ! dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null | grep -qx installed; then
            missing+=("$package")
        fi
    done
    if (( ${#missing[@]} )); then
        run_root apt-get update
        for package in "${missing[@]}"; do
            if [[ "$package" == cargo || "$package" == rustc ]]; then
                candidate=$(apt-cache policy "$package" | awk '/Candidate:/ { print $2; exit }')
                if ! rust_version_supported "$candidate"; then
                    echo "Error: APT candidate for $package is '$candidate'; Rust 1.90 or newer is required." >&2
                    exit 1
                fi
            fi
        done
        run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}"
    fi

    if [[ "$1" == build ]]; then
        check_rust_version
    fi
}

rust_version_supported() {
    local version="$1" major minor
    version=${version#*:}
    [[ "$version" =~ ^([0-9]+)\.([0-9]+) ]] || return 1
    major=${BASH_REMATCH[1]}
    minor=${BASH_REMATCH[2]}
    (( major > 1 || (major == 1 && minor >= 90) ))
}

check_rust_tool_version() {
    local tool="$1" version
    version=$("$tool" --version | awk '{print $2}')
    if ! rust_version_supported "$version"; then
        echo "Error: Rust 1.90 or newer is required; found $tool $version." >&2
        exit 1
    fi
}

check_rust_version() {
    local tool
    for tool in rustc cargo; do
        command -v "$tool" >/dev/null 2>&1 || {
            echo "Error: $tool is missing; install Rust 1.90 or newer and retry." >&2
            exit 1
        }
        check_rust_tool_version "$tool"
    done
}

is_gnome_session() {
    [[ ":${XDG_CURRENT_DESKTOP:-}:" == *":GNOME:"* ]]
}

gnome_tray_enabled() {
    gnome-extensions list --enabled 2>/dev/null | grep -Fxq 'appindicatorsupport@rgcjonas.gmail.com'
}

install_gnome_tray_extension() {
    is_gnome_session || return 0
    if ! command -v gnome-extensions >/dev/null 2>&1; then
        echo "Warning: gnome-extensions is missing; Host Manager will still be installed without GNOME tray setup." >&2
        return 0
    fi
    gnome_tray_enabled && return 0
    local shell_version download zip
    shell_version=$(gnome-shell --version 2>/dev/null | sed -n 's/.* \([0-9][0-9]*\)\..*/\1/p')
    if [[ -z "$shell_version" ]] || ! command -v curl >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
        echo "Warning: GNOME tray extension could not be prepared; Host Manager will still be installed." >&2
        return 0
    fi
    download=$(curl -fsSL "https://extensions.gnome.org/extension-info/?uuid=appindicatorsupport%40rgcjonas.gmail.com&shell_version=$shell_version" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("download_url", ""))' 2>/dev/null) || download=""
    if [[ -z "$download" ]]; then
        echo "Warning: no compatible GNOME tray extension was found; Host Manager will still be installed." >&2
        return 0
    fi
    zip=$(mktemp --suffix=.zip)
    if curl -fsSL "https://extensions.gnome.org$download" -o "$zip" && gnome-extensions install --force "$zip" >/dev/null 2>&1 && gnome-extensions enable appindicatorsupport@rgcjonas.gmail.com >/dev/null 2>&1; then
        echo "GNOME tray support enabled for this user. On Wayland, it may appear after the next login."
    else
        echo "Warning: GNOME tray extension could not be enabled; Host Manager will still be installed." >&2
    fi
    rm -f -- "$zip"
}

install_app() {
    local source_binary="${1:-}"

    check_distro
    require_privileges
    if [[ -n "$source_binary" ]]; then
        [[ -f "$source_binary" && -x "$source_binary" ]] || {
            echo "Error: executable not found or not executable: $source_binary" >&2
            exit 1
        }
        ensure_packages runtime
    else
        [[ -f "$PROJECT_DIR/Cargo.toml" ]] || {
            echo "Error: run without an argument from a project checkout, or pass a compiled executable." >&2
            exit 1
        }
        ensure_packages build
        (cd "$PROJECT_DIR" && cargo build --locked --release)
        source_binary="$PROJECT_DIR/target/release/$APP_BINARY"
    fi

    install_gnome_tray_extension

    [[ -f "$source_binary" && -x "$source_binary" ]] || {
        echo "Error: compiled executable not found or not executable: $source_binary" >&2
        exit 1
    }

    DESKTOP_TMP=$(mktemp)
    cat >"$DESKTOP_TMP" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=Host Manager
Comment=Manage blocked websites in the system hosts file
Exec=$BIN_PATH
Icon=$ICON_PATH
Terminal=false
Categories=Utility;System;
StartupNotify=true
EOF

    run_root install -Dm755 "$source_binary" "$BIN_PATH"
    run_root install -Dm644 "$PROJECT_DIR/assets/$ICON_NAME.svg" "$ICON_PATH"
    run_root install -Dm644 "$DESKTOP_TMP" "$DESKTOP_PATH"
    echo "Host Manager installed. It should now appear in the Applications menu."
}

uninstall_app() {
    require_privileges
    run_root rm -f -- "$BIN_PATH" "$DESKTOP_PATH" "$ICON_PATH"
    echo "Host Manager removed. Shared APT packages were left installed."
}

case "${1:-}" in
    uninstall)
        (( $# == 1 )) || { usage >&2; exit 2; }
        uninstall_app
        ;;
    -h|--help)
        (( $# == 1 )) || { usage >&2; exit 2; }
        usage
        ;;
    *)
        (( $# <= 1 )) || { usage >&2; exit 2; }
        install_app "${1:-}"
        ;;
esac
