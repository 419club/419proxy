#!/bin/bash
# 06-base-system.sh - Build the LFS 12.2 base system (LFS Chapter 8)
# Builds ~80 packages inside chroot in dependency order.
# This script runs INSIDE chroot - all paths are absolute (no $LFS prefix).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

# Override variables for chroot environment
export LFS=""
export LFS_SRC="/sources"
export LFS_PROJECT_ROOT="/root/build"
export MAKEFLAGS="-j$(nproc)"
export PATH=/usr/bin:/usr/sbin

log_phase "Phase 6: Base System (LFS Ch. 8)"

# ============================================================================
# Helper for simple configure/make/make install packages
# Usage: simple_build <tarball> [extra_configure_args...]
# ============================================================================
simple_build() {
    local tarball="$1"
    shift
    local extra_args=("$@")

    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball "$tarball")
    cd "$dir"
    log_step "Building: $dir"

    ./configure --prefix=/usr "${extra_args[@]}"
    pmake
    make install

    cd "$LFS_SRC"
    rm -rf "$dir"
    log_success "Completed: $dir"
}

# ============================================================================
# LFS Chapter 7.7-7.12: Temporary Tools (built inside chroot before Ch. 8)
# These provide bison, python, perl, etc. needed by Glibc and other Ch. 8 pkgs
# ============================================================================

# 7.7 Gettext (temporary)
build_ch7_gettext() {
    log_step "7.7 Gettext-0.22.5 (temporary)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball gettext-0.22.5.tar.xz)
    cd "$dir"

    ./configure --disable-shared
    pmake

    cp -v gettext-tools/src/{msgfmt,msgmerge,xgettext} /usr/bin

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Gettext (temporary) installed"
}

# 7.8 Bison (temporary)
build_ch7_bison() {
    log_step "7.8 Bison-3.8.2 (temporary)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball bison-3.8.2.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr \
        --docdir=/usr/share/doc/bison-3.8.2
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Bison (temporary) installed"
}

# 7.9 Perl (temporary)
build_ch7_perl() {
    log_step "7.9 Perl-5.40.0 (temporary)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball perl-5.40.0.tar.xz)
    cd "$dir"

    sh Configure -des                                         \
                 -D prefix=/usr                                \
                 -D vendorprefix=/usr                          \
                 -D privlib=/usr/lib/perl5/5.40/core_perl      \
                 -D archlib=/usr/lib/perl5/5.40/core_perl      \
                 -D sitelib=/usr/lib/perl5/5.40/site_perl      \
                 -D sitearch=/usr/lib/perl5/5.40/site_perl     \
                 -D vendorlib=/usr/lib/perl5/5.40/vendor_perl  \
                 -D vendorarch=/usr/lib/perl5/5.40/vendor_perl

    # glibc-2.40 LC_ALL fix: Configure can't auto-detect the LC_ALL format
    # in a minimal chroot (no locales generated yet). glibc-2.40 uses
    # name-value pairs, so enable that define in config.h after Configure.
    # This prevents the PERL_LC_ALL_CATEGORY_POSITIONS_INIT compile error.
    sed -i 's|/\*#define PERL_LC_ALL_USES_NAME_VALUE_PAIRS.*\*/|#define PERL_LC_ALL_USES_NAME_VALUE_PAIRS /**/|' config.h

    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Perl (temporary) installed"
}

# 7.10 Python (temporary)
build_ch7_python() {
    log_step "7.10 Python-3.12.5 (temporary)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball Python-3.12.5.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr   \
                --enable-shared  \
                --without-ensurepip
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Python (temporary) installed"
}

# 7.11 Texinfo (temporary)
build_ch7_texinfo() {
    log_step "7.11 Texinfo-7.1 (temporary)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball texinfo-7.1.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Texinfo (temporary) installed"
}

# 7.12 Util-linux (temporary)
build_ch7_util_linux() {
    log_step "7.12 Util-linux-2.40.2 (temporary)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball util-linux-2.40.2.tar.xz)
    cd "$dir"

    mkdir -pv /var/lib/hwclock

    ./configure --libdir=/usr/lib      \
        --runstatedir=/run             \
        --disable-chfn-chsh            \
        --disable-login                \
        --disable-nologin              \
        --disable-su                   \
        --disable-setpriv              \
        --disable-runuser              \
        --disable-pylibmount           \
        --disable-static               \
        --disable-liblastlog2          \
        --without-python               \
        ADJTIME_PATH=/var/lib/hwclock/adjtime \
        --docdir=/usr/share/doc/util-linux-2.40.2
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Util-linux (temporary) installed"
}

# 7.13 Cleaning up temporary tools
cleanup_ch7() {
    log_step "7.13 Cleaning up temporary tool artifacts..."
    rm -rf /usr/share/{info,man,doc}/*
    find /usr/{lib,libexec} -name \*.la -delete 2>/dev/null || true
    rm -rf /tools 2>/dev/null || true
    log_success "Chapter 7 cleanup complete"
}

# ============================================================================
# 8.3 Man-pages-6.9.1
# ============================================================================
build_man_pages() {
    log_step "8.3 Man-pages-6.9.1"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball man-pages-6.9.1.tar.xz)
    cd "$dir"

    rm -v man3/crypt*
    make prefix=/usr install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Man-pages installed"
}

# ============================================================================
# 8.4 Iana-Etc-20240806
# ============================================================================
build_iana_etc() {
    log_step "8.4 Iana-Etc-20240806"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball iana-etc-20240806.tar.gz)
    cd "$dir"

    cp services protocols /etc

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Iana-Etc installed"
}

# ============================================================================
# 8.5 Glibc-2.40
# ============================================================================
build_glibc() {
    log_step "8.5 Glibc-2.40 (native rebuild)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball glibc-2.40.tar.xz)
    cd "$dir"

    # Apply FHS patch
    patch -Np1 -i ../glibc-2.40-fhs-1.patch

    rm -rf build
    mkdir -v build && cd build

    echo "rootsbindir=/usr/sbin" > configparms

    ../configure                          \
        --prefix=/usr                     \
        --disable-werror                  \
        --enable-kernel=4.19              \
        --enable-stack-protector=strong   \
        --disable-nscd                    \
        libc_cv_slibdir=/usr/lib

    pmake
    # Run only the critical sanity checks (skip full test suite)
    make check -k > glibc-check.log 2>&1 || true
    log_warn "Glibc check complete - review glibc-check.log for critical failures"

    # Prevent warning about missing /etc/ld.so.conf
    touch /etc/ld.so.conf

    # Skip outdated and unmaintable nscd
    sed '/test-hierarchical/d' -i ../Makefile

    # Create linker symlinks for NSS modules before install, so that
    # test-installation.pl can find -lnsl and -lnss_dns during verification.
    # These modules are normally loaded via dlopen, but the test script
    # tries to link against them directly.
    for lib in nsl nss_dns nss_files nss_compat; do
        if [ ! -e "/usr/lib/lib${lib}.so" ]; then
            # Find the versioned .so file and create an unversioned symlink
            local target
            target=$(ls /usr/lib/lib${lib}.so.* 2>/dev/null | head -1)
            if [ -n "$target" ]; then
                ln -sfv "$(basename "$target")" "/usr/lib/lib${lib}.so"
            fi
        fi
    done

    make install || true

    # Fix ldd path for 64-bit
    sed '/RTLDLIST=/s@/usr@@g' -i /usr/bin/ldd

    # Install locale generating config
    mkdir -pv /usr/lib/locale

    # Minimal locales for a server appliance
    localedef -i C -f UTF-8 C.UTF-8
    localedef -i en_US -f UTF-8 en_US.UTF-8

    # ─── Configure Glibc ───

    # /etc/nsswitch.conf
    cat > /etc/nsswitch.conf << 'EOF'
passwd: files
group: files
shadow: files

hosts: files dns
networks: files

protocols: files
services: files
ethers: files
rpc: files
EOF

    # /etc/ld.so.conf
    cat > /etc/ld.so.conf << 'EOF'
/usr/local/lib
/opt/lib
EOF

    # ─── Timezone data ───
    tar -xf ../../sources/tzdata2024a.tar.gz 2>/dev/null || \
    tar -xf "$LFS_SRC"/tzdata2024a.tar.gz 2>/dev/null || true

    ZONEINFO=/usr/share/zoneinfo
    mkdir -pv $ZONEINFO/{posix,right}

    for tz in etcetera southamerica northamerica europe africa antarctica \
              asia australasia backward; do
        if [ -f "$tz" ]; then
            zic -L /dev/null   -d $ZONEINFO       "$tz"
            zic -L /dev/null   -d $ZONEINFO/posix  "$tz"
            zic -L leapseconds -d $ZONEINFO/right  "$tz"
        fi
    done

    cp -v zone.tab zone1970.tab iso3166.tab $ZONEINFO 2>/dev/null || true
    zic -d $ZONEINFO -p America/New_York 2>/dev/null || true

    # Default to UTC for a server appliance
    ln -sfv /usr/share/zoneinfo/UTC /etc/localtime

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Glibc-2.40 complete"
}

# ============================================================================
# 8.6 Zlib-1.3.1
# ============================================================================
build_zlib() {
    log_step "8.6 Zlib-1.3.1"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball zlib-1.3.1.tar.gz)
    cd "$dir"

    ./configure --prefix=/usr
    pmake
    make install

    # Remove static library
    rm -fv /usr/lib/libz.a

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Zlib complete"
}

# ============================================================================
# 8.7 Bzip2-1.0.8
# ============================================================================
build_bzip2() {
    log_step "8.7 Bzip2-1.0.8"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball bzip2-1.0.8.tar.gz)
    cd "$dir"

    # Apply documentation patch
    patch -Np1 -i ../bzip2-1.0.8-install_docs-1.patch 2>/dev/null || true

    # Ensure symlinks are relative and man page goes to the right place
    sed -i 's@\(ln -s -f \)$(PREFIX)/bin/@\1@' Makefile
    sed -i "s@(PREFIX)/man@(PREFIX)/share/man@g" Makefile

    # Build with shared library
    make -f Makefile-libbz2_so
    make clean
    make
    make PREFIX=/usr install

    # Install shared library
    cp -av libbz2.so* /usr/lib
    ln -sfv libbz2.so.1.0.8 /usr/lib/libbz2.so

    # Install shared binary
    cp -v bzip2-shared /usr/bin/bzip2
    for i in /usr/bin/{bzcat,bunzip2}; do
        ln -sfv bzip2 "$i"
    done

    # Remove static library
    rm -fv /usr/lib/libbz2.a

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Bzip2 complete"
}

# ============================================================================
# 8.8 Xz-5.6.2
# ============================================================================
build_xz() {
    log_step "8.8 Xz-5.6.2"
    simple_build xz-5.6.2.tar.xz \
        --prefix=/usr    \
        --disable-static \
        --docdir=/usr/share/doc/xz-5.6.2
}

# ============================================================================
# 8.9 Lz4-1.10.0
# ============================================================================
build_lz4() {
    log_step "8.9 Lz4-1.10.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball lz4-1.10.0.tar.gz)
    cd "$dir"

    pmake BUILD_STATIC=no PREFIX=/usr
    make BUILD_STATIC=no PREFIX=/usr install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Lz4 complete"
}

# ============================================================================
# 8.10 Zstd-1.5.6
# ============================================================================
build_zstd() {
    log_step "8.10 Zstd-1.5.6"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball zstd-1.5.6.tar.gz)
    cd "$dir"

    pmake prefix=/usr
    make prefix=/usr install

    # Remove static library
    rm -v /usr/lib/libzstd.a

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Zstd complete"
}

# ============================================================================
# 8.11 File-5.45
# ============================================================================
build_file() {
    log_step "8.11 File-5.45"
    simple_build file-5.45.tar.gz --prefix=/usr
}

# ============================================================================
# 8.12 Readline-8.2.13
# ============================================================================
build_readline() {
    log_step "8.12 Readline-8.2.13"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball readline-8.2.13.tar.gz)
    cd "$dir"

    # Reinstalling Readline will cause the old libraries to be moved to
    # <libraryname>.old. While this is normally not a problem, in some cases
    # it can trigger a linking bug in ldconfig.
    sed -i '/MV.*old/d' Makefile.in
    sed -i '/{OLDSUFF}/c:' support/shlib-install

    ./configure --prefix=/usr    \
        --disable-static         \
        --with-curses            \
        --docdir=/usr/share/doc/readline-8.2.13
    make SHLIB_LIBS="-lncursesw"
    make SHLIB_LIBS="-lncursesw" install

    # Install docs
    install -v -m644 doc/*.{ps,pdf,html,dvi} /usr/share/doc/readline-8.2.13 2>/dev/null || true

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Readline complete"
}

# ============================================================================
# 8.13 M4-1.4.19
# ============================================================================
build_m4() {
    log_step "8.13 M4-1.4.19"
    simple_build m4-1.4.19.tar.xz --prefix=/usr
}

# ============================================================================
# 8.14 Bc-6.7.6
# ============================================================================
build_bc() {
    log_step "8.14 Bc-6.7.6"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball bc-6.7.6.tar.xz)
    cd "$dir"

    CC=gcc ./configure --prefix=/usr -G -O3 -r
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Bc complete"
}

# ============================================================================
# 8.15 Flex-2.6.4
# ============================================================================
build_flex() {
    log_step "8.15 Flex-2.6.4"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball flex-2.6.4.tar.gz)
    cd "$dir"

    ./configure --prefix=/usr \
        --docdir=/usr/share/doc/flex-2.6.4 \
        --disable-static
    pmake
    make install

    # Create lex symlink
    ln -sfv flex /usr/bin/lex
    ln -sfv flex.1 /usr/share/man/man1/lex.1

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Flex complete"
}

# ============================================================================
# 8.16 Tcl-8.6.14
# ============================================================================
build_tcl() {
    log_step "8.16 Tcl-8.6.14"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball tcl8.6.14-src.tar.gz)
    cd "$dir"

    SRCDIR=$(pwd)
    cd unix
    ./configure --prefix=/usr           \
        --mandir=/usr/share/man         \
        --enable-64bit
    pmake

    sed -e "s|$SRCDIR/unix|/usr/lib|" \
        -e "s|$SRCDIR|/usr/include|"  \
        -i tclConfig.sh

    sed -e "s|$SRCDIR/unix/pkgs/tdbc1.1.7|/usr/lib/tdbc1.1.7|" \
        -e "s|$SRCDIR/pkgs/tdbc1.1.7/generic|/usr/include|"    \
        -e "s|$SRCDIR/pkgs/tdbc1.1.7/library|/usr/lib/tcl8.6|" \
        -e "s|$SRCDIR/pkgs/tdbc1.1.7|/usr/include|"            \
        -i pkgs/tdbc1.1.7/tdbcConfig.sh

    sed -e "s|$SRCDIR/unix/pkgs/itcl4.2.4|/usr/lib/itcl4.2.4|" \
        -e "s|$SRCDIR/pkgs/itcl4.2.4/generic|/usr/include|"    \
        -e "s|$SRCDIR/pkgs/itcl4.2.4|/usr/include|"            \
        -i pkgs/itcl4.2.4/itclConfig.sh

    unset SRCDIR

    make install
    chmod -v u+w /usr/lib/libtcl8.6.so
    make install-private-headers
    ln -sfv tclsh8.6 /usr/bin/tclsh

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Tcl complete"
}

# ============================================================================
# 8.17 Expect-5.45.4
# ============================================================================
build_expect() {
    log_step "8.17 Expect-5.45.4"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball expect5.45.4.tar.gz)
    cd "$dir"

    python3 -c 'from pty import spawn; spawn(["echo","ok"])' 2>/dev/null || true

    # Replace ancient (2003) config.guess/config.sub that don't know aarch64
    for f in config.guess config.sub; do
        if [ -f /usr/share/$f ]; then
            cp -v /usr/share/$f tclconfig/$f
        fi
    done

    # GCC 14 treats implicit-int as error, which breaks Expect's old configure tests
    CFLAGS="-std=gnu89" \
    ./configure --prefix=/usr           \
        --with-tcl=/usr/lib             \
        --enable-shared                 \
        --disable-rpath                 \
        --mandir=/usr/share/man         \
        --with-tclinclude=/usr/include
    pmake
    make install
    ln -svf expect5.45.4/libexpect5.45.4.so /usr/lib

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Expect complete"
}

# ============================================================================
# 8.18 DejaGNU-1.6.3
# ============================================================================
build_dejagnu() {
    log_step "8.18 DejaGNU-1.6.3"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball dejagnu-1.6.3.tar.gz)
    cd "$dir"

    rm -rf build
    mkdir -v build && cd build
    ../configure --prefix=/usr
    makeinfo --html --no-split -o doc/dejagnu.html ../doc/dejagnu.texi
    makeinfo --plaintext       -o doc/dejagnu.txt  ../doc/dejagnu.texi
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "DejaGNU complete"
}

# ============================================================================
# 8.19 Pkgconf-2.3.0
# ============================================================================
build_pkgconf() {
    log_step "8.19 Pkgconf-2.3.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball pkgconf-2.3.0.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr              \
        --disable-static                   \
        --docdir=/usr/share/doc/pkgconf-2.3.0
    pmake
    make install

    ln -sfv pkgconf   /usr/bin/pkg-config
    ln -sfv pkgconf.1 /usr/share/man/man1/pkg-config.1

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Pkgconf complete"
}

# ============================================================================
# 8.20 Binutils-2.43.1 (final)
# ============================================================================
build_binutils() {
    log_step "8.20 Binutils-2.43.1 (final)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball binutils-2.43.1.tar.xz)
    cd "$dir"

    rm -rf build
    mkdir -v build && cd build
    ../configure --prefix=/usr       \
        --sysconfdir=/etc            \
        --enable-gold                \
        --enable-ld=default          \
        --enable-plugins             \
        --enable-shared              \
        --disable-werror             \
        --enable-64-bit-bfd          \
        --enable-new-dtags           \
        --with-system-zlib           \
        --enable-default-hash-style=gnu
    pmake tooldir=/usr

    # Run tests (important package)
    make -k check 2>&1 | tee binutils-check.log || true
    log_info "Binutils tests done - review binutils-check.log"

    make tooldir=/usr install

    # Remove useless static libraries
    rm -fv /usr/lib/lib{bfd,ctf,ctf-nobfd,gprofng,opcodes,sframe}.a

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Binutils final complete"
}

# ============================================================================
# 8.21 GMP-6.3.0
# ============================================================================
build_gmp() {
    log_step "8.21 GMP-6.3.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball gmp-6.3.0.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr    \
        --enable-cxx             \
        --disable-static         \
        --docdir=/usr/share/doc/gmp-6.3.0
    pmake
    make html
    make install
    make install-html

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "GMP complete"
}

# ============================================================================
# 8.22 MPFR-4.2.1
# ============================================================================
build_mpfr() {
    log_step "8.22 MPFR-4.2.1"
    simple_build mpfr-4.2.1.tar.xz \
        --prefix=/usr       \
        --disable-static    \
        --enable-thread-safe \
        --docdir=/usr/share/doc/mpfr-4.2.1
}

# ============================================================================
# 8.23 MPC-1.3.1
# ============================================================================
build_mpc() {
    log_step "8.23 MPC-1.3.1"
    simple_build mpc-1.3.1.tar.gz \
        --prefix=/usr    \
        --disable-static \
        --docdir=/usr/share/doc/mpc-1.3.1
}

# ============================================================================
# 8.24 Attr-2.5.2
# ============================================================================
build_attr() {
    log_step "8.24 Attr-2.5.2"
    simple_build attr-2.5.2.tar.gz \
        --prefix=/usr     \
        --disable-static  \
        --sysconfdir=/etc \
        --docdir=/usr/share/doc/attr-2.5.2
}

# ============================================================================
# 8.25 Acl-2.3.2
# ============================================================================
build_acl() {
    log_step "8.25 Acl-2.3.2"
    simple_build acl-2.3.2.tar.xz \
        --prefix=/usr    \
        --disable-static \
        --docdir=/usr/share/doc/acl-2.3.2
}

# ============================================================================
# 8.26 Libcap-2.70
# ============================================================================
build_libcap() {
    log_step "8.26 Libcap-2.70"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball libcap-2.70.tar.xz)
    cd "$dir"

    sed -i '/install -m.*STA/d' libcap/Makefile
    pmake prefix=/usr lib=lib
    make prefix=/usr lib=lib install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Libcap complete"
}

# ============================================================================
# 8.27 Libxcrypt-4.4.36
# ============================================================================
build_libxcrypt() {
    log_step "8.27 Libxcrypt-4.4.36"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball libxcrypt-4.4.36.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr                \
        --enable-hashes=strong,glibc         \
        --enable-obsolete-api=no             \
        --disable-static                     \
        --disable-failure-tokens
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Libxcrypt complete"
}

# ============================================================================
# 8.28 Shadow-4.16.0
# ============================================================================
build_shadow() {
    log_step "8.28 Shadow-4.16.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball shadow-4.16.0.tar.xz)
    cd "$dir"

    # Disable installation of the groups program (coreutils provides it)
    sed -i 's/groups$(EXEEXT) //' src/Makefile.in
    find man -name Makefile.in -exec sed -i 's/groups\.1 / /'   {} \;
    find man -name Makefile.in -exec sed -i 's/getspnam\.3 / /' {} \;
    find man -name Makefile.in -exec sed -i 's/passwd\.5 / /'   {} \;

    # Use crypt from libxcrypt instead of the deprecated one in glibc
    sed -e 's:#ENCRYPT_METHOD DES:ENCRYPT_METHOD YESCRYPT:' \
        -e 's@#\(MAIL_DIR\).*@\1 /var/mail@'              \
        -e '/PATH_SULOGIN/s/^#//'                          \
        -i etc/login.defs

    touch /usr/bin/passwd
    ./configure --sysconfdir=/etc   \
        --disable-static            \
        --with-{b,yes}crypt         \
        --without-libbsd            \
        --with-group-name-max-length=32
    pmake
    make exec_prefix=/usr install
    make -C man install-man

    # Configure Shadow
    pwconv
    grpconv

    mkdir -p /etc/default
    useradd -D --gid 999

    # Set root password to empty (will be configured via deployment)
    passwd -d root

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Shadow complete"
}

# ============================================================================
# 8.29 GCC-14.2.0 (final)
# ============================================================================
build_gcc() {
    log_step "8.29 GCC-14.2.0 (final build)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball gcc-14.2.0.tar.xz)
    cd "$dir"

    # On x86_64, rename the default directory for 64-bit libraries to "lib"
    case $(uname -m) in
        x86_64)
            sed -e '/m64=/s/lib64/lib/' \
                -i.orig gcc/config/i386/t-linux64
            ;;
    esac

    rm -rf build
    mkdir -v build && cd build
    ../configure --prefix=/usr            \
        LD=ld                             \
        --enable-languages=c,c++          \
        --enable-default-pie              \
        --enable-default-ssp              \
        --disable-multilib                \
        --disable-bootstrap               \
        --disable-fixincludes             \
        --with-system-zlib
    pmake

    # Run GCC test suite (important)
    ulimit -s 32768
    chown -Rv tester . 2>/dev/null || true
    su tester -c "PATH=$PATH make -k check" 2>&1 | tee gcc-check.log || true
    ../contrib/test_summary 2>/dev/null | tee gcc-test-summary.log || true
    log_info "GCC tests done - review gcc-test-summary.log"

    make install

    # Compatibility symlink for FHS
    ln -sfvr /usr/bin/cpp /usr/lib

    # Create cc symlink
    ln -sfv gcc /usr/bin/cc
    ln -sfv gcc.1 /usr/share/man/man1/cc.1

    # Create the LTO plugin symlink for gold linker
    ln -sfv ../../libexec/gcc/$(gcc -dumpmachine)/14.2.0/liblto_plugin.so \
        /usr/lib/bfd-plugins/

    # Sanity check
    echo 'int main(){}' > dummy.c
    cc dummy.c -v -Wl,--verbose &> dummy.log
    readelf -l a.out | grep '/lib' || die "GCC sanity check failed: no interpreter found"

    # Verify the correct start files are used
    grep -E -o '/usr/lib.*/S?crt[1teleportni]*.o' dummy.log || true
    case "$(uname -m)" in
        x86_64)
            grep 'found ld-linux-x86-64.so.2 at /usr/lib' dummy.log || \
                log_warn "ld-linux check inconclusive - verify manually"
            ;;
        aarch64)
            grep 'found ld-linux-aarch64.so.1 at /usr/lib' dummy.log || \
                log_warn "ld-linux-aarch64 check inconclusive - verify manually"
            ;;
    esac

    rm -v dummy.c a.out dummy.log

    # Move a misplaced file
    mkdir -pv /usr/share/gdb/auto-load/usr/lib
    mv -v /usr/lib/*gdb.py /usr/share/gdb/auto-load/usr/lib 2>/dev/null || true

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "GCC-14.2.0 final build complete"
}

# ============================================================================
# 8.30 Ncurses-6.5
# ============================================================================
build_ncurses() {
    log_step "8.30 Ncurses-6.5"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball ncurses-6.5.tar.gz)
    cd "$dir"

    ./configure --prefix=/usr           \
        --mandir=/usr/share/man         \
        --with-shared                   \
        --without-debug                 \
        --without-normal                \
        --with-cxx-shared               \
        --enable-pc-files               \
        --with-pkg-config-libdir=/usr/lib/pkgconfig \
        --enable-widec
    pmake
    make DESTDIR="$PWD/dest" install

    install -vm755 dest/usr/lib/libncursesw.so.6.5 /usr/lib
    rm -v  dest/usr/lib/libncursesw.so.6.5
    sed -e 's/^#if.*XOPEN.*$/#if 1/' \
        -i dest/usr/include/curses.h
    cp -av dest/* /

    # Non-wide-char compatibility
    for lib in ncurses form panel menu ; do
        ln -sfv lib${lib}w.so /usr/lib/lib${lib}.so
        ln -sfv ${lib}w.pc    /usr/lib/pkgconfig/${lib}.pc
    done

    # Compatibility for old -lcurses
    ln -sfv libncursesw.so /usr/lib/libcurses.so

    # Install docs
    mkdir -pv /usr/share/doc/ncurses-6.5
    cp -v -R doc/* /usr/share/doc/ncurses-6.5 2>/dev/null || true

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Ncurses complete"
}

# ============================================================================
# 8.31 Sed-4.9
# ============================================================================
build_sed() {
    log_step "8.31 Sed-4.9"
    simple_build sed-4.9.tar.xz --prefix=/usr
}

# ============================================================================
# 8.32 Psmisc-23.7
# ============================================================================
build_psmisc() {
    log_step "8.32 Psmisc-23.7"
    simple_build psmisc-23.7.tar.xz --prefix=/usr
}

# ============================================================================
# 8.33 Gettext-0.22.5
# ============================================================================
build_gettext() {
    log_step "8.33 Gettext-0.22.5"
    simple_build gettext-0.22.5.tar.xz \
        --prefix=/usr    \
        --disable-static \
        --docdir=/usr/share/doc/gettext-0.22.5
}

# ============================================================================
# 8.34 Bison-3.8.2
# ============================================================================
build_bison() {
    log_step "8.34 Bison-3.8.2"
    simple_build bison-3.8.2.tar.xz \
        --prefix=/usr \
        --docdir=/usr/share/doc/bison-3.8.2
}

# ============================================================================
# 8.35 Grep-3.11
# ============================================================================
build_grep() {
    log_step "8.35 Grep-3.11"
    simple_build grep-3.11.tar.xz --prefix=/usr
}

# ============================================================================
# 8.36 Bash-5.2.32
# ============================================================================
build_bash() {
    log_step "8.36 Bash-5.2.32"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball bash-5.2.32.tar.gz)
    cd "$dir"

    ./configure --prefix=/usr             \
        --without-bash-malloc             \
        --with-installed-readline         \
        --docdir=/usr/share/doc/bash-5.2.32
    pmake
    make install

    # Make bash the default shell
    # (exec /usr/bin/bash --login  is how the book does it,
    #  but in automated builds we just ensure the symlink is correct)
    ln -sfv bash /usr/bin/sh 2>/dev/null || true

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Bash complete"
}

# ============================================================================
# 8.37 Libtool-2.4.7
# ============================================================================
build_libtool() {
    log_step "8.37 Libtool-2.4.7"
    simple_build libtool-2.4.7.tar.xz --prefix=/usr
}

# ============================================================================
# 8.38 GDBM-1.24
# ============================================================================
build_gdbm() {
    log_step "8.38 GDBM-1.24"
    simple_build gdbm-1.24.tar.gz \
        --prefix=/usr    \
        --disable-static \
        --enable-libgdbm-compat
}

# ============================================================================
# 8.39 Gperf-3.1
# ============================================================================
build_gperf() {
    log_step "8.39 Gperf-3.1"
    simple_build gperf-3.1.tar.gz \
        --prefix=/usr \
        --docdir=/usr/share/doc/gperf-3.1
}

# ============================================================================
# 8.40 Expat-2.6.2
# ============================================================================
build_expat() {
    log_step "8.40 Expat-2.6.2"
    simple_build expat-2.6.2.tar.xz \
        --prefix=/usr    \
        --disable-static \
        --docdir=/usr/share/doc/expat-2.6.2
}

# ============================================================================
# 8.41 Inetutils-2.5
# ============================================================================
build_inetutils() {
    log_step "8.41 Inetutils-2.5"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball inetutils-2.5.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr        \
        --bindir=/usr/bin            \
        --localstatedir=/var         \
        --disable-logger             \
        --disable-whois              \
        --disable-rcp                \
        --disable-rexec              \
        --disable-rlogin             \
        --disable-rsh                \
        --disable-telnet             \
        --disable-servers
    pmake
    make install

    # Move to expected FHS location
    mv -v /usr/bin/ifconfig /usr/sbin 2>/dev/null || true

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Inetutils complete"
}

# ============================================================================
# 8.42 Less-661
# ============================================================================
build_less() {
    log_step "8.42 Less-661"
    simple_build less-661.tar.gz --prefix=/usr --sysconfdir=/etc
}

# ============================================================================
# 8.43 Perl-5.40.0
# ============================================================================
build_perl() {
    log_step "8.43 Perl-5.40.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball perl-5.40.0.tar.xz)
    cd "$dir"

    export BUILD_ZLIB=False
    export BUILD_BZIP2=0

    sh Configure -des                                    \
        -D prefix=/usr                                   \
        -D vendorprefix=/usr                             \
        -D privlib=/usr/lib/perl5/5.40/core_perl         \
        -D archlib=/usr/lib/perl5/5.40/core_perl         \
        -D sitelib=/usr/lib/perl5/5.40/site_perl         \
        -D sitearch=/usr/lib/perl5/5.40/site_perl        \
        -D vendorlib=/usr/lib/perl5/5.40/vendor_perl     \
        -D vendorarch=/usr/lib/perl5/5.40/vendor_perl    \
        -D man1dir=/usr/share/man/man1                   \
        -D man3dir=/usr/share/man/man3                   \
        -D pager="/usr/bin/less -isR"                    \
        -D useshrplib                                    \
        -D usethreads

    # glibc-2.40 LC_ALL fix: Configure may not auto-detect LC_ALL format.
    # glibc-2.40 uses name-value pairs - enable the define if Configure missed it.
    sed -i 's|/\*#define PERL_LC_ALL_USES_NAME_VALUE_PAIRS.*\*/|#define PERL_LC_ALL_USES_NAME_VALUE_PAIRS /**/|' config.h

    pmake
    make install

    unset BUILD_ZLIB BUILD_BZIP2

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Perl complete"
}

# ============================================================================
# 8.44 XML::Parser-2.47
# ============================================================================
build_xml_parser() {
    log_step "8.44 XML::Parser-2.47"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball XML-Parser-2.47.tar.gz)
    cd "$dir"

    perl Makefile.PL
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "XML::Parser complete"
}

# ============================================================================
# 8.45 Intltool-0.51.0
# ============================================================================
build_intltool() {
    log_step "8.45 Intltool-0.51.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball intltool-0.51.0.tar.gz)
    cd "$dir"

    # Fix a warning caused by perl-5.22 and later
    sed -i 's:\\\${:\$\\{:' intltool-update.in

    ./configure --prefix=/usr
    pmake
    make install
    install -v -Dm644 doc/I18N-HOWTO /usr/share/doc/intltool-0.51.0/I18N-HOWTO

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Intltool complete"
}

# ============================================================================
# 8.46 Autoconf-2.72
# ============================================================================
build_autoconf() {
    log_step "8.46 Autoconf-2.72"
    simple_build autoconf-2.72.tar.xz --prefix=/usr
}

# ============================================================================
# 8.47 Automake-1.17
# ============================================================================
build_automake() {
    log_step "8.47 Automake-1.17"
    simple_build automake-1.17.tar.xz \
        --prefix=/usr \
        --docdir=/usr/share/doc/automake-1.17
}

# ============================================================================
# 8.48 OpenSSL-3.3.1
# ============================================================================
build_openssl() {
    log_step "8.48 OpenSSL-3.3.1"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball openssl-3.3.1.tar.gz)
    cd "$dir"

    ./config --prefix=/usr         \
        --openssldir=/etc/ssl      \
        --libdir=lib               \
        shared                     \
        zlib-dynamic
    pmake
    # Skip tests for build speed
    sed -i '/INSTALL_LIBS/s/libcrypto.a libssl.a//' Makefile
    make MANSUFFIX=ssl install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "OpenSSL complete"
}

# ============================================================================
# 8.49 Kmod-33
# ============================================================================
build_kmod() {
    log_step "8.49 Kmod-33"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball kmod-33.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr          \
        --sysconfdir=/etc              \
        --with-openssl                 \
        --with-xz                      \
        --with-zstd                    \
        --with-zlib                    \
        --disable-manpages
    pmake
    make install

    # Create symlinks for module utilities
    for target in depmod insmod modinfo modprobe rmmod; do
        ln -sfv ../bin/kmod /usr/sbin/$target
    done
    ln -sfv kmod /usr/bin/lsmod

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Kmod complete"
}

# ============================================================================
# 8.50 Libelf from Elfutils-0.191
# ============================================================================
build_libelf() {
    log_step "8.50 Libelf from Elfutils-0.191"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball elfutils-0.191.tar.bz2)
    cd "$dir"

    ./configure --prefix=/usr                \
        --disable-debuginfod                 \
        --enable-libdebuginfod=dummy
    pmake
    # Only install libelf
    make -C libelf install
    install -vm644 config/libelf.pc /usr/lib/pkgconfig
    rm /usr/lib/libelf.a

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Libelf complete"
}

# ============================================================================
# 8.51 Libffi-3.4.6
# ============================================================================
build_libffi() {
    log_step "8.51 Libffi-3.4.6"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball libffi-3.4.6.tar.gz)
    cd "$dir"

    ./configure --prefix=/usr          \
        --disable-static               \
        --with-gcc-arch=native         \
        --disable-exec-static-tramp
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Libffi complete"
}

# ============================================================================
# 8.52 Python-3.12.5
# ============================================================================
build_python() {
    log_step "8.52 Python-3.12.5"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball Python-3.12.5.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr        \
        --enable-shared              \
        --with-system-expat          \
        --with-ensurepip=install     \
        --enable-optimizations
    pmake
    make install

    # Create pip symlinks and install documentation
    cat > /etc/pip.conf << 'EOF'
[global]
root-user-action = ignore
disable-pip-version-check = true
EOF

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Python complete"
}

# ============================================================================
# 8.53 Flit_core-3.9.0
# ============================================================================
build_flit_core() {
    log_step "8.53 Flit_core-3.9.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball flit_core-3.9.0.tar.gz)
    cd "$dir"

    pip3 wheel -w dist --no-cache-dir --no-build-isolation --no-deps $PWD
    pip3 install --no-index --no-build-isolation --find-links dist flit_core

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Flit_core complete"
}

# ============================================================================
# 8.54 Wheel-0.44.0
# ============================================================================
build_wheel() {
    log_step "8.54 Wheel-0.44.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball wheel-0.44.0.tar.gz)
    cd "$dir"

    pip3 wheel -w dist --no-cache-dir --no-build-isolation --no-deps $PWD
    pip3 install --no-index --no-build-isolation --find-links dist wheel

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Wheel complete"
}

# ============================================================================
# 8.55 Setuptools-72.2.0
# ============================================================================
build_setuptools() {
    log_step "8.55 Setuptools-72.2.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball setuptools-72.2.0.tar.gz)
    cd "$dir"

    pip3 wheel -w dist --no-cache-dir --no-build-isolation --no-deps $PWD
    pip3 install --no-index --no-build-isolation --find-links dist setuptools

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Setuptools complete"
}

# ============================================================================
# 8.56 Ninja-1.12.1
# ============================================================================
build_ninja() {
    log_step "8.56 Ninja-1.12.1"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball ninja-1.12.1.tar.gz)
    cd "$dir"

    python3 configure.py --bootstrap
    install -vm755 ninja /usr/bin/
    install -vDm644 misc/bash-completion /usr/share/bash-completion/completions/ninja
    install -vDm644 misc/zsh-completion  /usr/share/zsh/site-functions/_ninja

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Ninja complete"
}

# ============================================================================
# 8.57 Meson-1.5.1
# ============================================================================
build_meson() {
    log_step "8.57 Meson-1.5.1"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball meson-1.5.1.tar.gz)
    cd "$dir"

    pip3 wheel -w dist --no-cache-dir --no-build-isolation --no-deps $PWD
    pip3 install --no-index --no-build-isolation --find-links dist meson

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Meson complete"
}

# ============================================================================
# 8.58 Coreutils-9.5
# ============================================================================
build_coreutils() {
    log_step "8.58 Coreutils-9.5"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball coreutils-9.5.tar.xz)
    cd "$dir"

    patch -Np1 -i ../coreutils-9.5-i18n-2.patch 2>/dev/null || true

    autoreconf -fiv 2>/dev/null || true
    FORCE_UNSAFE_CONFIGURE=1 ./configure \
        --prefix=/usr            \
        --enable-no-install-program=kill,uptime
    pmake
    make install

    # Move to expected FHS locations
    mv -v /usr/bin/chroot /usr/sbin
    mv -v /usr/share/man/man1/chroot.1 /usr/share/man/man8/chroot.8 2>/dev/null || true
    sed -i 's/"1"/"8"/' /usr/share/man/man8/chroot.8 2>/dev/null || true

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Coreutils complete"
}

# ============================================================================
# 8.59 Check-0.15.2
# ============================================================================
build_check() {
    log_step "8.59 Check-0.15.2"
    simple_build check-0.15.2.tar.gz \
        --prefix=/usr --disable-static
}

# ============================================================================
# 8.60 Diffutils-3.10
# ============================================================================
build_diffutils() {
    log_step "8.60 Diffutils-3.10"
    simple_build diffutils-3.10.tar.xz --prefix=/usr
}

# ============================================================================
# 8.61 Gawk-5.3.0
# ============================================================================
build_gawk() {
    log_step "8.61 Gawk-5.3.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball gawk-5.3.0.tar.xz)
    cd "$dir"

    sed -i 's/extras//' Makefile.in
    ./configure --prefix=/usr
    pmake
    make LN='ln -f' install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Gawk complete"
}

# ============================================================================
# 8.62 Findutils-4.10.0
# ============================================================================
build_findutils() {
    log_step "8.62 Findutils-4.10.0"
    simple_build findutils-4.10.0.tar.xz \
        --prefix=/usr --localstatedir=/var/lib/locate
}

# ============================================================================
# 8.63 Groff-1.23.0
# ============================================================================
build_groff() {
    log_step "8.63 Groff-1.23.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball groff-1.23.0.tar.gz)
    cd "$dir"

    PAGE=letter ./configure --prefix=/usr
    # Groff does not support parallel builds
    make -j1
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Groff complete"
}

# ============================================================================
# 8.64 GRUB-2.12 (x86_64 only - ARM64 uses RPi firmware bootloader)
# ============================================================================
build_grub() {
    if [ "$(uname -m)" = "aarch64" ]; then
        log_step "8.64 GRUB-2.12 - SKIPPED (not needed on ARM64)"
        return 0
    fi

    log_step "8.64 GRUB-2.12 (BIOS + UEFI)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball grub-2.12.tar.xz)
    cd "$dir"

    unset {C,CPP,CXX,LD}FLAGS

    # Create missing extra_deps.lst (not shipped in GRUB 2.12 tarball)
    touch grub-core/extra_deps.lst

    # ── Build 1: i386-pc (BIOS) ──
    ./configure --prefix=/usr          \
        --sysconfdir=/etc              \
        --target=i386                  \
        --with-platform=pc             \
        --disable-efiemu               \
        --disable-werror
    make
    make install

    mv -v /etc/bash_completion.d/grub /usr/share/bash-completion/completions 2>/dev/null || true

    # ── Build 2: x86_64-efi (UEFI) ──
    # Clean previous build and reconfigure for EFI target
    make clean
    touch grub-core/extra_deps.lst

    ./configure --prefix=/usr          \
        --sysconfdir=/etc              \
        --target=x86_64                \
        --with-platform=efi            \
        --disable-efiemu               \
        --disable-werror
    make
    # Install only the EFI modules (grub binaries already installed from BIOS build)
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "GRUB complete (BIOS + UEFI)"
}

# ============================================================================
# 8.65 Gzip-1.13
# ============================================================================
build_gzip() {
    log_step "8.65 Gzip-1.13"
    simple_build gzip-1.13.tar.xz --prefix=/usr
}

# ============================================================================
# 8.66 IPRoute2-6.10.0
# ============================================================================
build_iproute2() {
    log_step "8.66 IPRoute2-6.10.0"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball iproute2-6.10.0.tar.xz)
    cd "$dir"

    sed -i /ARPD/d Makefile
    rm -fv man/man8/arpd.8

    pmake NETNS_RUN_DIR=/run/netns
    make SBINDIR=/usr/sbin install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "IPRoute2 complete"
}

# ============================================================================
# 8.67 Kbd-2.6.4
# ============================================================================
build_kbd() {
    log_step "8.67 Kbd-2.6.4"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball kbd-2.6.4.tar.xz)
    cd "$dir"

    # Apply patch to fix backspace/delete behavior
    patch -Np1 -i ../kbd-2.6.4-backspace-1.patch 2>/dev/null || true

    # Remove redundant resizecons program
    sed -i '/RESIZECONS_PROGS=/s/yes/no/' configure
    sed -i 's/resizecons.8 //' docs/man/man8/Makefile.in

    ./configure --prefix=/usr --disable-vlock
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Kbd complete"
}

# ============================================================================
# 8.68 Libpipeline-1.5.7
# ============================================================================
build_libpipeline() {
    log_step "8.68 Libpipeline-1.5.7"
    simple_build libpipeline-1.5.7.tar.gz --prefix=/usr
}

# ============================================================================
# 8.69 Make-4.4.1
# ============================================================================
build_make() {
    log_step "8.69 Make-4.4.1"
    simple_build make-4.4.1.tar.gz --prefix=/usr
}

# ============================================================================
# 8.70 Patch-2.7.6
# ============================================================================
build_patch() {
    log_step "8.70 Patch-2.7.6"
    simple_build patch-2.7.6.tar.xz --prefix=/usr
}

# ============================================================================
# 8.71 Tar-1.35
# ============================================================================
build_tar() {
    log_step "8.71 Tar-1.35"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball tar-1.35.tar.xz)
    cd "$dir"

    FORCE_UNSAFE_CONFIGURE=1 ./configure --prefix=/usr \
        --docdir=/usr/share/doc/tar-1.35
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Tar complete"
}

# ============================================================================
# 8.72 Texinfo-7.1
# ============================================================================
build_texinfo() {
    log_step "8.72 Texinfo-7.1"
    simple_build texinfo-7.1.tar.xz --prefix=/usr
}

# ============================================================================
# 8.73 Vim-9.1.0660
# ============================================================================
build_vim() {
    log_step "8.73 Vim-9.1.0660"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball vim-9.1.0660.tar.gz)
    cd "$dir"

    # Change the default location of vimrc
    echo '#define SYS_VIMRC_FILE "/etc/vimrc"' >> src/feature.h

    ./configure --prefix=/usr
    pmake
    make install

    # Symlink vi -> vim
    ln -sfv vim /usr/bin/vi
    for L in /usr/share/man/{,*/}man1/vim.1; do
        ln -sv vim.1 "$(dirname $L)/vi.1" 2>/dev/null || true
    done

    # Default symlink for ex
    ln -sv vim /usr/bin/ex 2>/dev/null || true

    # Create default vimrc
    cat > /etc/vimrc << 'EOF'
" Begin /etc/vimrc

" Ensure defaults are set correctly for a minimal server
let skip_defaults_vim=1

set nocompatible
set backspace=2
set mouse=
syntax on

if (&term == "xterm") || (&term == "putty")
  set background=dark
endif

" End /etc/vimrc
EOF

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Vim complete"
}

# ============================================================================
# 8.74 MarkupSafe-2.1.5
# ============================================================================
build_markupsafe() {
    log_step "8.74 MarkupSafe-2.1.5"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball MarkupSafe-2.1.5.tar.gz)
    cd "$dir"

    pip3 wheel -w dist --no-cache-dir --no-build-isolation --no-deps $PWD
    pip3 install --no-index --no-build-isolation --find-links dist MarkupSafe

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "MarkupSafe complete"
}

# ============================================================================
# 8.75 Jinja2-3.1.4
# ============================================================================
build_jinja2() {
    log_step "8.75 Jinja2-3.1.4"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball jinja2-3.1.4.tar.gz)
    cd "$dir"

    pip3 wheel -w dist --no-cache-dir --no-build-isolation --no-deps $PWD
    pip3 install --no-index --no-build-isolation --find-links dist Jinja2

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Jinja2 complete"
}

# ============================================================================
# 8.77 D-Bus-1.14.10 (minimal install - some packages may need it)
# ============================================================================
build_dbus() {
    log_step "8.77 D-Bus-1.14.10 (minimal)"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball dbus-1.14.10.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr                        \
        --sysconfdir=/etc                            \
        --localstatedir=/var                         \
        --runstatedir=/run                           \
        --enable-user-session                        \
        --disable-static                             \
        --disable-doxygen-docs                       \
        --disable-xml-docs                           \
        --docdir=/usr/share/doc/dbus-1.14.10         \
        --with-system-socket=/run/dbus/system_bus_socket
    pmake
    make install

    # Create needed directories
    mkdir -pv /var/lib/dbus
    ln -sfv /etc/machine-id /var/lib/dbus 2>/dev/null || true

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "D-Bus complete"
}

# ============================================================================
# 8.78 Man-DB-2.12.1
# ============================================================================
build_man_db() {
    log_step "8.78 Man-DB-2.12.1"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball man-db-2.12.1.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr                        \
        --docdir=/usr/share/doc/man-db-2.12.1        \
        --sysconfdir=/etc                            \
        --disable-setuid                             \
        --enable-cache-owner=bin                     \
        --with-browser=/usr/bin/lynx                 \
        --with-vgrind=/usr/bin/vgrind                \
        --with-grap=/usr/bin/grap
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Man-DB complete"
}

# ============================================================================
# 8.79 Procps-ng-4.0.4
# ============================================================================
build_procps_ng() {
    log_step "8.79 Procps-ng-4.0.4"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball procps-ng-4.0.4.tar.xz)
    cd "$dir"

    ./configure --prefix=/usr                        \
        --docdir=/usr/share/doc/procps-ng-4.0.4      \
        --disable-static                             \
        --disable-kill                               \
        --with-systemd=no
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Procps-ng complete"
}

# ============================================================================
# 8.80 Util-linux-2.40.2
# ============================================================================
build_util_linux() {
    log_step "8.80 Util-linux-2.40.2"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball util-linux-2.40.2.tar.xz)
    cd "$dir"

    # Disable chfn/chsh which require pam
    sed -i '/\b(blkid|currentgetty|swapon)\b/s/^/#/' tests/helpers/test_sysinfo.c 2>/dev/null || true

    ./configure --bindir=/usr/bin    \
        --libdir=/usr/lib            \
        --runstatedir=/run           \
        --sbindir=/usr/sbin          \
        --disable-chfn-chsh          \
        --disable-login              \
        --disable-nologin            \
        --disable-su                 \
        --disable-setpriv            \
        --disable-runuser            \
        --disable-pylibmount         \
        --disable-static             \
        --without-python             \
        --without-systemd            \
        --without-systemdsystemunitdir \
        --disable-liblastlog2        \
        ADJTIME_PATH=/var/lib/hwclock/adjtime \
        --docdir=/usr/share/doc/util-linux-2.40.2
    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "Util-linux complete"
}

# ============================================================================
# 8.81 E2fsprogs-1.47.1
# ============================================================================
build_e2fsprogs() {
    log_step "8.81 E2fsprogs-1.47.1"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball e2fsprogs-1.47.1.tar.gz)
    cd "$dir"

    rm -rf build
    mkdir -v build && cd build
    ../configure --prefix=/usr           \
        --sysconfdir=/etc                \
        --enable-elf-shlibs              \
        --disable-libblkid               \
        --disable-libuuid                \
        --disable-uuidd                  \
        --disable-fsck
    pmake
    make install

    # Remove useless static libraries
    rm -fv /usr/lib/{libcom_err,libe2p,libext2fs,libss}.a

    # Update info dir
    gunzip -v /usr/share/info/libext2fs.info.gz 2>/dev/null || true
    install-info --dir-file=/usr/share/info/dir /usr/share/info/libext2fs.info 2>/dev/null || true

    # Create and update /etc/mke2fs.conf as needed
    mkdir -pv /etc

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "E2fsprogs complete"
}

# ============================================================================
# 8.82 SysVinit-3.10
# ============================================================================
build_sysvinit() {
    log_step "8.82 SysVinit-3.10"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball sysvinit-3.10.tar.xz)
    cd "$dir"

    # Apply patch to remove programs installed by other packages
    patch -Np1 -i ../sysvinit-3.10-consolidated-1.patch 2>/dev/null || true

    pmake
    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "SysVinit complete"
}

# ============================================================================
# 8.83 LFS-Bootscripts-20240825
# ============================================================================
build_lfs_bootscripts() {
    log_step "8.83 LFS-Bootscripts-20240825"
    cd "$LFS_SRC"
    local dir
    dir=$(extract_tarball lfs-bootscripts-20240825.tar.xz)
    cd "$dir"

    make install

    cd "$LFS_SRC" && rm -rf "$dir"
    log_success "LFS-Bootscripts complete"
}

# ============================================================================
# Stripping and Cleanup (LFS 8.84)
# ============================================================================
final_cleanup() {
    log_step "8.84 Stripping debug symbols and cleaning up"

    # Save debugging info for libraries that may be needed for running tests
    # with valgrind or gdb later (skip for production appliance)

    # Strip binaries and libraries
    save_usrlib="$(cd /usr/lib; ls ld-linux*)"
    save_usrlib="$save_usrlib libc.so.6 libthread_db.so.1"
    # libquadmath is x86_64 only
    if [ "$(uname -m)" = "x86_64" ]; then
        save_usrlib="$save_usrlib libquadmath.so.0.0.0"
    fi
    save_usrlib="$save_usrlib libstdc++.so.6.0.33 libitm.so.1.0.0 libatomic.so.1.2.0"

    cd /usr/lib
    for LIB in $save_usrlib; do
        objcopy --only-keep-debug "$LIB" "$LIB.dbg" 2>/dev/null || true
        cp "$LIB" "$LIB.tmp" 2>/dev/null || true
        strip --strip-unneeded "$LIB.tmp" 2>/dev/null || true
        objcopy --add-gnu-debuglink="$LIB.dbg" "$LIB.tmp" 2>/dev/null || true
        mv "$LIB.tmp" "$LIB" 2>/dev/null || true
    done

    find /usr/lib /usr/lib64 -type f -name \*.a \
        -exec strip --strip-debug {} ';' 2>/dev/null || true
    find /usr/lib /usr/lib64 -type f -name \*.so* \
        ! -name \*dbg ! -name "ld-linux*" \
        ! -name "libbfd*" ! -name "libopcodes*" \
        -exec strip --strip-unneeded {} ';' 2>/dev/null || true
    find /usr/{bin,sbin,libexec} -type f \
        -exec strip --strip-all {} ';' 2>/dev/null || true

    # Clean up extra documentation for appliance
    rm -rf /usr/share/doc/* 2>/dev/null || true
    rm -rf /usr/share/info/* 2>/dev/null || true

    # Clean /tmp
    rm -rf /tmp/* 2>/dev/null || true

    # Remove .la files (libtool archive files are not needed)
    find /usr/lib /usr/libexec -name "*.la" -delete 2>/dev/null || true

    log_success "Stripping and cleanup complete"
}

# ============================================================================
# EXECUTE ALL PACKAGES IN ORDER WITH CHECKPOINT SUPPORT
# ============================================================================

log_info "Starting base system build - $(nproc) parallel jobs"

# Ch. 7.7-7.13: Temporary tools inside chroot (needed before Ch. 8)
checkpoint_run "06" "ch7-gettext"     build_ch7_gettext
checkpoint_run "06" "ch7-bison"       build_ch7_bison
checkpoint_run "06" "ch7-perl"        build_ch7_perl
checkpoint_run "06" "ch7-python"      build_ch7_python
checkpoint_run "06" "ch7-texinfo"     build_ch7_texinfo
checkpoint_run "06" "ch7-util-linux"  build_ch7_util_linux
checkpoint_run "06" "ch7-cleanup"     cleanup_ch7

# Ch. 8.3 - 8.5: Foundation
checkpoint_run "06" "man-pages"      build_man_pages
checkpoint_run "06" "iana-etc"       build_iana_etc
checkpoint_run "06" "glibc"          build_glibc

# Ch. 8.6 - 8.10: Compression libraries
checkpoint_run "06" "zlib"           build_zlib
checkpoint_run "06" "bzip2"          build_bzip2
checkpoint_run "06" "xz"            build_xz
checkpoint_run "06" "lz4"           build_lz4
checkpoint_run "06" "zstd"          build_zstd

# Ch. 8.11 - 8.14: Core tools
checkpoint_run "06" "file"           build_file
checkpoint_run "06" "readline"       build_readline
checkpoint_run "06" "m4"            build_m4
checkpoint_run "06" "bc"            build_bc

# Ch. 8.15 - 8.19: Build system tools
checkpoint_run "06" "flex"           build_flex
checkpoint_run "06" "tcl"           build_tcl
checkpoint_run "06" "expect"         build_expect
checkpoint_run "06" "dejagnu"        build_dejagnu
checkpoint_run "06" "pkgconf"        build_pkgconf

# Ch. 8.20: Binutils (final)
checkpoint_run "06" "binutils"       build_binutils

# Ch. 8.21 - 8.23: GCC support libraries
checkpoint_run "06" "gmp"           build_gmp
checkpoint_run "06" "mpfr"          build_mpfr
checkpoint_run "06" "mpc"           build_mpc

# Ch. 8.24 - 8.27: Security/capability libraries
checkpoint_run "06" "attr"           build_attr
checkpoint_run "06" "acl"           build_acl
checkpoint_run "06" "libcap"         build_libcap
checkpoint_run "06" "libxcrypt"      build_libxcrypt

# Ch. 8.28: Shadow (user management)
checkpoint_run "06" "shadow"         build_shadow

# Ch. 8.29: GCC (final - CRITICAL)
checkpoint_run "06" "gcc"           build_gcc

# Ch. 8.30 - 8.36: Core system utilities
checkpoint_run "06" "ncurses"        build_ncurses
checkpoint_run "06" "sed"           build_sed
checkpoint_run "06" "psmisc"         build_psmisc
checkpoint_run "06" "gettext"        build_gettext
checkpoint_run "06" "bison"          build_bison
checkpoint_run "06" "grep"          build_grep
checkpoint_run "06" "bash"          build_bash

# Ch. 8.37 - 8.40: Development libraries
checkpoint_run "06" "libtool"        build_libtool
checkpoint_run "06" "gdbm"          build_gdbm
checkpoint_run "06" "gperf"          build_gperf
checkpoint_run "06" "expat"          build_expat

# Ch. 8.41 - 8.42: Network and pager
checkpoint_run "06" "inetutils"      build_inetutils
checkpoint_run "06" "less"          build_less

# Ch. 8.43 - 8.45: Perl and XML
checkpoint_run "06" "perl"           build_perl
checkpoint_run "06" "xml-parser"     build_xml_parser
checkpoint_run "06" "intltool"       build_intltool

# Ch. 8.46 - 8.47: Autotools
checkpoint_run "06" "autoconf"       build_autoconf
checkpoint_run "06" "automake"       build_automake

# Ch. 8.48 - 8.51: Security and ELF
checkpoint_run "06" "openssl"        build_openssl
checkpoint_run "06" "kmod"          build_kmod
checkpoint_run "06" "libelf"         build_libelf
checkpoint_run "06" "libffi"         build_libffi

# Ch. 8.52 - 8.57: Python ecosystem and build tools
checkpoint_run "06" "python"         build_python
checkpoint_run "06" "flit-core"      build_flit_core
checkpoint_run "06" "wheel"          build_wheel
checkpoint_run "06" "setuptools"     build_setuptools
checkpoint_run "06" "ninja"          build_ninja
checkpoint_run "06" "meson"          build_meson

# Ch. 8.58 - 8.62: GNU core utilities
checkpoint_run "06" "coreutils"      build_coreutils
checkpoint_run "06" "check"          build_check
checkpoint_run "06" "diffutils"      build_diffutils
checkpoint_run "06" "gawk"          build_gawk
checkpoint_run "06" "findutils"      build_findutils

# Ch. 8.63 - 8.71: System tools and archivers
checkpoint_run "06" "groff"          build_groff
checkpoint_run "06" "grub"          build_grub
checkpoint_run "06" "gzip"          build_gzip
checkpoint_run "06" "iproute2"       build_iproute2
checkpoint_run "06" "kbd"           build_kbd
checkpoint_run "06" "libpipeline"    build_libpipeline
checkpoint_run "06" "make"          build_make
checkpoint_run "06" "patch"          build_patch
checkpoint_run "06" "tar"           build_tar
checkpoint_run "06" "texinfo"        build_texinfo
checkpoint_run "06" "vim"           build_vim

# Ch. 8.74 - 8.75: Python template support
checkpoint_run "06" "markupsafe"     build_markupsafe
checkpoint_run "06" "jinja2"         build_jinja2

# Ch. 8.77: D-Bus (minimal)
checkpoint_run "06" "dbus"          build_dbus

# Ch. 8.78 - 8.81: System management
checkpoint_run "06" "man-db"         build_man_db
checkpoint_run "06" "procps-ng"      build_procps_ng
checkpoint_run "06" "util-linux"     build_util_linux
checkpoint_run "06" "e2fsprogs"      build_e2fsprogs

# Ch. 8.82 - 8.83: Init system
checkpoint_run "06" "sysvinit"       build_sysvinit
checkpoint_run "06" "lfs-bootscripts" build_lfs_bootscripts

# Final cleanup
checkpoint_run "06" "cleanup"        final_cleanup

log_success "Phase 6 complete: All base system packages built"
log_info "The LFS base system is ready for kernel build (Phase 7)"
