#!/bin/bash
# common.sh - Shared functions for LFS build system
# Provides logging, error handling, and utility functions

set -euo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# Logging functions
log_info()    { echo -e "${BLUE}[INFO]${NC}    $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[OK]${NC}      $(date '+%H:%M:%S') $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC}    $(date '+%H:%M:%S') $*"; }
log_error()   { echo -e "${RED}[ERROR]${NC}   $(date '+%H:%M:%S') $*"; }
log_step()    { echo -e "${CYAN}[STEP]${NC}    $(date '+%H:%M:%S') ${BOLD}$*${NC}"; }
log_phase()   { echo -e "\n${BOLD}${CYAN}========================================${NC}"; \
                echo -e "${BOLD}${CYAN}  $*${NC}"; \
                echo -e "${BOLD}${CYAN}========================================${NC}\n"; }

# Error handler
die() {
    log_error "$*"
    exit 1
}

# Run a command with logging, die on failure
run_cmd() {
    local desc="$1"
    shift
    log_info "$desc"
    if ! "$@"; then
        die "Failed: $desc"
    fi
}

# Extract a tarball into current directory, return extracted dir name
extract_tarball() {
    local tarball="$1"
    local dir

    case "$tarball" in
        *.tar.xz)  dir=$(tar -tf "$tarball" | head -1 | cut -d/ -f1); tar -xf "$tarball" ;;
        *.tar.gz)  dir=$(tar -tf "$tarball" | head -1 | cut -d/ -f1); tar -xf "$tarball" ;;
        *.tar.bz2) dir=$(tar -tf "$tarball" | head -1 | cut -d/ -f1); tar -xf "$tarball" ;;
        *.tgz)     dir=$(tar -tf "$tarball" | head -1 | cut -d/ -f1); tar -xf "$tarball" ;;
        *) die "Unknown archive format: $tarball" ;;
    esac

    echo "$dir"
}

# Clean up build directory for a package
cleanup_pkg() {
    local dir="$1"
    if [ -d "$dir" ]; then
        rm -rf "$dir"
    fi
}

# Get number of CPU cores for parallel make
nproc_val() {
    nproc 2>/dev/null || echo 4
}

# Make with parallel jobs
pmake() {
    make -j"$(nproc_val)" "$@"
}

# Verify a file exists, die if not
assert_file() {
    local file="$1"
    local msg="${2:-Required file not found: $file}"
    [ -f "$file" ] || die "$msg"
}

# Verify a binary exists in path
assert_binary() {
    local bin="$1"
    local msg="${2:-Required binary not found: $bin}"
    command -v "$bin" >/dev/null 2>&1 || die "$msg"
}

# Architecture detection
export LFS_ARCH="${LFS_ARCH:-$(uname -m)}"

# Default LFS variables (can be overridden by env)
export LFS="${LFS:-/mnt/lfs}"

# Set target triplet based on architecture
case "$LFS_ARCH" in
    x86_64)  export LFS_TGT="${LFS_TGT:-x86_64-lfs-linux-gnu}" ;;
    aarch64) export LFS_TGT="${LFS_TGT:-aarch64-lfs-linux-gnu}" ;;
    *)       export LFS_TGT="${LFS_TGT:-${LFS_ARCH}-lfs-linux-gnu}" ;;
esac

export LFS_SRC="${LFS}/sources"
export MAKEFLAGS="${MAKEFLAGS:--j$(nproc_val)}"

# Project root (where build.sh lives)
export LFS_PROJECT_ROOT="${LFS_PROJECT_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

# Ensure we're running on a supported architecture
check_arch() {
    local arch
    arch=$(uname -m)
    case "$arch" in
        x86_64|aarch64)
            log_info "Architecture: $arch"
            ;;
        *)
            die "Unsupported architecture: $arch (supported: x86_64, aarch64)"
            ;;
    esac
}

# Ensure running as root
check_root() {
    if [ "$(id -u)" -ne 0 ]; then
        die "This script must be run as root"
    fi
}

# Push into source directory, extract, cd into package
begin_pkg() {
    local pkg_tarball="$1"
    local src_dir

    cd "$LFS_SRC"
    src_dir=$(extract_tarball "$pkg_tarball")
    cd "$src_dir"
    log_step "Building: $src_dir"
    echo "$src_dir"
}

# Pop out and clean up package build
end_pkg() {
    local src_dir="$1"
    cd "$LFS_SRC"
    cleanup_pkg "$src_dir"
    log_success "Completed: $src_dir"
}
