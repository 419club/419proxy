#!/bin/bash
# build.sh - Master orchestrator for LFS Hardened Nginx Proxy build
#
# Usage:
#   ./build.sh              # Run all phases
#   ./build.sh --phase N    # Run from phase N
#   ./build.sh --clean      # Clear checkpoints and start fresh
#   ./build.sh --status     # Show checkpoint status
#
# Must be run as root on an x86_64 or aarch64 Linux host.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export LFS_PROJECT_ROOT="$SCRIPT_DIR"

source "$SCRIPT_DIR/scripts/lib/common.sh"
source "$SCRIPT_DIR/scripts/lib/checkpoint.sh"

# Parse arguments
START_PHASE=0
ACTION="build"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --phase)
            START_PHASE="$2"
            shift 2
            ;;
        --clean)
            ACTION="clean"
            shift
            ;;
        --status)
            ACTION="status"
            shift
            ;;
        --help|-h)
            echo "Usage: $0 [--phase N] [--clean] [--status]"
            echo ""
            echo "  --phase N   Start from phase N (0-10)"
            echo "  --clean     Clear all checkpoints for a fresh build"
            echo "  --status    Show current build progress"
            exit 0
            ;;
        *)
            die "Unknown option: $1"
            ;;
    esac
done

# Handle non-build actions
case "$ACTION" in
    clean)
        checkpoint_clear
        log_info "Build state cleared. Run $0 to start fresh."
        exit 0
        ;;
    status)
        checkpoint_list
        exit 0
        ;;
esac

# Preflight
check_arch
check_root

BUILD_START=$(date +%s)

log_phase "419Proxy - Build System"
log_info "Project root: $LFS_PROJECT_ROOT"
log_info "Architecture: $LFS_ARCH"
log_info "LFS target:   $LFS"
log_info "Starting from phase: $START_PHASE"
echo ""

# Phase definitions - host phases (run directly on host)
run_phase() {
    local num="$1"
    local name="$2"
    local script="$SCRIPT_DIR/scripts/$3"

    if [ "$num" -lt "$START_PHASE" ]; then
        return 0
    fi

    log_phase "Phase $num: $name"

    if checkpoint_done "phase" "$num"; then
        log_info "Phase $num already complete (use --clean to rebuild)"
        return 0
    fi

    assert_file "$script" "Build script not found: $script"
    bash "$script"

    checkpoint_set "phase" "$num"
}

# Run a phase inside the chroot environment
run_chroot_phase() {
    local num="$1"
    local name="$2"
    local script="$3"  # path relative to /root/build/scripts/ inside chroot

    if [ "$num" -lt "$START_PHASE" ]; then
        return 0
    fi

    log_phase "Phase $num: $name (chroot)"

    if checkpoint_done "phase" "$num"; then
        log_info "Phase $num already complete (use --clean to rebuild)"
        return 0
    fi

    # Ensure virtual filesystems are mounted
    ensure_chroot_mounts

    chroot "$LFS" /usr/bin/env -i              \
        HOME=/root                              \
        TERM="$TERM"                            \
        PS1='(lfs chroot) \u:\w\$ '             \
        PATH=/usr/bin:/usr/sbin                 \
        MAKEFLAGS="-j$(nproc_val)"              \
        LFS_SRC=/sources                        \
        LFS_PROJECT_ROOT=/root/build            \
        /bin/bash -c "cd /root/build/scripts && bash $script"

    checkpoint_set "phase" "$num"
}

# Ensure chroot virtual filesystems are mounted
ensure_chroot_mounts() {
    mountpoint -q "$LFS/dev"     || mount -v --bind /dev "$LFS/dev"
    mountpoint -q "$LFS/dev/pts" || mount -vt devpts devpts -o gid=5,mode=0620 "$LFS/dev/pts"
    mountpoint -q "$LFS/proc"    || mount -vt proc proc "$LFS/proc"
    mountpoint -q "$LFS/sys"     || mount -vt sysfs sysfs "$LFS/sys"
    mountpoint -q "$LFS/run"     || mount -vt tmpfs tmpfs "$LFS/run"
}

# ─── Execute build phases ───

# Phases 0-5: Run on the host
run_phase 0  "Host Prerequisites Check"    "00-host-check.sh"
run_phase 1  "Download & Verify Sources"    "01-download.sh"
run_phase 2  "Prepare Build Environment"    "02-setup-env.sh"
run_phase 3  "Cross-Compilation Toolchain"  "03-cross-toolchain.sh"
run_phase 4  "Temporary Tools"              "04-temp-tools.sh"
run_phase 5  "Enter Chroot"                 "05-chroot-setup.sh"

# Phases 6-9: Run inside chroot
run_chroot_phase 6  "Build Base System"       "06-base-system.sh"
run_chroot_phase 7  "Build Hardened Kernel"   "07-kernel.sh"
run_chroot_phase 8  "Build BLFS Packages"     "08-blfs-packages.sh"
run_chroot_phase 9  "System Configuration"    "09-system-config.sh"

# Phase 10: Run on the host (creates ISO/image from chroot contents)
if [ "$LFS_ARCH" = "aarch64" ]; then
    run_phase 10 "Create Bootable SD Image"     "10-create-iso.sh"
else
    run_phase 10 "Create Bootable ISO"           "10-create-iso.sh"
fi

BUILD_END=$(date +%s)
BUILD_DURATION=$(( BUILD_END - BUILD_START ))
BUILD_HOURS=$(( BUILD_DURATION / 3600 ))
BUILD_MINS=$(( (BUILD_DURATION % 3600) / 60 ))

log_phase "Build Complete!"
log_success "Total build time: ${BUILD_HOURS}h ${BUILD_MINS}m"

if [ "$LFS_ARCH" = "aarch64" ]; then
    log_success "Image: $SCRIPT_DIR/output/419proxy-rpi.img.gz"
else
    log_success "ISO: $SCRIPT_DIR/output/419proxy.iso"
fi

if [ -f "$SCRIPT_DIR/output/sha256sums.txt" ]; then
    log_info "SHA256:"
    cat "$SCRIPT_DIR/output/sha256sums.txt"
fi
