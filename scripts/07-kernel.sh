#!/bin/bash
# 07-kernel.sh - Build the hardened Linux 6.10.5 kernel
# Runs inside chroot - compiles kernel with hardened config for live boot

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

export LFS_SRC="/sources"
export LFS_PROJECT_ROOT="/root/build"

log_phase "Phase 7: Linux Kernel 6.10.5 (Hardened)"

# ─── Build the kernel ───
build_kernel() {
    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball linux-6.10.5.tar.xz)
    cd "$pkg_dir"
    log_step "Building Linux 6.10.5 kernel"

    # Clean the source tree
    run_cmd "Cleaning kernel source tree" make mrproper

    # Copy arch-appropriate kernel config
    local kernel_config
    case "$(uname -m)" in
        aarch64)
            kernel_config="$LFS_PROJECT_ROOT/arch/aarch64/kernel.config"
            if [ ! -f "$kernel_config" ]; then
                # Generate a base config from bcm2711_defconfig if no custom config
                log_info "No custom aarch64 kernel config found, using bcm2711_defconfig"
                make ARCH=arm64 bcm2711_defconfig
                kernel_config=""
            fi
            ;;
        *)
            kernel_config="$LFS_PROJECT_ROOT/config/kernel.config"
            ;;
    esac

    if [ -n "$kernel_config" ]; then
        assert_file "$kernel_config" "Kernel config not found at $kernel_config"
        cp "$kernel_config" .config
        log_info "Copied kernel config from $kernel_config"
    fi

    # Apply defaults for any new/missing config options
    run_cmd "Running olddefconfig" make olddefconfig

    # Compile the kernel
    log_step "Compiling kernel (this will take a while)..."
    run_cmd "Compiling kernel" make -j"$(nproc_val)"

    # Install the kernel image
    log_step "Installing kernel image..."
    mkdir -p /boot
    case "$(uname -m)" in
        aarch64)
            cp arch/arm64/boot/Image /boot/vmlinuz
            log_success "Installed /boot/vmlinuz (ARM64 Image)"

            # Install device tree blobs for RPi 4
            log_step "Installing device tree blobs..."
            mkdir -p /boot/dtbs
            cp arch/arm64/boot/dts/broadcom/bcm2711-rpi-4-b.dtb /boot/dtbs/ 2>/dev/null || true
            cp arch/arm64/boot/dts/broadcom/bcm2711-rpi-400.dtb /boot/dtbs/ 2>/dev/null || true
            cp arch/arm64/boot/dts/broadcom/bcm2711-rpi-cm4.dtb /boot/dtbs/ 2>/dev/null || true
            # Copy overlays if any
            if [ -d arch/arm64/boot/dts/overlays ]; then
                mkdir -p /boot/dtbs/overlays
                cp arch/arm64/boot/dts/overlays/*.dtbo /boot/dtbs/overlays/ 2>/dev/null || true
            fi
            log_success "Installed DTBs to /boot/dtbs/"
            ;;
        *)
            cp arch/x86/boot/bzImage /boot/vmlinuz
            log_success "Installed /boot/vmlinuz"
            ;;
    esac

    # Install modules (most are built-in for live boot, but install any that exist)
    log_step "Installing kernel modules..."
    run_cmd "Installing modules" make modules_install

    # Install System.map for debugging
    cp System.map /boot/System.map
    log_success "Installed /boot/System.map"

    # Clean up
    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
    log_success "Kernel build complete"
}

checkpoint_run "07" "linux-kernel" build_kernel

log_success "Phase 7 complete: Kernel installed to /boot/vmlinuz"
