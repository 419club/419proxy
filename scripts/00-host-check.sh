#!/bin/bash
# 00-host-check.sh - Verify host system meets LFS 12.2 build requirements
# Based on LFS Chapter 2.2

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

log_phase "Phase 0: Host Prerequisites Check"

ERRORS=0

# Check a command exists and optionally check minimum version
check_tool() {
    local name="$1"
    local cmd="$2"
    local min_ver="${3:-}"

    if ! command -v "$cmd" >/dev/null 2>&1; then
        log_error "MISSING: $name ($cmd)"
        ERRORS=$((ERRORS + 1))
        return
    fi

    local ver
    ver=$("$cmd" --version 2>&1 | head -1 || true)
    log_success "$name: $ver"
}

check_tool_version() {
    local name="$1"
    local cmd="$2"

    if ! command -v "$cmd" >/dev/null 2>&1; then
        log_error "MISSING: $name ($cmd)"
        ERRORS=$((ERRORS + 1))
        return 1
    fi
    return 0
}

log_step "Checking required build tools..."

# Core LFS build requirements (Chapter 2.2)
check_tool "Bash"       bash
check_tool "Binutils"   ld
check_tool "Bison"      bison
check_tool "Coreutils"  chown
check_tool "Diffutils"  diff
check_tool "Findutils"  find
check_tool "Gawk"       gawk
check_tool "GCC"        gcc
check_tool "G++"        g++
check_tool "Grep"       grep
check_tool "Gzip"       gzip
check_tool "M4"         m4
check_tool "Make"       make
check_tool "Patch"      patch
check_tool "Perl"       perl
check_tool "Python3"    python3
check_tool "Sed"        sed
check_tool "Tar"        tar
check_tool "Texinfo"    makeinfo
check_tool "Xz"        xz
check_tool "Wget"       wget
check_tool "Bzip2"      bzip2

log_step "Checking image creation tools..."

check_tool "mksquashfs" mksquashfs

if [ "$LFS_ARCH" = "aarch64" ]; then
    # ARM64: need tools for SD card image creation
    check_tool "mkfs.vfat"  mkfs.vfat
    check_tool "parted"     parted
    check_tool "mkfs.ext4"  mkfs.ext4
else
    # x86_64: need GRUB ISO tools
    check_tool "xorriso"    xorriso
    check_tool "mkfs.fat"   mkfs.fat
    check_tool "mtools"     mcopy

    # Check for grub-mkrescue (may be grub2-mkrescue on some distros)
    if command -v grub-mkrescue >/dev/null 2>&1; then
        log_success "GRUB: $(grub-mkrescue --version 2>&1 | head -1)"
    elif command -v grub2-mkrescue >/dev/null 2>&1; then
        log_success "GRUB: $(grub2-mkrescue --version 2>&1 | head -1)"
    else
        log_error "MISSING: grub-mkrescue or grub2-mkrescue"
        ERRORS=$((ERRORS + 1))
    fi

    # Check for UEFI GRUB modules (grub-efi-amd64-bin on Debian)
    if [ -d "/usr/lib/grub/x86_64-efi" ]; then
        log_success "GRUB UEFI modules: /usr/lib/grub/x86_64-efi"
    else
        log_warn "GRUB UEFI modules not found - install grub-efi-amd64-bin for UEFI boot support"
    fi
fi

log_step "Checking system requirements..."

# Architecture
ARCH=$(uname -m)
case "$ARCH" in
    x86_64|aarch64)
        log_success "Architecture: $ARCH"
        ;;
    *)
        log_error "Unsupported architecture: $ARCH (supported: x86_64, aarch64)"
        ERRORS=$((ERRORS + 1))
        ;;
esac

# Running as root
if [ "$(id -u)" -eq 0 ]; then
    log_success "Running as root"
else
    log_warn "Not running as root - will need sudo for later phases"
fi

# Disk space (check where $LFS will live, default /mnt)
LFS_MOUNT="${LFS:-/mnt/lfs}"
LFS_PARENT=$(dirname "$LFS_MOUNT")
if [ -d "$LFS_PARENT" ]; then
    AVAIL_KB=$(df -k "$LFS_PARENT" | tail -1 | awk '{print $4}')
    AVAIL_GB=$((AVAIL_KB / 1048576))
    if [ "$AVAIL_GB" -ge 15 ]; then
        log_success "Disk space: ${AVAIL_GB} GB available at $LFS_PARENT (need 15 GB)"
    else
        log_error "Insufficient disk space: ${AVAIL_GB} GB at $LFS_PARENT (need 15 GB)"
        ERRORS=$((ERRORS + 1))
    fi
else
    log_warn "Cannot check disk space: $LFS_PARENT does not exist yet"
fi

# Kernel version
KVER=$(uname -r)
log_info "Host kernel: $KVER"

# Check /bin/sh is bash (LFS requirement)
if [ "$(readlink -f /bin/sh)" = "$(command -v bash)" ] || \
   [ "$(readlink -f /bin/sh)" = "/bin/bash" ] || \
   [ "$(readlink -f /bin/sh)" = "/usr/bin/bash" ]; then
    log_success "/bin/sh -> bash"
else
    log_warn "/bin/sh is not bash ($(readlink -f /bin/sh)) - LFS recommends bash"
fi

# Check /usr/bin/yacc is bison
if command -v yacc >/dev/null 2>&1; then
    if yacc --version 2>&1 | grep -qi bison; then
        log_success "yacc -> bison"
    else
        log_warn "yacc exists but may not be bison"
    fi
else
    log_warn "yacc not found (bison should provide it)"
fi

echo ""
if [ "$ERRORS" -gt 0 ]; then
    die "$ERRORS prerequisite(s) missing. Install them and re-run."
else
    log_success "All prerequisites satisfied!"
fi
