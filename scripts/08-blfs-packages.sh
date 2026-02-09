#!/bin/bash
# 08-blfs-packages.sh - Build BLFS (Beyond LFS) packages for the nginx proxy appliance
# Runs inside chroot - builds PCRE2, libtirpc, rpcbind, nfs-utils, iptables,
# Dropbear SSH, and nginx

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

export LFS_SRC="/sources"
export LFS_PROJECT_ROOT="/root/build"

log_phase "Phase 8: BLFS Packages"

# ─── 1. PCRE2-10.43 (regex library for nginx) ───
build_pcre2() {
    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball pcre2-10.43.tar.bz2)
    cd "$pkg_dir"
    log_step "Building PCRE2-10.43"

    run_cmd "Configuring PCRE2" ./configure \
        --prefix=/usr            \
        --enable-unicode         \
        --enable-jit             \
        --enable-pcre2-16        \
        --enable-pcre2-32        \
        --disable-static         \
        --docdir=/usr/share/doc/pcre2-10.43

    run_cmd "Compiling PCRE2" pmake
    run_cmd "Installing PCRE2" make install

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 2. libtirpc-1.3.4 (RPC library for NFS) ───
build_libtirpc() {
    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball libtirpc-1.3.4.tar.bz2)
    cd "$pkg_dir"
    log_step "Building libtirpc-1.3.4"

    run_cmd "Configuring libtirpc" ./configure \
        --prefix=/usr        \
        --sysconfdir=/etc    \
        --disable-static     \
        --disable-gssapi

    run_cmd "Compiling libtirpc" pmake
    run_cmd "Installing libtirpc" make install

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 3. rpcbind-1.2.6 (RPC portmapper) ───
build_rpcbind() {
    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball rpcbind-1.2.6.tar.bz2)
    cd "$pkg_dir"
    log_step "Building rpcbind-1.2.6"

    run_cmd "Configuring rpcbind" ./configure \
        --prefix=/usr                          \
        --bindir=/usr/sbin                     \
        --with-rpcuser=root                    \
        --enable-warmstarts                    \
        --without-systemdsystemunitdir

    run_cmd "Compiling rpcbind" pmake
    run_cmd "Installing rpcbind" make install

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 4. nfs-utils-2.6.4 (NFS client - mount.nfs) ───
build_nfs_utils() {
    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball nfs-utils-2.6.4.tar.xz)
    cd "$pkg_dir"
    log_step "Building nfs-utils-2.6.4"

    # Enable NFSv4 to match kernel config (NFS_V4=y)
    # We only need the NFS client tools, not the server
    # Patch out hard devmapper/keyutils error checks (not needed for NFS client)
    # Also disable blkmapd (pNFS block device mapper - server-only feature needing LVM2)
    sed -i '/as_fn_error.*devmapper/s/as_fn_error[^;]*/: # patched out/' configure
    sed -i '/as_fn_error.*keyutils/s/as_fn_error[^;]*/: # patched out/' configure
    sed -i '/Cannot find devmapper/s/as_fn_error[^;]*/: # patched out/' configure
    # Remove blkmapd from build (needs libdevmapper.h from LVM2)
    sed -i '/blkmapd/d' utils/Makefile.in

    # Dependencies: libtirpc, libevent, sqlite3, rpcgen (from host)
    run_cmd "Configuring nfs-utils" ./configure \
        --prefix=/usr              \
        --sysconfdir=/etc          \
        --sbindir=/usr/sbin        \
        --enable-nfsv4             \
        --disable-gss              \
        --without-tcp-wrappers     \
        --disable-nfsdcld          \
        --disable-nfsdcltrack      \
        --disable-nfsrahead        \
        --disable-ldap             \
        --disable-caps             \
        --with-rpcgen=/usr/bin/rpcgen

    run_cmd "Compiling nfs-utils" pmake
    run_cmd "Installing nfs-utils" make install

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 5. iptables-1.8.10 (firewall) ───
build_iptables() {
    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball iptables-1.8.10.tar.xz)
    cd "$pkg_dir"
    log_step "Building iptables-1.8.10"

    run_cmd "Configuring iptables" ./configure \
        --prefix=/usr          \
        --disable-nftables     \
        --enable-libipq

    run_cmd "Compiling iptables" pmake
    run_cmd "Installing iptables" make install

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 6. Dropbear-2024.86 (lightweight SSH server) ───
build_dropbear() {
    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball dropbear-2024.86.tar.bz2)
    cd "$pkg_dir"
    log_step "Building Dropbear-2024.86"

    run_cmd "Configuring Dropbear" ./configure \
        --prefix=/usr          \
        --disable-syslog       \
        --disable-lastlog      \
        --disable-utmp         \
        --disable-utmpx        \
        --disable-wtmp

    run_cmd "Compiling Dropbear" pmake
    run_cmd "Installing Dropbear" make install

    # Create directory for host keys
    mkdir -p /etc/dropbear
    log_info "Created /etc/dropbear for host keys"

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 7. nginx-1.27.2 (reverse proxy) ───
build_nginx() {
    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball nginx-1.27.2.tar.gz)
    cd "$pkg_dir"
    log_step "Building nginx-1.27.2"

    run_cmd "Configuring nginx" ./configure \
        --prefix=/etc/nginx                            \
        --sbin-path=/usr/sbin/nginx                    \
        --modules-path=/usr/lib/nginx/modules          \
        --conf-path=/etc/nginx/nginx.conf              \
        --error-log-path=/var/log/nginx/error.log      \
        --http-log-path=/var/log/nginx/access.log      \
        --pid-path=/run/nginx.pid                      \
        --lock-path=/run/nginx.lock                    \
        --with-http_ssl_module                         \
        --with-http_v2_module                          \
        --with-http_realip_module                      \
        --with-http_stub_status_module                 \
        --with-http_gzip_static_module                 \
        --with-pcre                                    \
        --with-pcre-jit                                \
        --with-threads                                 \
        --without-http_fastcgi_module                  \
        --without-http_uwsgi_module                    \
        --without-http_scgi_module                     \
        --without-http_memcached_module                \
        --without-http_autoindex_module                \
        --without-http_ssi_module                      \
        --without-mail_pop3_module                     \
        --without-mail_imap_module                     \
        --without-mail_smtp_module                     \
        --user=nginx                                   \
        --group=nginx

    run_cmd "Compiling nginx" pmake
    run_cmd "Installing nginx" make install

    # Create required runtime directories
    mkdir -p /var/log/nginx
    mkdir -p /var/lib/nginx
    mkdir -p /var/cache/nginx
    log_info "Created nginx runtime directories"

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 8. acme.sh-3.0.7 (ACME/Let's Encrypt client) ───
build_acme_sh() {
    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball acme.sh-3.0.7.tar.gz)
    cd "$pkg_dir"
    log_step "Installing acme.sh-3.0.7"

    # Install acme.sh to /etc/acme.sh (matches admin panel ACME_HOME)
    mkdir -p /etc/acme.sh/certs

    # Manual install - the --install command requires curl/wget for a pre-check
    # but acme.sh is just a shell script, so copy it directly
    cp acme.sh /etc/acme.sh/acme.sh
    cp -r deploy /etc/acme.sh/ 2>/dev/null || true
    cp -r dnsapi /etc/acme.sh/ 2>/dev/null || true
    cp -r notify /etc/acme.sh/ 2>/dev/null || true
    chmod 755 /etc/acme.sh/acme.sh

    log_info "acme.sh installed to /etc/acme.sh"

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 9. Busybox-1.36.1 (static, for initramfs - ARM64 only) ───
build_busybox() {
    if [ "$(uname -m)" != "aarch64" ]; then
        log_step "Busybox - SKIPPED (ARM64 only)"
        return 0
    fi

    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball busybox-1.36.1.tar.bz2)
    cd "$pkg_dir"
    log_step "Building Busybox-1.36.1 (static, for initramfs)"

    make defconfig
    sed -i 's/# CONFIG_STATIC is not set/CONFIG_STATIC=y/' .config
    # Disable tc (traffic control) - needs kernel headers not available in LFS chroot
    sed -i 's/CONFIG_TC=y/# CONFIG_TC is not set/' .config
    run_cmd "Compiling Busybox (static)" make -j"$(nproc)"
    install -m755 busybox /usr/bin/busybox-static

    log_info "Installed /usr/bin/busybox-static"

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 10. dosfstools-4.2 (mkfs.fat - needed by grub-mkrescue for UEFI ISO, x86_64 only) ───
build_dosfstools() {
    if [ "$(uname -m)" != "x86_64" ]; then
        log_step "dosfstools - SKIPPED (x86_64 only)"
        return 0
    fi

    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball dosfstools-4.2.tar.gz)
    cd "$pkg_dir"
    log_step "Building dosfstools-4.2"

    run_cmd "Configuring dosfstools" ./configure \
        --prefix=/usr          \
        --enable-compat-symlinks \
        --mandir=/usr/share/man \
        --docdir=/usr/share/doc/dosfstools-4.2

    run_cmd "Compiling dosfstools" pmake
    run_cmd "Installing dosfstools" make install

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── 11. mtools-4.0.44 (MS-DOS disk tools - needed by grub-mkrescue for EFI partition, x86_64 only) ───
build_mtools() {
    if [ "$(uname -m)" != "x86_64" ]; then
        log_step "mtools - SKIPPED (x86_64 only)"
        return 0
    fi

    local pkg_dir

    cd "$LFS_SRC"
    pkg_dir=$(extract_tarball mtools-4.0.44.tar.bz2)
    cd "$pkg_dir"
    log_step "Building mtools-4.0.44"

    run_cmd "Configuring mtools" ./configure \
        --prefix=/usr          \
        --sysconfdir=/etc      \
        --without-x

    run_cmd "Compiling mtools" pmake
    run_cmd "Installing mtools" make install

    cd "$LFS_SRC"
    cleanup_pkg "$pkg_dir"
}

# ─── Execute all builds via checkpoint system ───
checkpoint_run "08" "pcre2"      build_pcre2
checkpoint_run "08" "libtirpc"   build_libtirpc
checkpoint_run "08" "rpcbind"    build_rpcbind
checkpoint_run "08" "nfs-utils"  build_nfs_utils
checkpoint_run "08" "iptables"   build_iptables
checkpoint_run "08" "dropbear"   build_dropbear
checkpoint_run "08" "nginx"      build_nginx
checkpoint_run "08" "acme-sh"    build_acme_sh
checkpoint_run "08" "busybox"    build_busybox
checkpoint_run "08" "dosfstools" build_dosfstools
checkpoint_run "08" "mtools"     build_mtools

log_success "Phase 8 complete: All BLFS packages installed"
