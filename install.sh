#!/bin/bash
#
# bcmstat Installation Script
# Supports Raspberry Pi 5 and Pi 500
#
# Usage (prefer downloading first, then running — safer than piping to bash):
#   curl -fsSL https://raw.githubusercontent.com/pplovebobo/bcmstat/master/install.sh -o install.sh
#   bash install.sh
#
# One-liner (accepts the usual curl|bash trade-offs):
#   curl -fsSL https://raw.githubusercontent.com/pplovebobo/bcmstat/master/install.sh | bash
#

set -euo pipefail

REPO_RAW="https://raw.githubusercontent.com/pplovebobo/bcmstat/master"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Print colored output
print_status() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

cleanup() {
    if [ -n "${TMP_SCRIPT:-}" ] && [ -f "${TMP_SCRIPT}" ]; then
        rm -f "${TMP_SCRIPT}"
    fi
    if [ -n "${TMP_VERSION:-}" ] && [ -f "${TMP_VERSION}" ]; then
        rm -f "${TMP_VERSION}"
    fi
}
trap cleanup EXIT

# Check if running on Raspberry Pi
check_raspberry_pi() {
    if [ ! -f /proc/cpuinfo ] || ! grep -q "Raspberry Pi\|BCM" /proc/cpuinfo; then
        print_warning "This tool is designed for Raspberry Pi, but will attempt to install anyway."
    else
        print_status "Raspberry Pi detected. Proceeding with installation."
    fi
}

# Check Python installation
check_python() {
    if command -v python3 >/dev/null 2>&1; then
        PYTHON_CMD="python3"
        print_status "Python 3 found: $(python3 --version)"
    elif command -v python >/dev/null 2>&1; then
        PYTHON_CMD="python"
        print_status "Python found: $(python --version)"
    else
        print_error "Python is not installed. Please install Python and try again."
        exit 1
    fi
}

download_file() {
    local url="$1"
    local dest="$2"
    if command -v curl >/dev/null 2>&1; then
        # -f fail on HTTP errors, -S show errors, -L follow redirects, --proto-redir limit protocols
        curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 120 \
            "$url" -o "$dest"
    elif command -v wget >/dev/null 2>&1; then
        wget -q --https-only --timeout=15 -O "$dest" "$url"
    else
        print_error "Neither curl nor wget found. Please install one of them."
        exit 1
    fi
}

file_digest() {
    local file="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$file" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$file" | awk '{print $1}'
    elif command -v md5sum >/dev/null 2>&1; then
        md5sum "$file" | awk '{print $1}'
    elif command -v md5 >/dev/null 2>&1; then
        md5 -q "$file"
    else
        print_error "No sha256sum/md5sum available to verify download integrity."
        exit 1
    fi
}

verify_download() {
    local script_file="$1"
    local version_file="$2"

    if [ ! -s "$script_file" ]; then
        print_error "Downloaded bcmstat.sh is empty."
        exit 1
    fi

    # VERSION: "<version> <hash>" — hash is sha256 (64 hex) or legacy md5 (32 hex)
    local expected
    expected="$(awk 'NF>=2 {print tolower($2); exit}' "$version_file")"
    if [ -z "$expected" ]; then
        print_error "Unable to parse remote VERSION file for checksum."
        exit 1
    fi

    local actual
    case "${#expected}" in
        64)
            if command -v sha256sum >/dev/null 2>&1; then
                actual="$(sha256sum "$script_file" | awk '{print $1}')"
            elif command -v shasum >/dev/null 2>&1; then
                actual="$(shasum -a 256 "$script_file" | awk '{print $1}')"
            else
                print_error "sha256sum required to verify this release."
                exit 1
            fi
            ;;
        32)
            if command -v md5sum >/dev/null 2>&1; then
                actual="$(md5sum "$script_file" | awk '{print $1}')"
            elif command -v md5 >/dev/null 2>&1; then
                actual="$(md5 -q "$script_file")"
            else
                print_error "md5sum required to verify this release."
                exit 1
            fi
            ;;
        *)
            print_error "Unexpected checksum length in VERSION (${#expected})."
            exit 1
            ;;
    esac

    if [ "$actual" != "$expected" ]; then
        print_error "Checksum mismatch — refusing to install (got $actual, expected $expected)."
        exit 1
    fi
    print_status "Checksum verified (${#expected}-hex digest)."
}

# Main installation
main() {
    print_status "Starting bcmstat installation..."

    check_raspberry_pi
    check_python

    TMP_SCRIPT="$(mktemp "${TMPDIR:-/tmp}/bcmstat.sh.XXXXXX")"
    TMP_VERSION="$(mktemp "${TMPDIR:-/tmp}/bcmstat.VERSION.XXXXXX")"

    print_status "Downloading VERSION manifest..."
    download_file "${REPO_RAW}/VERSION" "$TMP_VERSION"

    print_status "Downloading bcmstat.sh..."
    download_file "${REPO_RAW}/bcmstat.sh" "$TMP_SCRIPT"

    verify_download "$TMP_SCRIPT" "$TMP_VERSION"

    chmod 755 "$TMP_SCRIPT"

    # Try to install system-wide, fallback to local
    if [ "$(id -u)" = "0" ]; then
        print_status "Installing to /usr/local/bin/bcmstat (system-wide)..."
        # Move atomically into place; avoid leaving a predictable world-writable path
        mv "$TMP_SCRIPT" /usr/local/bin/bcmstat
        TMP_SCRIPT=""
        INSTALL_PATH="/usr/local/bin/bcmstat"
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        print_status "Installing to /usr/local/bin/bcmstat (system-wide via sudo)..."
        sudo mv "$TMP_SCRIPT" /usr/local/bin/bcmstat
        TMP_SCRIPT=""
        INSTALL_PATH="/usr/local/bin/bcmstat"
    else
        print_status "Installing to ~/bin/bcmstat (user-local)..."
        mkdir -p "${HOME}/bin"
        mv "$TMP_SCRIPT" "${HOME}/bin/bcmstat"
        TMP_SCRIPT=""
        INSTALL_PATH="${HOME}/bin/bcmstat"

        # Add to PATH if not already there
        if [[ ":$PATH:" != *":$HOME/bin:"* ]]; then
            print_status "Adding ~/bin to PATH in ~/.bashrc"
            echo 'export PATH="$HOME/bin:$PATH"' >> "${HOME}/.bashrc"
            print_warning "Please run 'source ~/.bashrc' or restart your terminal."
        fi
    fi

    print_status "Installation completed successfully!"
    echo ""
    print_status "Usage examples:"
    echo "  Basic monitoring:        ${PYTHON_CMD} ${INSTALL_PATH}"
    echo "  Advanced monitoring:     sudo ${PYTHON_CMD} ${INSTALL_PATH} xgpd10"
    echo "  Help:                    ${PYTHON_CMD} ${INSTALL_PATH} -h"
    echo ""
    print_status "For optimal functionality on newer Raspberry Pi models, run with sudo:"
    echo "  sudo ${PYTHON_CMD} ${INSTALL_PATH} xgpd10"
    echo ""

    # Test basic functionality
    print_status "Testing basic functionality..."
    if "${PYTHON_CMD}" "${INSTALL_PATH}" -h >/dev/null 2>&1; then
        print_status "✓ Basic test passed!"
    else
        print_warning "Basic test failed. You may need to run with sudo for full functionality."
    fi

    # Check for vcgencmd
    if command -v vcgencmd >/dev/null 2>&1; then
        print_status "✓ vcgencmd found - full GPU monitoring available"
    else
        print_warning "vcgencmd not found - some GPU features may be limited"
    fi

    echo ""
    print_status "Installation complete! You can now run bcmstat."
    print_status "For Traditional Chinese documentation, visit: https://github.com/pplovebobo/bcmstat/blob/master/README-ZHTW.MD"
}

main "$@"
