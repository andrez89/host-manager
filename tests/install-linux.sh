#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_DIR=$(mktemp -d)
trap '"/bin/rm" -rf -- "$TEMP_DIR"' EXIT
FAKE_BIN="$TEMP_DIR/bin"
LOG="$TEMP_DIR/commands.log"
mkdir -p "$FAKE_BIN"
export INSTALL_TEST_LOG="$LOG"
export XDG_CURRENT_DESKTOP=TestDesktop

cat >"$FAKE_BIN/sudo" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == -v ]]; then exit 0; fi
exec "$@"
EOF
cat >"$FAKE_BIN/dpkg-query" <<'EOF'
#!/usr/bin/env bash
echo installed
EOF
cat >"$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
echo "apt-get $*" >>"$INSTALL_TEST_LOG"
EOF
cat >"$FAKE_BIN/install" <<'EOF'
#!/usr/bin/env bash
echo "install $*" >>"$INSTALL_TEST_LOG"
source_file="$2"
case "$*" in
    *"/usr/local/share/applications/it.local.host-manager.desktop")
        cat "$source_file" >>"$INSTALL_TEST_LOG"
        ;;
esac
EOF
cat >"$FAKE_BIN/rm" <<'EOF'
#!/usr/bin/env bash
echo "rm $*" >>"$INSTALL_TEST_LOG"
for path in "$@"; do
    if [[ "$path" == /tmp/tmp.* ]]; then exec /bin/rm "$@"; fi
done
EOF
cat >"$FAKE_BIN/cargo" <<'EOF'
#!/usr/bin/env bash
echo 'cargo 1.84.0'
EOF
cat >"$FAKE_BIN/rustc" <<'EOF'
#!/usr/bin/env bash
echo 'rustc 1.84.0'
EOF
chmod +x "$FAKE_BIN"/*

export PATH="$FAKE_BIN:$PATH"
binary="$TEMP_DIR/host_manager"
: >"$binary"
chmod +x "$binary"

"$PROJECT_DIR/install-linux.sh" "$binary"
! grep -qE '^apt-get ' "$LOG"
grep -qE '^install .* /usr/local/bin/host_manager$' "$LOG"
grep -qE '^install .* /usr/local/share/pixmaps/host-manager.svg$' "$LOG"
grep -qE '^install .* /usr/local/share/applications/it.local.host-manager.desktop$' "$LOG"
grep -q '^Icon=/usr/local/share/pixmaps/host-manager.svg$' "$LOG"

: >"$LOG"
if "$PROJECT_DIR/install-linux.sh" >"$TEMP_DIR/out" 2>"$TEMP_DIR/err"; then
    echo "Expected an old Rust toolchain to be rejected." >&2
    exit 1
fi
grep -q 'Rust 1.90 or newer is required' "$TEMP_DIR/err"
! grep -qE '^apt-get ' "$LOG"

cat >"$FAKE_BIN/gnome-extensions" <<'EOF'
#!/usr/bin/env bash
echo "gnome-extensions $*" >>"$INSTALL_TEST_LOG"
if [[ "${1:-}" == list ]]; then exit 0; fi
EOF
cat >"$FAKE_BIN/gnome-shell" <<'EOF'
#!/usr/bin/env bash
echo 'GNOME Shell 50.1'
EOF
cat >"$FAKE_BIN/curl" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *extension-info* ]]; then
    echo '{"download_url":"/download-extension.zip"}'
else
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == -o ]]; then : >"$2"; exit 0; fi
        shift
    done
fi
EOF
chmod +x "$FAKE_BIN/gnome-extensions" "$FAKE_BIN/gnome-shell" "$FAKE_BIN/curl"
export XDG_CURRENT_DESKTOP=GNOME
: >"$LOG"
"$PROJECT_DIR/install-linux.sh" "$binary"
grep -q 'gnome-extensions install --force' "$LOG"
grep -q 'gnome-extensions enable appindicatorsupport@rgcjonas.gmail.com' "$LOG"

export XDG_CURRENT_DESKTOP=TestDesktop

: >"$LOG"
"$PROJECT_DIR/install-linux.sh" uninstall
grep -qE '^rm .* /usr/local/bin/host_manager /usr/local/share/applications/it.local.host-manager.desktop /usr/local/share/pixmaps/host-manager.svg$' "$LOG"
! grep -qE '^apt-get ' "$LOG"
! grep -q '^gnome-extensions ' "$LOG"

echo "Installer command tests passed."
