#!/bin/bash
# 01-download.sh - Download & verify all LFS 12.2 + BLFS source packages
# Retries failed downloads up to 3 times

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

log_phase "Phase 1: Download & Verify Sources"

WGET_LIST="$LFS_PROJECT_ROOT/packages/wget-list"
MD5SUMS="$LFS_PROJECT_ROOT/packages/md5sums"
SRC_DIR="$LFS_PROJECT_ROOT/packages/sources"

assert_file "$WGET_LIST" "wget-list not found at $WGET_LIST"
assert_file "$MD5SUMS"   "md5sums not found at $MD5SUMS"

mkdir -p "$SRC_DIR"

# Download all packages
log_step "Downloading source packages..."

TOTAL=$(grep -c '^http' "$WGET_LIST" || echo 0)
CURRENT=0
FAILED=0
FAILED_LIST=""

while IFS= read -r url; do
    # Skip empty lines and comments
    [[ -z "$url" || "$url" == \#* ]] && continue

    CURRENT=$((CURRENT + 1))
    FILENAME=$(basename "$url")

    if [ -f "$SRC_DIR/$FILENAME" ]; then
        echo -e "  [${CURRENT}/${TOTAL}] ${GREEN}exists${NC}  $FILENAME"
        continue
    fi

    echo -e "  [${CURRENT}/${TOTAL}] downloading $FILENAME..."

    RETRIES=0
    SUCCESS=false
    while [ $RETRIES -lt 3 ]; do
        if wget --timeout=60 --waitretry=5 --tries=1 --no-check-certificate \
                --continue -P "$SRC_DIR" "$url" 2>&1; then
            SUCCESS=true
            break
        fi
        RETRIES=$((RETRIES + 1))
        log_warn "  Retry $RETRIES/3 for $FILENAME"
        sleep 3
    done

    if ! $SUCCESS; then
        log_error "  Failed to download: $FILENAME"
        FAILED=$((FAILED + 1))
        FAILED_LIST="$FAILED_LIST\n  $FILENAME ($url)"
    fi
done < "$WGET_LIST"

if [ "$FAILED" -gt 0 ]; then
    log_error "$FAILED package(s) failed to download:"
    echo -e "$FAILED_LIST"
    die "Fix URLs in packages/wget-list and re-run."
fi

log_success "All $TOTAL packages downloaded"

# Verify checksums
log_step "Verifying checksums..."

cd "$SRC_DIR"
# Only check files that exist, skip missing (patches may not have checksum entries)
CHECKSUM_FAIL=0
while IFS='  ' read -r hash filename; do
    # Skip comments and blank lines
    [[ -z "$hash" || "$hash" == \#* ]] && continue
    if [ -f "$filename" ]; then
        ACTUAL=$(md5sum "$filename" | awk '{print $1}')
        if [ "$ACTUAL" = "$hash" ]; then
            echo -e "  ${GREEN}OK${NC}     $filename"
        else
            log_error "MISMATCH: $filename (expected $hash, got $ACTUAL)"
            CHECKSUM_FAIL=$((CHECKSUM_FAIL + 1))
        fi
    else
        log_warn "  File not found: $filename (skipping checksum)"
    fi
done < "$MD5SUMS"

if [ "$CHECKSUM_FAIL" -gt 0 ]; then
    die "$CHECKSUM_FAIL checksum(s) failed! Delete corrupted files and re-run."
fi

log_success "All checksums verified"
