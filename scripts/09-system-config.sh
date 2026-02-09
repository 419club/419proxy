#!/bin/bash
# 09-system-config.sh - System configuration, hardening, and NFS boot setup
# This is the most custom part - setting up the stateless RAM boot with NFS config pull
# Runs inside chroot

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

export LFS_PROJECT_ROOT="/root/build"
export LFS_SRC="/sources"

log_phase "Phase 9: System Configuration & Hardening"

CONFIG_DIR="/root/build/config"

# ─── Install init scripts ───
install_init_scripts() {
    log_step "Installing init scripts..."

    mkdir -pv /etc/init.d
    mkdir -pv /etc/rc.d/{rc0.d,rc1.d,rc2.d,rc3.d,rc4.d,rc5.d,rc6.d,init.d}

    # Install our custom init scripts
    install -m 755 "$CONFIG_DIR/init/rc.sysinit"  /etc/rc.d/init.d/rc.sysinit
    install -m 755 "$CONFIG_DIR/init/rc.nginx"     /etc/rc.d/init.d/nginx
    install -m 755 "$CONFIG_DIR/init/rc.dropbear"  /etc/rc.d/init.d/dropbear
    install -m 755 "$CONFIG_DIR/init/rc.iptables"  /etc/rc.d/init.d/iptables
    install -m 755 "$CONFIG_DIR/init/rc.shutdown"   /etc/rc.d/init.d/rc.shutdown
    install -m 755 "$CONFIG_DIR/init/rc.admin"     /etc/rc.d/init.d/admin
    install -m 755 "$CONFIG_DIR/init/rc.acme-renew" /etc/rc.d/init.d/acme-renew

    # Create runlevel symlinks (runlevel 3 = multi-user with networking)
    # S = start, K = kill, number = order
    cd /etc/rc.d/rc3.d
    ln -sf ../init.d/rc.sysinit S01sysinit
    ln -sf ../init.d/iptables   S10iptables
    ln -sf ../init.d/dropbear   S20dropbear
    ln -sf ../init.d/nginx      S30nginx
    ln -sf ../init.d/admin      S40admin
    ln -sf ../init.d/acme-renew S50acme

    # Shutdown links
    cd /etc/rc.d/rc0.d
    ln -sf ../init.d/admin      K05admin
    ln -sf ../init.d/nginx      K10nginx
    ln -sf ../init.d/dropbear   K20dropbear
    ln -sf ../init.d/iptables   K30iptables
    ln -sf ../init.d/acme-renew K45acme
    ln -sf ../init.d/rc.shutdown K90shutdown

    cd /etc/rc.d/rc6.d
    ln -sf ../init.d/admin      K05admin
    ln -sf ../init.d/nginx      K10nginx
    ln -sf ../init.d/dropbear   K20dropbear
    ln -sf ../init.d/iptables   K30iptables
    ln -sf ../init.d/acme-renew K45acme
    ln -sf ../init.d/rc.shutdown K90shutdown

    log_success "Init scripts installed"
}

# ─── Configure inittab ───
configure_inittab() {
    log_step "Creating /etc/inittab..."

    cat > /etc/inittab << 'EOF'
# /etc/inittab - SysVinit configuration for 419Proxy Appliance
#
# Default runlevel: 3 (multi-user with networking)
id:3:initdefault:

# System initialization
si::sysinit:/etc/rc.d/init.d/rc.sysinit

# Runlevel scripts
l0:0:wait:/etc/init.d/rc 0
l1:1:wait:/etc/init.d/rc 1
l2:2:wait:/etc/init.d/rc 2
l3:3:wait:/etc/init.d/rc 3
l4:4:wait:/etc/init.d/rc 4
l5:5:wait:/etc/init.d/rc 5
l6:6:wait:/etc/init.d/rc 6

# Ctrl-Alt-Delete
ca:12345:ctrlaltdel:/sbin/shutdown -r now

# Single getty on tty1 (minimal appliance)
1:2345:respawn:/sbin/agetty --noclear tty1 9600

# Reboot/halt
pf::powerwait:/sbin/shutdown -f -h +2 "Power failure; system shutting down"
pr:12345:powerokwait:/sbin/shutdown -c "Power restored; shutdown cancelled"
EOF

    log_success "inittab configured"
}

# ─── Install NFS boot configuration ───
install_nfs_config() {
    log_step "Installing NFS boot configuration..."

    install -m 644 "$CONFIG_DIR/nfs-boot.conf" /etc/nfs-boot.conf

    # Create directory for NFS mount
    mkdir -pv /mnt/nfs-config

    log_success "NFS boot config installed"
}

# ─── Install config source definition ───
install_config_source() {
    log_step "Installing config source configuration..."

    install -m 644 "$CONFIG_DIR/config-source.conf" /etc/config-source.conf

    log_success "Config source definition installed"
}

# ─── Install logging configuration ───
install_logging_config() {
    log_step "Installing logging configuration..."

    install -m 644 "$CONFIG_DIR/logging.conf" /etc/logging.conf
    install -m 644 "$CONFIG_DIR/nginx/logging.conf" /etc/nginx/logging.conf

    log_success "Logging configuration installed"
}

# ─── Apply sysctl hardening ───
install_sysctl_hardening() {
    log_step "Installing sysctl hardening configuration..."

    mkdir -pv /etc/sysctl.d
    install -m 644 "$CONFIG_DIR/sysctl-hardening.conf" /etc/sysctl.d/99-hardening.conf

    # Also install as main sysctl.conf
    install -m 644 "$CONFIG_DIR/sysctl-hardening.conf" /etc/sysctl.conf

    log_success "Sysctl hardening configured"
}

# ─── Install iptables rules ───
install_firewall() {
    log_step "Installing firewall rules..."

    install -m 755 "$CONFIG_DIR/iptables-rules.sh" /etc/iptables-rules.sh

    log_success "Firewall rules installed"
}

# ─── Install nginx config ───
install_nginx_config() {
    log_step "Installing nginx configuration..."

    mkdir -pv /etc/nginx/conf.d
    mkdir -pv /etc/nginx/ssl
    mkdir -pv /var/log/nginx
    mkdir -pv /var/lib/nginx
    mkdir -pv /var/cache/nginx

    install -m 644 "$CONFIG_DIR/nginx/nginx.conf"          /etc/nginx/nginx.conf
    install -m 644 "$CONFIG_DIR/nginx/proxy-template.conf"  /etc/nginx/conf.d/proxy-template.conf.example

    chown -R nginx:nginx /var/log/nginx /var/lib/nginx /var/cache/nginx

    # Validate nginx config
    if command -v nginx >/dev/null 2>&1; then
        nginx -t 2>&1 && log_success "nginx config valid" || log_warn "nginx -t failed (may need runtime deps)"
    fi

    log_success "Nginx configuration installed"
}

# ─── Install dropbear SSH config ───
install_dropbear_config() {
    log_step "Configuring Dropbear SSH..."

    mkdir -pv /etc/dropbear
    mkdir -pv /var/empty  # for sshd privilege separation

    # Host keys will be generated on first boot (in rc.sysinit)
    # since we're stateless and keys should be ephemeral or from NFS

    log_success "Dropbear configured"
}

# ─── Install admin panel ───
install_admin_panel() {
    log_step "Installing 419Proxy admin panel..."

    mkdir -pv /opt/419proxy-admin/static
    mkdir -pv /var/log

    # The admin panel files are in the NFS share layout
    # During build, copy from our config directory
    if [ -d "$CONFIG_DIR/../nfs-share/admin" ]; then
        cp -a "$CONFIG_DIR/../nfs-share/admin/"* /opt/419proxy-admin/
        chmod 755 /opt/419proxy-admin/419proxy-admin.py
    fi

    log_success "Admin panel installed to /opt/419proxy-admin/"
}

# ─── Network configuration ───
configure_networking() {
    log_step "Configuring networking..."

    # /etc/hostname
    echo "419proxy" > /etc/hostname

    # /etc/hosts
    cat > /etc/hosts << 'EOF'
127.0.0.1  localhost 419proxy
::1        localhost ip6-localhost ip6-loopback
EOF

    # /etc/resolv.conf - will be overwritten by DHCP or NFS config
    cat > /etc/resolv.conf << 'EOF'
# This file is overwritten at boot by rc.sysinit
# Default fallback DNS
nameserver 8.8.8.8
nameserver 1.1.1.1
EOF

    # Create /etc/network directory for interface configs
    mkdir -pv /etc/network

    log_success "Network configuration installed"
}

# ─── System identification ───
configure_system_info() {
    log_step "Configuring system identification..."

    # /etc/os-release
    cat > /etc/os-release << 'EOF'
NAME="419Proxy"
VERSION="12.2-hardened"
ID=lfs
ID_LIKE=linux
VERSION_ID="12.2"
PRETTY_NAME="419Proxy Hardened Reverse Proxy Appliance"
HOME_URL="https://www.linuxfromscratch.org"
EOF

    # /etc/lfs-release
    echo "12.2-hardened" > /etc/lfs-release

    # /etc/issue (login banner)
    cat > /etc/issue << 'EOF'

  419Proxy Appliance
  Kernel: \r on \m (\l)

EOF

    log_success "System info configured"
}

# ─── Hardening: remove unnecessary SUID/SGID bits ───
harden_permissions() {
    log_step "Hardening file permissions..."

    # Remove unnecessary SUID bits (keep only essential ones)
    chmod u-s /usr/bin/newgrp  2>/dev/null || true
    chmod u-s /usr/bin/chfn    2>/dev/null || true
    chmod u-s /usr/bin/chsh    2>/dev/null || true
    chmod u-s /usr/bin/gpasswd 2>/dev/null || true
    chmod u-s /usr/bin/wall    2>/dev/null || true

    # Restrict kernel log access
    chmod 0640 /var/log/btmp   2>/dev/null || true

    # Secure home directories
    chmod 0700 /root

    # Restrict cron directories
    mkdir -pv /etc/cron.d
    chmod 0700 /etc/cron.d

    log_success "Permissions hardened"
}

# ─── Create rc script that ties it all together ───
install_rc_script() {
    log_step "Installing rc runlevel script..."

    # Create the /etc/init.d/rc script that processes runlevel directories
    cat > /etc/init.d/rc << 'RCSCRIPT'
#!/bin/bash
# /etc/init.d/rc - Process SysV init runlevel scripts
# Usage: rc <runlevel>

RUNLEVEL="$1"

if [ -z "$RUNLEVEL" ]; then
    echo "Usage: $0 <runlevel>"
    exit 1
fi

RCDIR="/etc/rc.d/rc${RUNLEVEL}.d"

if [ ! -d "$RCDIR" ]; then
    exit 0
fi

# Run kill scripts first (K*)
for script in "$RCDIR"/K*; do
    [ -x "$script" ] || continue
    "$script" stop
done

# Run start scripts (S*)
for script in "$RCDIR"/S*; do
    [ -x "$script" ] || continue
    "$script" start
done
RCSCRIPT
    chmod 755 /etc/init.d/rc

    log_success "rc runlevel script installed"
}

# ─── Create /etc/shells ───
configure_shells() {
    cat > /etc/shells << 'EOF'
/bin/sh
/bin/bash
EOF
    log_success "/etc/shells configured"
}

# ─── Clean up build artifacts ───
cleanup_build() {
    log_step "Cleaning up build artifacts..."

    # Remove build scripts (they served their purpose)
    # Keep them for now - they'll be excluded from squashfs later

    # Remove .la files that can cause issues
    find /usr/lib /usr/lib64 -name "*.la" -delete 2>/dev/null || true

    log_success "Cleanup complete"
}

# Execute all configuration steps
checkpoint_run "09" "init-scripts"      install_init_scripts
checkpoint_run "09" "inittab"           configure_inittab
checkpoint_run "09" "nfs-config"        install_nfs_config
checkpoint_run "09" "config-source"     install_config_source
checkpoint_run "09" "logging-config"    install_logging_config
checkpoint_run "09" "sysctl"            install_sysctl_hardening
checkpoint_run "09" "firewall"          install_firewall
checkpoint_run "09" "nginx-config"      install_nginx_config
checkpoint_run "09" "dropbear-config"   install_dropbear_config
checkpoint_run "09" "admin-panel"       install_admin_panel
checkpoint_run "09" "networking"        configure_networking
checkpoint_run "09" "system-info"       configure_system_info
checkpoint_run "09" "hardening"         harden_permissions
checkpoint_run "09" "rc-script"         install_rc_script
checkpoint_run "09" "shells"            configure_shells
checkpoint_run "09" "cleanup"           cleanup_build

log_success "Phase 9 complete: System configured and hardened"
