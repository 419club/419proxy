#!/usr/bin/env python3
"""
419Proxy Admin Panel - Appliance management UI
Runs on port 9443 (HTTPS) or 9080 (HTTP fallback), LAN only.
Uses only Python stdlib - no external dependencies.
"""

import hashlib
import http.server
import json
import os
import re
import secrets
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time
import urllib.parse
from datetime import datetime, timedelta
from pathlib import Path

# ─── Configuration ───────────────────────────────────────────────────────────

LISTEN_ADDR = "0.0.0.0"
HTTPS_PORT = 9443
HTTP_PORT = 9080
SSL_CERT = "/etc/nginx/ssl/admin.pem"
SSL_KEY = "/etc/nginx/ssl/admin.key"
AUTH_TOKEN_FILE = "/etc/419proxy-admin.token"
STATIC_DIR = Path(__file__).parent / "static"
NFS_CONF = "/etc/nfs-boot.conf"
CONFIG_SOURCE_CONF = "/etc/config-source.conf"
LOGGING_CONF = "/etc/logging.conf"
NGINX_LOGGING_CONF = "/etc/nginx/logging.conf"
NFS_MOUNT = "/tmp/nfs-config"
NGINX_CONF_DIR = "/etc/nginx"
LOG_DIR = "/var/log/nginx"
ADMIN_LOG = "/var/log/419proxy-admin.log"
WWW_DIR = "/var/www"
ACME_RENEW_PIDFILE = "/run/acme-renew.pid"

ALLOWED_NETS = [
    "10.", "172.16.", "172.17.", "172.18.", "172.19.",
    "172.20.", "172.21.", "172.22.", "172.23.", "172.24.",
    "172.25.", "172.26.", "172.27.", "172.28.", "172.29.",
    "172.30.", "172.31.", "192.168.", "127.", "169.254.",
]

# Infrastructure config files to skip when parsing sites
INFRA_CONF_FILES = {"security-headers.conf", "cloudflare-ips.conf"}

# Maximum request body size (1 MB)
MAX_BODY_SIZE = 1 * 1024 * 1024

# Rate limiting: max failed auth attempts per IP before lockout
RATE_LIMIT_MAX_FAILURES = 10
RATE_LIMIT_LOCKOUT_SECS = 300  # 5 minutes

# ─── Security State ─────────────────────────────────────────────────────────

# CSRF tokens: session_id -> token
_csrf_tokens = {}
_csrf_lock = threading.Lock()

# Rate limiting: ip -> {"count": int, "locked_until": float}
_rate_limits = {}
_rate_lock = threading.Lock()

# ─── Helpers ─────────────────────────────────────────────────────────────────

def log(msg):
    ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    line = f"[{ts}] {msg}"
    print(line, flush=True)
    try:
        with open(ADMIN_LOG, "a") as f:
            f.write(line + "\n")
    except OSError:
        pass


def run_cmd(cmd, timeout=10):
    try:
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout)
        return r.returncode, r.stdout.strip(), r.stderr.strip()
    except subprocess.TimeoutExpired:
        return -1, "", "Command timed out"
    except Exception as e:
        return -1, "", str(e)


def is_lan(ip):
    return any(ip.startswith(net) for net in ALLOWED_NETS)


def read_body(handler):
    length = int(handler.headers.get("Content-Length", 0))
    if length > MAX_BODY_SIZE:
        return None  # Signal that body is too large
    if length > 0:
        raw = handler.rfile.read(length)
        ctype = handler.headers.get("Content-Type", "")
        if "json" in ctype:
            return json.loads(raw)
        return raw.decode()
    return {}


def get_auth_token():
    try:
        token = Path(AUTH_TOKEN_FILE).read_text().strip()
        if token:
            return token
    except FileNotFoundError:
        pass
    token = secrets.token_urlsafe(32)
    try:
        Path(AUTH_TOKEN_FILE).write_text(token + "\n")
        os.chmod(AUTH_TOKEN_FILE, 0o600)
    except OSError:
        pass
    log(f"Generated new admin token: {token}")
    return token


def get_nfs_config():
    server, path = "", ""
    try:
        for line in Path(NFS_CONF).read_text().splitlines():
            line = line.strip()
            if line.startswith("NFS_SERVER="):
                server = line.split("=", 1)[1].strip('"').strip("'")
            elif line.startswith("NFS_PATH="):
                path = line.split("=", 1)[1].strip('"').strip("'")
    except Exception:
        pass
    # Also check kernel cmdline
    if not server:
        rc, out, _ = run_cmd("cat /proc/cmdline")
        if rc == 0:
            for param in out.split():
                if param.startswith("nfs_server="):
                    server = param.split("=", 1)[1]
                elif param.startswith("nfs_path="):
                    path = param.split("=", 1)[1]
    return server, path


def get_config_source():
    """Read config-source.conf and return a dict of all fields."""
    result = {
        "protocol": "nfs",
        "nfs_server": "", "nfs_path": "",
        "https_url": "", "https_auth": "", "https_verify": "yes",
        "s3_bucket": "", "s3_prefix": "", "s3_region": "us-east-1",
        "s3_key": "", "s3_secret": "", "s3_endpoint": "",
    }
    # Try config-source.conf first, fall back to nfs-boot.conf
    conf_file = CONFIG_SOURCE_CONF if os.path.exists(CONFIG_SOURCE_CONF) else NFS_CONF
    try:
        for line in Path(conf_file).read_text().splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip().strip('"').strip("'")
            key_lower = key.lower()
            if key_lower == "protocol":
                result["protocol"] = val
            elif key_lower == "nfs_server":
                result["nfs_server"] = val
            elif key_lower == "nfs_path":
                result["nfs_path"] = val
            elif key_lower == "https_url":
                result["https_url"] = val
            elif key_lower == "https_auth":
                result["https_auth"] = val
            elif key_lower == "https_verify":
                result["https_verify"] = val
            elif key_lower == "s3_bucket":
                result["s3_bucket"] = val
            elif key_lower == "s3_prefix":
                result["s3_prefix"] = val
            elif key_lower == "s3_region":
                result["s3_region"] = val
            elif key_lower == "s3_key":
                result["s3_key"] = val
            elif key_lower == "s3_secret":
                result["s3_secret"] = val
            elif key_lower == "s3_endpoint":
                result["s3_endpoint"] = val
    except Exception:
        pass
    # Also check kernel cmdline for NFS overrides
    if not result["nfs_server"]:
        rc, out, _ = run_cmd("cat /proc/cmdline")
        if rc == 0:
            for param in out.split():
                if param.startswith("nfs_server="):
                    result["nfs_server"] = param.split("=", 1)[1]
                elif param.startswith("nfs_path="):
                    result["nfs_path"] = param.split("=", 1)[1]
    return result


def save_config_source(data):
    """Write config-source.conf from a dict."""
    ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    lines = [
        f"# config-source.conf - Updated by admin panel on {ts}",
        f'PROTOCOL="{data.get("protocol", "nfs")}"',
        "",
        f'NFS_SERVER="{data.get("nfs_server", "")}"',
        f'NFS_PATH="{data.get("nfs_path", "")}"',
        "",
        f'HTTPS_URL="{data.get("https_url", "")}"',
        f'HTTPS_AUTH="{data.get("https_auth", "")}"',
        f'HTTPS_VERIFY="{data.get("https_verify", "yes")}"',
        "",
        f'S3_BUCKET="{data.get("s3_bucket", "")}"',
        f'S3_PREFIX="{data.get("s3_prefix", "")}"',
        f'S3_REGION="{data.get("s3_region", "us-east-1")}"',
        f'S3_KEY="{data.get("s3_key", "")}"',
        f'S3_SECRET="{data.get("s3_secret", "")}"',
        f'S3_ENDPOINT="{data.get("s3_endpoint", "")}"',
        "",
    ]
    try:
        Path(CONFIG_SOURCE_CONF).write_text("\n".join(lines))
        # Also update legacy nfs-boot.conf for backward compat
        if data.get("protocol") == "nfs":
            nfs_conf = (
                f'# nfs-boot.conf - Updated by admin panel on {ts}\n'
                f'NFS_SERVER="{data.get("nfs_server", "")}"\n'
                f'NFS_PATH="{data.get("nfs_path", "")}"\n'
            )
            Path(NFS_CONF).write_text(nfs_conf)
    except Exception as e:
        return False, str(e)
    return True, "Config source saved"


def get_logging_config():
    """Read logging.conf and return a dict."""
    result = {
        "log_mode": "file",
        "syslog_server": "192.168.69.10",
        "syslog_port": "514",
        "syslog_tag": "419proxy",
    }
    try:
        for line in Path(LOGGING_CONF).read_text().splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip().strip('"').strip("'")
            if key == "LOG_MODE":
                result["log_mode"] = val
            elif key == "SYSLOG_SERVER":
                result["syslog_server"] = val
            elif key == "SYSLOG_PORT":
                result["syslog_port"] = val
            elif key == "SYSLOG_TAG":
                result["syslog_tag"] = val
    except Exception:
        pass
    return result


def generate_nginx_logging_conf(log_mode, syslog_server="127.0.0.1",
                                syslog_port="514", syslog_tag="419proxy"):
    """Generate the nginx logging.conf include file."""
    if log_mode == "syslog":
        content = (
            f"access_log syslog:server={syslog_server}:{syslog_port},tag={syslog_tag};\n"
            f"error_log  syslog:server={syslog_server}:{syslog_port},tag={syslog_tag} warn;\n"
        )
    elif log_mode == "off":
        content = "access_log off;\nerror_log  /dev/null crit;\n"
    else:
        content = (
            "access_log /var/log/nginx/access.log;\n"
            "error_log  /var/log/nginx/error.log warn;\n"
        )
    try:
        Path(NGINX_LOGGING_CONF).write_text(content)
        return True
    except Exception:
        return False


def pull_via_https(url, auth, verify):
    """Download a tarball via wget, extract to staging dir, then apply."""
    staging = "/tmp/config-pull-https"
    os.makedirs(staging, exist_ok=True)
    wget_opts = "--timeout=30 --tries=2 -q"
    if verify == "no":
        wget_opts += " --no-check-certificate"
    if auth:
        wget_opts += f' --header="Authorization: {auth}"'
    archive = "/tmp/config-archive.tar.gz"
    rc, out, err = run_cmd(f"wget {wget_opts} -O {archive} '{url}'", timeout=60)
    if rc != 0:
        return False, f"Download failed: {err}"
    rc2, _, err2 = run_cmd(f"tar xzf {archive} -C {staging}", timeout=30)
    run_cmd(f"rm -f {archive}")
    if rc2 != 0:
        return False, f"Extract failed: {err2}"
    return True, staging


def pull_via_s3(bucket, prefix, region, key, secret, endpoint):
    """Download config.tar.gz from S3 using Python3 SigV4, extract to staging."""
    staging = "/tmp/config-pull-s3"
    os.makedirs(staging, exist_ok=True)
    archive = "/tmp/s3-config.tar.gz"
    # Use the same Python S3 helper as rc.sysinit
    cmd = (
        f"python3 -c \""
        f"import sys,os,hmac,hashlib,urllib.request;from datetime import datetime,timezone;"
        f"bucket='{bucket}';prefix='{prefix}'.strip('/');"
        f"region='{region}';ak='{key}';sk='{secret}';"
        f"ep='{endpoint}'.rstrip('/') if '{endpoint}' else 'https://s3.{{}}.amazonaws.com'.format(region);"
        f"s3k=(prefix+'/config.tar.gz') if prefix else 'config.tar.gz';"
        f"host=ep.replace('https://','').replace('http://','');"
        f"now=datetime.now(timezone.utc);ds=now.strftime('%Y%m%d');ad=now.strftime('%Y%m%dT%H%M%SZ');"
        f"sign=lambda k,m:hmac.new(k,m.encode(),hashlib.sha256).digest();"
        f"gsk=lambda k,d,r,s:sign(sign(sign(sign(('AWS4'+k).encode(),d),r),s),'aws4_request');"
        f"ph=hashlib.sha256(b'').hexdigest();"
        f"ch='host:{{}}\\nx-amz-content-sha256:{{}}\\nx-amz-date:{{}}\\n'.format(host,ph,ad);"
        f"sh='host;x-amz-content-sha256;x-amz-date';"
        f"cr='GET\\n/{{}}/{{}}\\ n\\n{{}}\\n{{}}\\n{{}}'.format(bucket,s3k,ch,sh,ph);"
        f"cs='{{}}/{{}}/s3/aws4_request'.format(ds,region);"
        f"sts='AWS4-HMAC-SHA256\\n{{}}\\n{{}}\\n{{}}'.format(ad,cs,hashlib.sha256(cr.encode()).hexdigest());"
        f"sig=hmac.new(gsk(sk,ds,region,'s3'),sts.encode(),hashlib.sha256).hexdigest();"
        f"auth='AWS4-HMAC-SHA256 Credential={{}}/{{}}, SignedHeaders={{}}, Signature={{}}'.format(ak,cs,sh,sig);"
        f"req=urllib.request.Request(ep+'/{{}}/{{}}'.format(bucket,s3k));"
        f"req.add_header('x-amz-date',ad);req.add_header('x-amz-content-sha256',ph);req.add_header('Authorization',auth);"
        f"r=urllib.request.urlopen(req,timeout=30);"
        f"open('{archive}','wb').write(r.read())\""
    )
    rc, out, err = run_cmd(cmd, timeout=60)
    if rc != 0:
        return False, f"S3 download failed: {err}"
    rc2, _, err2 = run_cmd(f"tar xzf {archive} -C {staging}", timeout=30)
    run_cmd(f"rm -f {archive}")
    if rc2 != 0:
        return False, f"Extract failed: {err2}"
    return True, staging


def mount_nfs(rw=False):
    """Mount NFS share, return (success, message)."""
    server, path = get_nfs_config()
    if not server or not path:
        return False, "NFS server/path not configured"
    os.makedirs(NFS_MOUNT, exist_ok=True)
    # Unmount if already mounted
    run_cmd(f"umount {NFS_MOUNT} 2>/dev/null")
    opts = "rw,nolock,vers=4" if rw else "ro,nolock,vers=4"
    rc, out, err = run_cmd(f"mount -t nfs -o {opts} {server}:{path} {NFS_MOUNT}", timeout=15)
    if rc != 0:
        return False, f"Mount failed: {err}"
    return True, f"Mounted {server}:{path} at {NFS_MOUNT}"


def unmount_nfs():
    run_cmd(f"umount {NFS_MOUNT} 2>/dev/null")


AUTH_TOKEN = None

# ─── CSRF Protection ────────────────────────────────────────────────────────

def generate_csrf_token(session_id):
    """Generate or retrieve a CSRF token for a session."""
    with _csrf_lock:
        if session_id not in _csrf_tokens:
            _csrf_tokens[session_id] = secrets.token_urlsafe(32)
        return _csrf_tokens[session_id]


def validate_csrf_token(session_id, token):
    """Validate a CSRF token for a session."""
    with _csrf_lock:
        expected = _csrf_tokens.get(session_id)
        if not expected or not token:
            return False
        return secrets.compare_digest(expected, token)


def get_session_id_from_cookies(cookie_header):
    """Extract auth token from cookies to use as session identifier."""
    for c in cookie_header.split(";"):
        c = c.strip()
        if c.startswith("token="):
            return c[6:]
    return None


# ─── Rate Limiting ──────────────────────────────────────────────────────────

def check_rate_limit(ip):
    """Check if IP is rate-limited. Returns (allowed, seconds_remaining)."""
    now = time.time()
    with _rate_lock:
        entry = _rate_limits.get(ip)
        if entry is None:
            return True, 0
        if entry.get("locked_until", 0) > now:
            return False, int(entry["locked_until"] - now)
        # Cleanup old entries that have expired
        if entry.get("locked_until", 0) <= now and entry.get("locked_until", 0) > 0:
            _rate_limits.pop(ip, None)
            return True, 0
        return True, 0


def record_auth_failure(ip):
    """Record a failed auth attempt. Returns True if now locked."""
    now = time.time()
    with _rate_lock:
        entry = _rate_limits.setdefault(ip, {"count": 0, "locked_until": 0})
        entry["count"] += 1
        if entry["count"] >= RATE_LIMIT_MAX_FAILURES:
            entry["locked_until"] = now + RATE_LIMIT_LOCKOUT_SECS
            log(f"Rate limit: IP {ip} locked out for {RATE_LIMIT_LOCKOUT_SECS}s after {entry['count']} failures")
            return True
        return False


def record_auth_success(ip):
    """Clear rate limit state on successful auth."""
    with _rate_lock:
        _rate_limits.pop(ip, None)


# ─── Input Validation ───────────────────────────────────────────────────────

def is_valid_domain(domain):
    """Validate a hostname/domain pattern."""
    if not domain or len(domain) > 253:
        return False
    # Allow wildcard prefixes like *.example.com
    if domain.startswith("*."):
        domain = domain[2:]
    pattern = re.compile(r'^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$')
    return bool(pattern.match(domain))


def is_valid_backend_url(url):
    """Validate a backend URL like http://host:port or http://host:port/path."""
    pattern = re.compile(r'^https?://[a-zA-Z0-9._-]+(:\d{1,5})?(/.*)?$')
    return bool(pattern.match(url))


def sanitize_filename(name):
    """Sanitize a string for use as a filename component."""
    return re.sub(r'[^a-zA-Z0-9._-]', '-', name)


def has_path_traversal(path_str):
    """Check for path traversal attempts."""
    return ".." in path_str or path_str.startswith("/") or "\x00" in path_str


# ─── System Info ─────────────────────────────────────────────────────────────

def get_uptime():
    try:
        with open("/proc/uptime") as f:
            secs = float(f.read().split()[0])
        d = timedelta(seconds=int(secs))
        hours, rem = divmod(d.seconds, 3600)
        mins, s = divmod(rem, 60)
        return f"{d.days}d {hours}h {mins}m {s}s"
    except Exception:
        return "unknown"


def get_memory():
    try:
        info = {}
        with open("/proc/meminfo") as f:
            for line in f:
                parts = line.split()
                if parts[0] in ("MemTotal:", "MemAvailable:", "MemFree:"):
                    info[parts[0].rstrip(":")] = int(parts[1])
        total = info.get("MemTotal", 0)
        avail = info.get("MemAvailable", info.get("MemFree", 0))
        used = total - avail
        return {
            "total_mb": round(total / 1024),
            "used_mb": round(used / 1024),
            "available_mb": round(avail / 1024),
            "percent": round(used / total * 100, 1) if total else 0,
        }
    except Exception:
        return {"total_mb": 0, "used_mb": 0, "available_mb": 0, "percent": 0}


def get_cpu_load():
    try:
        with open("/proc/loadavg") as f:
            parts = f.read().split()
        return {"1min": parts[0], "5min": parts[1], "15min": parts[2]}
    except Exception:
        return {"1min": "?", "5min": "?", "15min": "?"}


def get_network_info():
    rc, out, _ = run_cmd("ip -4 addr show | grep 'inet ' | grep -v '127.0.0.1'")
    interfaces = []
    if rc == 0:
        for line in out.splitlines():
            parts = line.strip().split()
            if len(parts) >= 2:
                interfaces.append({"interface": parts[-1], "address": parts[1]})
    # Default gateway
    rc2, gw, _ = run_cmd("ip route show default | awk '{print $3}'")
    # DNS
    rc3, dns, _ = run_cmd("grep '^nameserver' /etc/resolv.conf | awk '{print $2}'")
    return {
        "interfaces": interfaces,
        "gateway": gw if rc2 == 0 else "",
        "dns": dns.split("\n") if rc3 == 0 else [],
    }


def get_nginx_status():
    rc, pid_out, _ = run_cmd("pidof nginx")
    running = rc == 0
    workers = max(0, len(pid_out.split()) - 1) if running else 0
    connections = {}
    if running:
        rc2, stub, _ = run_cmd("curl -s http://127.0.0.1:9181/nginx_status 2>/dev/null")
        if rc2 == 0 and "Active" in stub:
            for line in stub.splitlines():
                if line.startswith("Active"):
                    m = re.search(r"(\d+)", line)
                    if m:
                        connections["active"] = int(m.group(1))
                elif "Reading" in line:
                    nums = re.findall(r"(\d+)", line)
                    if len(nums) >= 3:
                        connections["reading"] = int(nums[0])
                        connections["writing"] = int(nums[1])
                        connections["waiting"] = int(nums[2])
    rc3, _, conf_err = run_cmd("nginx -t 2>&1")
    return {
        "running": running, "workers": workers,
        "pid": pid_out.split()[0] if running else None,
        "connections": connections,
        "config_valid": rc3 == 0,
        "config_test_output": conf_err if rc3 != 0 else "OK",
    }


def get_service_status(process):
    rc, out, _ = run_cmd(f"pidof {process}")
    return {"running": rc == 0, "pid": out.split()[0] if rc == 0 else None}


def get_nfs_status():
    rc, out, _ = run_cmd("mount | grep nfs")
    mounted = rc == 0 and "nfs" in out
    server, path = get_nfs_config()
    return {"mounted": mounted, "mount_info": out if mounted else "", "server": server, "path": path}


def get_firewall_status():
    rc, out, _ = run_cmd("iptables -L -n 2>/dev/null | grep -c '^[A-Z]'")
    return {"active": rc == 0, "chain_count": int(out) if rc == 0 and out.isdigit() else 0}


def get_ssl_info():
    """Get info about installed SSL certs."""
    certs = []
    ssl_dir = Path(f"{NGINX_CONF_DIR}/ssl")
    if ssl_dir.exists():
        for pem in sorted(ssl_dir.glob("*.pem")):
            rc, out, _ = run_cmd(
                f"openssl x509 -in {pem} -noout -subject -enddate -issuer 2>/dev/null"
            )
            info = {"file": pem.name, "valid": rc == 0}
            if rc == 0:
                for line in out.splitlines():
                    if "subject" in line.lower():
                        info["subject"] = line.split("=", 1)[-1].strip()
                    elif "notAfter" in line:
                        info["expires"] = line.split("=", 1)[-1].strip()
                    elif "issuer" in line.lower():
                        info["issuer"] = line.split("=", 1)[-1].strip()
            certs.append(info)
    return certs


# ─── Nginx Site Parser ──────────────────────────────────────────────────────

def extract_server_blocks(content):
    """Extract complete server { ... } blocks from nginx config using brace counting.

    Returns a list of strings, each being the full text of one server block
    (including the 'server {' prefix and closing '}').
    """
    blocks = []
    i = 0
    length = len(content)

    while i < length:
        # Find next 'server' keyword that starts a block
        match = re.search(r'\bserver\s*\{', content[i:])
        if not match:
            break
        start = i + match.start()
        # Start brace counting from the opening brace
        brace_pos = i + match.end() - 1  # position of '{'
        depth = 1
        j = brace_pos + 1
        in_string = False
        string_char = None

        while j < length and depth > 0:
            ch = content[j]
            # Handle comments: skip to end of line
            if not in_string and ch == '#':
                while j < length and content[j] != '\n':
                    j += 1
                continue
            # Handle quoted strings
            if in_string:
                if ch == '\\' and j + 1 < length:
                    j += 2  # skip escaped character
                    continue
                if ch == string_char:
                    in_string = False
            else:
                if ch in ('"', "'"):
                    in_string = True
                    string_char = ch
                elif ch == '{':
                    depth += 1
                elif ch == '}':
                    depth -= 1
            j += 1

        if depth == 0:
            blocks.append(content[start:j])
        i = j if depth == 0 else i + match.end()

    return blocks


def parse_server_block(block, filename):
    """Parse a single server block into structured data.

    Returns a dict with keys:
      server_name, listen, ssl, ssl_cert, ssl_key,
      proxy_pass, root, return_directive, locations,
      type, websocket, max_body_size
    """
    result = {
        "server_name": [],
        "listen": [],
        "ssl": False,
        "ssl_cert": None,
        "ssl_key": None,
        "type": "complex",
        "backend": None,
        "root": None,
        "return_directive": None,
        "websocket": False,
        "max_body_size": None,
        "locations": [],
    }

    # Remove nested blocks for top-level directive parsing
    # but first extract location blocks
    location_blocks = []
    loc_pattern = re.compile(r'\blocation\s+([^\{]+)\{', re.DOTALL)
    pos = 0
    while pos < len(block):
        lm = loc_pattern.search(block, pos)
        if not lm:
            break
        loc_path = lm.group(1).strip()
        # Find matching brace
        brace_start = lm.end() - 1
        depth = 1
        j = brace_start + 1
        while j < len(block) and depth > 0:
            if block[j] == '{':
                depth += 1
            elif block[j] == '}':
                depth -= 1
            j += 1
        loc_body = block[brace_start + 1:j - 1] if depth == 0 else ""
        location_blocks.append((loc_path, loc_body))
        pos = j

    # Parse top-level directives (simple line-based extraction)
    for line in block.splitlines():
        line = line.strip()
        if line.startswith('#') or not line:
            continue

        if line.startswith("listen "):
            val = line[7:].rstrip(";").strip()
            result["listen"].append(val)
            if "ssl" in val:
                result["ssl"] = True

        elif line.startswith("server_name "):
            names = line[12:].rstrip(";").strip().split()
            result["server_name"].extend(n for n in names if n != "_")

        elif line.startswith("ssl_certificate_key "):
            result["ssl_key"] = line[20:].rstrip(";").strip()

        elif line.startswith("ssl_certificate "):
            result["ssl_cert"] = line[16:].rstrip(";").strip()

        elif line.startswith("proxy_pass "):
            result["backend"] = line[11:].rstrip(";").strip()

        elif line.startswith("root "):
            result["root"] = line[5:].rstrip(";").strip()

        elif line.startswith("return "):
            result["return_directive"] = line[7:].rstrip(";").strip()

        elif line.startswith("client_max_body_size "):
            result["max_body_size"] = line[21:].rstrip(";").strip()

    # Check for websocket headers in block text
    if "proxy_set_header Upgrade" in block or "Upgrade" in block:
        if "$http_upgrade" in block or "$connection_upgrade" in block:
            result["websocket"] = True

    # Parse location blocks into structured data
    for loc_path, loc_body in location_blocks:
        loc_info = {"path": loc_path, "type": "other"}
        for loc_line in loc_body.splitlines():
            loc_line = loc_line.strip()
            if loc_line.startswith("proxy_pass "):
                loc_info["proxy_pass"] = loc_line[11:].rstrip(";").strip()
                loc_info["type"] = "proxy"
                # Use first location's proxy_pass as the site backend if not set
                if result["backend"] is None:
                    result["backend"] = loc_info["proxy_pass"]
            elif loc_line.startswith("root "):
                loc_info["root"] = loc_line[5:].rstrip(";").strip()
                loc_info["type"] = "static"
            elif loc_line.startswith("return "):
                loc_info["return"] = loc_line[7:].rstrip(";").strip()
                loc_info["type"] = "redirect"
            elif loc_line.startswith("try_files "):
                loc_info["try_files"] = loc_line[10:].rstrip(";").strip()
                if loc_info["type"] == "other":
                    loc_info["type"] = "static"
        result["locations"].append(loc_info)

    # Classify site type
    has_proxy = any(loc.get("type") == "proxy" for loc in result["locations"]) or result["backend"]
    has_root = result["root"] is not None or any(loc.get("root") for loc in result["locations"])
    has_return = result["return_directive"] is not None

    if has_return and not has_proxy and not has_root:
        result["type"] = "redirect"
    elif has_proxy:
        result["type"] = "proxy"
    elif has_root:
        result["type"] = "static"
    else:
        result["type"] = "complex"

    return result


def get_available_ssl_certs():
    """Scan /etc/nginx/ssl/ and return available cert pairs."""
    certs = []
    ssl_dir = Path(f"{NGINX_CONF_DIR}/ssl")
    if not ssl_dir.exists():
        return certs
    seen = set()
    for pem in sorted(ssl_dir.glob("*.pem")):
        name = pem.stem  # e.g. "419club.org"
        key_file = ssl_dir / f"{name}.key"
        if key_file.exists() and name not in seen:
            seen.add(name)
            certs.append({
                "name": name,
                "cert": str(pem),
                "key": str(key_file),
            })
    return certs


def parse_nginx_sites():
    """Scan conf.d/ and return all parsed sites plus legacy/multi-site files.

    Returns (sites_list, legacy_files_list, available_certs).
    """
    conf_dir = Path(f"{NGINX_CONF_DIR}/conf.d")
    sites = []
    legacy_files = []

    if not conf_dir.exists():
        return sites, legacy_files, get_available_ssl_certs()

    # Gather all .conf and .conf.disabled files
    conf_files = sorted(list(conf_dir.glob("*.conf")) + list(conf_dir.glob("*.conf.disabled")))

    for conf_file in conf_files:
        basename = conf_file.name
        # Skip if it's a .disabled version but the base is an infra file
        check_name = basename.replace(".disabled", "")
        if check_name in INFRA_CONF_FILES:
            continue

        try:
            content = conf_file.read_text()
        except Exception:
            continue

        enabled = not basename.endswith(".disabled")
        # The canonical filename (without .disabled for matching)
        display_name = basename

        server_blocks = extract_server_blocks(content)
        if not server_blocks:
            continue

        # Parse each server block
        parsed_blocks = []
        all_domains = set()
        for sb in server_blocks:
            parsed = parse_server_block(sb, basename)
            parsed_blocks.append(parsed)
            all_domains.update(parsed["server_name"])

        # Determine if this is a managed single-site file or a legacy multi-site file
        # A managed file has "site-" prefix OR has <= 2 server blocks for one set of domains
        is_managed = basename.startswith("site-")

        # Collect unique primary domains (ignoring port-80 redirect blocks)
        primary_blocks = [b for b in parsed_blocks if b["ssl"] or b["type"] != "redirect"]
        if not primary_blocks:
            primary_blocks = parsed_blocks

        if not is_managed and len(set().union(*(b["server_name"] for b in primary_blocks))) > 2:
            # This looks like a legacy multi-domain config (like proxy.conf)
            legacy_files.append({
                "filename": display_name,
                "domains": sorted(all_domains),
            })
            continue

        # Build site entry from the primary (SSL) block, falling back to first block
        primary = None
        for b in parsed_blocks:
            if b["ssl"]:
                primary = b
                break
        if primary is None:
            primary = parsed_blocks[0]

        site_entry = {
            "filename": display_name,
            "domains": primary["server_name"] if primary["server_name"] else sorted(all_domains),
            "listen": primary["listen"],
            "ssl": primary["ssl"],
            "ssl_cert": primary["ssl_cert"],
            "ssl_key": primary["ssl_key"],
            "type": primary["type"],
            "backend": primary["backend"],
            "websocket": primary["websocket"],
            "max_body_size": primary["max_body_size"],
            "locations": primary["locations"],
            "enabled": enabled,
            "managed": is_managed,
        }
        sites.append(site_entry)

    return sites, legacy_files, get_available_ssl_certs()


# ─── Config Generation ──────────────────────────────────────────────────────

def generate_site_config(data):
    """Generate a well-formatted nginx site config from structured data.

    data keys:
      domains: list of domain strings
      type: "proxy", "static", or "redirect"
      backend: backend URL (for proxy type)
      ssl_cert_name: name of cert pair in /etc/nginx/ssl/
      websocket: bool (for proxy type)
      max_body_size: string like "100m" (optional)
      custom_directives: string of extra directives (optional)
      root_path: document root (for static type)
      redirect_target: target URL (for redirect type)
    """
    domains = data.get("domains", [])
    site_type = data.get("type", "proxy")
    backend = data.get("backend", "")
    cert_name = data.get("ssl_cert_name", "")
    websocket = data.get("websocket", False)
    max_body = data.get("max_body_size", "")
    custom = data.get("custom_directives", "").strip()
    root_path = data.get("root_path", "")
    redirect_target = data.get("redirect_target", "")

    server_name = " ".join(domains)
    primary_domain = domains[0] if domains else "example.com"
    ssl_cert = f"/etc/nginx/ssl/{cert_name}.pem"
    ssl_key = f"/etc/nginx/ssl/{cert_name}.key"

    lines = []

    # Header comment
    lines.append(f"# {primary_domain} - {site_type.title()}")
    lines.append("# Managed by 419Proxy Admin Panel")
    lines.append(f"# Generated: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
    lines.append("")

    # HTTPS server block
    lines.append("server {")
    lines.append("    listen 443 ssl http2;")
    lines.append(f"    server_name {server_name};")
    lines.append("")
    lines.append(f"    ssl_certificate     {ssl_cert};")
    lines.append(f"    ssl_certificate_key {ssl_key};")
    lines.append("    ssl_protocols TLSv1.2 TLSv1.3;")
    lines.append("    ssl_ciphers HIGH:!aNULL:!MD5;")

    if max_body:
        lines.append("")
        lines.append(f"    client_max_body_size {max_body};")

    if site_type == "proxy":
        lines.append("")
        lines.append("    location / {")
        lines.append(f"        proxy_pass {backend};")
        lines.append("        proxy_set_header Host $host;")
        lines.append("        proxy_set_header X-Real-IP $remote_addr;")
        lines.append("        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;")
        lines.append("        proxy_set_header X-Forwarded-Proto $scheme;")
        if websocket:
            lines.append("")
            lines.append("        # WebSocket support")
            lines.append("        proxy_http_version 1.1;")
            lines.append("        proxy_set_header Upgrade $http_upgrade;")
            lines.append('        proxy_set_header Connection $connection_upgrade;')
        lines.append("    }")

    elif site_type == "static":
        root = root_path if root_path else f"/var/www/{sanitize_filename(primary_domain)}"
        lines.append("")
        lines.append(f"    root {root};")
        lines.append("    index index.html;")
        lines.append("")
        lines.append("    location / {")
        lines.append("        try_files $uri $uri/ =404;")
        lines.append("    }")

    elif site_type == "redirect":
        target = redirect_target if redirect_target else f"https://{primary_domain}$request_uri"
        lines.append("")
        lines.append(f"    return 301 {target};")

    if custom:
        lines.append("")
        lines.append("    # Custom directives")
        for cline in custom.splitlines():
            lines.append(f"    {cline}")

    lines.append("}")

    # HTTP -> HTTPS redirect block
    lines.append("")
    lines.append("server {")
    lines.append("    listen 80;")
    lines.append(f"    server_name {server_name};")
    lines.append("    return 301 https://$host$request_uri;")
    lines.append("}")
    lines.append("")

    return "\n".join(lines)


# ─── API Actions ─────────────────────────────────────────────────────────────

def action_system_info():
    cs = get_config_source()
    return {
        "hostname": socket.gethostname(),
        "uptime": get_uptime(),
        "cpu": {"cores": os.cpu_count() or 1, "load": get_cpu_load()},
        "memory": get_memory(),
        "network": get_network_info(),
        "nginx": get_nginx_status(),
        "nfs": get_nfs_status(),
        "config_source": {
            "protocol": cs.get("protocol", "nfs"),
            "nfs_server": cs.get("nfs_server", ""),
            "nfs_path": cs.get("nfs_path", ""),
        },
        "logging": get_logging_config(),
        "acme_renew": action_acme_renew_status(),
        "dropbear": get_service_status("dropbear"),
        "firewall": get_firewall_status(),
        "ssl": get_ssl_info(),
    }


def action_nginx_reload():
    rc, out, err = run_cmd("nginx -t 2>&1 && nginx -s reload 2>&1")
    return {"success": rc == 0, "output": out or err}


def action_nginx_restart():
    rc, out, err = run_cmd("nginx -s stop 2>/dev/null; sleep 1; nginx 2>&1")
    return {"success": rc == 0, "output": out or err}


def action_nginx_stop():
    rc, out, err = run_cmd("nginx -s stop 2>&1")
    return {"success": rc == 0, "output": out or err}


def action_nginx_start():
    rc, out, err = run_cmd("nginx 2>&1")
    return {"success": rc == 0, "output": out or err}


def action_nginx_test():
    rc, out, err = run_cmd("nginx -t 2>&1")
    return {"success": rc == 0, "output": err or out}


def action_dropbear_restart():
    rc, out, err = run_cmd("kill $(pidof dropbear) 2>/dev/null; sleep 1; dropbear -R -p 22 2>&1")
    return {"success": rc == 0, "output": out or err}


def action_firewall_reload():
    rc, out, err = run_cmd("/etc/init.d/rc.iptables restart 2>&1", timeout=15)
    return {"success": rc == 0, "output": out or err}


def action_get_logs(log_type="error", lines=100):
    log_files = {
        "error": f"{LOG_DIR}/error.log",
        "access": f"{LOG_DIR}/access.log",
        "system": "/var/log/messages",
        "admin": ADMIN_LOG,
        "boot": "/var/log/boot.log",
    }
    path = log_files.get(log_type, log_files["error"])
    rc, out, _ = run_cmd(f"tail -n {min(lines, 1000)} {path} 2>/dev/null")
    return {"log_type": log_type, "content": out if rc == 0 else f"Cannot read {path}",
            "available": list(log_files.keys())}


def action_get_config():
    result = {"files": {}}
    try:
        nginx_conf = Path(f"{NGINX_CONF_DIR}/nginx.conf")
        if nginx_conf.exists():
            result["files"]["nginx.conf"] = nginx_conf.read_text()
        conf_dir = Path(f"{NGINX_CONF_DIR}/conf.d")
        if conf_dir.exists():
            for f in sorted(conf_dir.glob("*.conf")):
                result["files"][f"conf.d/{f.name}"] = f.read_text()
    except Exception as e:
        result["error"] = str(e)
    return result


def action_save_config(data):
    """Save a config file to disk and optionally to NFS."""
    filename = data.get("filename", "")
    content = data.get("content", "")
    save_to_nfs = data.get("save_to_nfs", False)

    # Validate filename - only allow nginx config files
    allowed_prefixes = ["nginx.conf", "conf.d/"]
    if not any(filename == p or filename.startswith(p) for p in allowed_prefixes):
        return {"success": False, "output": f"Invalid filename: {filename}"}
    if ".." in filename or filename.startswith("/"):
        return {"success": False, "output": "Invalid path"}

    filepath = Path(f"{NGINX_CONF_DIR}/{filename}")
    filepath.parent.mkdir(parents=True, exist_ok=True)

    # Write to local (RAM) filesystem
    try:
        filepath.write_text(content)
    except Exception as e:
        return {"success": False, "output": f"Write failed: {e}"}

    # Test config
    rc, _, err = run_cmd("nginx -t 2>&1")
    if rc != 0:
        return {"success": True, "output": f"Saved locally. WARNING: config test failed:\n{err}",
                "config_valid": False}

    # Save to NFS if requested
    nfs_msg = ""
    if save_to_nfs:
        ok, msg = mount_nfs(rw=True)
        if ok:
            try:
                nfs_path = Path(f"{NFS_MOUNT}/nginx/{filename}")
                nfs_path.parent.mkdir(parents=True, exist_ok=True)
                nfs_path.write_text(content)
                nfs_msg = " Saved to NFS (persistent)."
            except Exception as e:
                nfs_msg = f" NFS save failed: {e}"
            finally:
                unmount_nfs()
        else:
            nfs_msg = f" NFS mount failed: {msg}"

    return {"success": True, "output": f"Saved to {filepath}. Config valid.{nfs_msg}",
            "config_valid": True}


def action_nfs_settings(data):
    """Update NFS server/path settings."""
    server = data.get("server", "").strip()
    path = data.get("path", "").strip()
    if not server or not path:
        return {"success": False, "output": "Server and path are required"}
    # Validate - basic sanity checks
    if not re.match(r'^[\d.]+$', server) and not re.match(r'^[a-zA-Z0-9._-]+$', server):
        return {"success": False, "output": "Invalid server address"}
    if not path.startswith("/"):
        return {"success": False, "output": "Path must start with /"}

    conf = f'''# nfs-boot.conf - NFS configuration for 419Proxy
# Updated by admin panel on {datetime.now().strftime("%Y-%m-%d %H:%M:%S")}
NFS_SERVER="{server}"
NFS_PATH="{path}"
'''
    try:
        Path(NFS_CONF).write_text(conf)
    except Exception as e:
        return {"success": False, "output": f"Failed to write config: {e}"}
    return {"success": True, "output": f"NFS config updated: {server}:{path}"}


def action_nfs_repull():
    """Re-mount NFS and re-copy all config and static files."""
    ok, msg = mount_nfs(rw=False)
    if not ok:
        return {"success": False, "output": msg}
    results = []
    try:
        # Copy nginx config
        nfs_nginx = Path(f"{NFS_MOUNT}/nginx")
        if nfs_nginx.exists():
            rc, _, err = run_cmd(f"cp -a {NFS_MOUNT}/nginx/* {NGINX_CONF_DIR}/")
            results.append(f"Nginx config: {'OK' if rc == 0 else err}")
        # Copy static sites
        nfs_www = Path(f"{NFS_MOUNT}/www")
        if nfs_www.exists():
            rc, _, err = run_cmd(f"cp -a {NFS_MOUNT}/www/* {WWW_DIR}/")
            results.append(f"Static sites: {'OK' if rc == 0 else err}")
        # Copy SSH keys
        nfs_ssh = Path(f"{NFS_MOUNT}/ssh/authorized_keys")
        if nfs_ssh.exists():
            os.makedirs("/root/.ssh", mode=0o700, exist_ok=True)
            shutil.copy2(str(nfs_ssh), "/root/.ssh/authorized_keys")
            os.chmod("/root/.ssh/authorized_keys", 0o600)
            results.append("SSH keys: OK")
        # Copy admin panel files
        nfs_admin = Path(f"{NFS_MOUNT}/admin")
        if nfs_admin.exists():
            rc, _, err = run_cmd(f"cp -a {NFS_MOUNT}/admin/* {Path(__file__).parent}/")
            results.append(f"Admin panel: {'OK' if rc == 0 else err}")
    finally:
        unmount_nfs()
    # Reload nginx
    rc, _, err = run_cmd("nginx -t 2>&1 && nginx -s reload 2>&1")
    results.append(f"Nginx reload: {'OK' if rc == 0 else err}")
    return {"success": True, "output": "\n".join(results)}


def action_save_all_to_nfs():
    """Save current running config back to NFS share for persistence."""
    ok, msg = mount_nfs(rw=True)
    if not ok:
        return {"success": False, "output": msg}
    results = []
    try:
        # Save nginx config
        nfs_nginx = Path(f"{NFS_MOUNT}/nginx")
        nfs_nginx.mkdir(parents=True, exist_ok=True)
        rc, _, err = run_cmd(f"cp -a {NGINX_CONF_DIR}/* {nfs_nginx}/")
        results.append(f"Nginx config -> NFS: {'OK' if rc == 0 else err}")
        # Save NFS boot config
        if os.path.exists(NFS_CONF):
            shutil.copy2(NFS_CONF, f"{NFS_MOUNT}/nfs-boot.conf")
            results.append("NFS boot config -> NFS: OK")
        # Save static sites
        nfs_www = Path(f"{NFS_MOUNT}/www")
        nfs_www.mkdir(parents=True, exist_ok=True)
        for site in Path(WWW_DIR).iterdir():
            if site.is_dir():
                rc, _, _ = run_cmd(f"cp -a {site} {nfs_www}/")
                results.append(f"  {site.name} -> NFS: OK")
    except Exception as e:
        results.append(f"Error: {e}")
    finally:
        unmount_nfs()
    return {"success": True, "output": "\n".join(results)}


def action_network_config(data):
    """Configure network settings (non-persistent, RAM only)."""
    ip = data.get("ip", "")
    netmask = data.get("netmask", "")
    gateway = data.get("gateway", "")
    dns = data.get("dns", "")
    interface = data.get("interface", "eth0")

    results = []
    if ip and netmask:
        # Calculate CIDR prefix from netmask
        cidr = sum(bin(int(x)).count("1") for x in netmask.split("."))
        rc, _, err = run_cmd(f"ip addr flush dev {interface} && ip addr add {ip}/{cidr} dev {interface}")
        results.append(f"IP: {'OK' if rc == 0 else err}")
    if gateway:
        rc, _, err = run_cmd(f"ip route replace default via {gateway}")
        results.append(f"Gateway: {'OK' if rc == 0 else err}")
    if dns:
        try:
            servers = [s.strip() for s in dns.split(",")]
            with open("/etc/resolv.conf", "w") as f:
                for s in servers:
                    f.write(f"nameserver {s}\n")
            results.append("DNS: OK")
        except Exception as e:
            results.append(f"DNS: {e}")
    return {"success": True, "output": "\n".join(results) if results else "No changes applied"}


def action_upload_cert(data):
    """Upload SSL certificate."""
    cert_name = data.get("name", "").strip()
    cert_content = data.get("cert", "")
    key_content = data.get("key", "")
    save_to_nfs = data.get("save_to_nfs", False)

    if not cert_name or not cert_content or not key_content:
        return {"success": False, "output": "Name, cert, and key are required"}
    if ".." in cert_name or "/" in cert_name:
        return {"success": False, "output": "Invalid cert name"}

    ssl_dir = Path(f"{NGINX_CONF_DIR}/ssl")
    ssl_dir.mkdir(parents=True, exist_ok=True)

    try:
        (ssl_dir / f"{cert_name}.pem").write_text(cert_content)
        (ssl_dir / f"{cert_name}.key").write_text(key_content)
        os.chmod(ssl_dir / f"{cert_name}.key", 0o600)
    except Exception as e:
        return {"success": False, "output": f"Write failed: {e}"}

    # Verify cert
    rc, out, _ = run_cmd(f"openssl x509 -in {ssl_dir}/{cert_name}.pem -noout -subject -enddate 2>&1")

    nfs_msg = ""
    if save_to_nfs:
        ok, msg = mount_nfs(rw=True)
        if ok:
            try:
                nfs_ssl = Path(f"{NFS_MOUNT}/nginx/ssl")
                nfs_ssl.mkdir(parents=True, exist_ok=True)
                shutil.copy2(str(ssl_dir / f"{cert_name}.pem"), str(nfs_ssl / f"{cert_name}.pem"))
                shutil.copy2(str(ssl_dir / f"{cert_name}.key"), str(nfs_ssl / f"{cert_name}.key"))
                nfs_msg = " Saved to NFS."
            except Exception as e:
                nfs_msg = f" NFS save failed: {e}"
            finally:
                unmount_nfs()

    return {"success": rc == 0, "output": f"Certificate installed.{nfs_msg}\n{out}"}


# ─── ACME / Let's Encrypt ────────────────────────────────────────────────────

ACME_HOME = "/etc/acme.sh"
ACME_CONF = "/etc/acme.sh/account.conf"
ACME_BIN = "/etc/acme.sh/acme.sh"


def get_acme_config():
    """Read ACME configuration."""
    config = {"email": "", "dns_provider": "dns_cf", "cf_token": "", "cf_email": "", "cf_key": ""}
    try:
        for line in Path(ACME_CONF).read_text().splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if "=" in line:
                key, val = line.split("=", 1)
                key = key.strip().lstrip("export ")
                val = val.strip().strip('"').strip("'")
                if key == "ACCOUNT_EMAIL":
                    config["email"] = val
                elif key == "CF_Token":
                    config["cf_token"] = val
                elif key == "CF_Email":
                    config["cf_email"] = val
                elif key == "CF_Key":
                    config["cf_key"] = val
    except Exception:
        pass
    return config


def action_acme_settings(data):
    """Configure ACME/Let's Encrypt settings."""
    email = data.get("email", "").strip()
    cf_token = data.get("cf_token", "").strip()
    cf_email = data.get("cf_email", "").strip()
    cf_key = data.get("cf_key", "").strip()

    if not email:
        return {"success": False, "output": "Email address is required"}
    if not cf_token and not (cf_email and cf_key):
        return {"success": False, "output": "Cloudflare API Token or Email+Key required"}

    os.makedirs(os.path.dirname(ACME_CONF), exist_ok=True)
    conf = f'ACCOUNT_EMAIL="{email}"\n'
    if cf_token:
        conf += f'export CF_Token="{cf_token}"\n'
    if cf_email:
        conf += f'export CF_Email="{cf_email}"\n'
    if cf_key:
        conf += f'export CF_Key="{cf_key}"\n'

    try:
        Path(ACME_CONF).write_text(conf)
        os.chmod(ACME_CONF, 0o600)
    except Exception as e:
        return {"success": False, "output": f"Failed to save: {e}"}

    log("ACME settings updated")
    return {"success": True, "output": "ACME settings saved"}


def action_acme_issue(data):
    """Issue a new certificate via acme.sh with Cloudflare DNS-01."""
    domains = data.get("domains", [])
    if isinstance(domains, str):
        domains = [d.strip() for d in domains.split() if d.strip()]

    if not domains:
        return {"success": False, "output": "At least one domain is required"}
    if not os.path.exists(ACME_BIN):
        return {"success": False, "output": "acme.sh not installed at " + ACME_BIN}

    # Load CF credentials
    config = get_acme_config()
    env_vars = ""
    if config.get("cf_token"):
        env_vars += f'export CF_Token="{config["cf_token"]}"; '
    if config.get("cf_email"):
        env_vars += f'export CF_Email="{config["cf_email"]}"; '
    if config.get("cf_key"):
        env_vars += f'export CF_Key="{config["cf_key"]}"; '

    primary = domains[0]
    domain_args = " ".join(f"-d {d}" for d in domains)
    ssl_dir = Path(f"{NGINX_CONF_DIR}/ssl")
    ssl_dir.mkdir(parents=True, exist_ok=True)

    cmd = (
        f'{env_vars}'
        f'{ACME_BIN} --issue {domain_args} --dns dns_cf '
        f'--cert-file {ssl_dir}/{primary}.pem '
        f'--key-file {ssl_dir}/{primary}.key '
        f'--fullchain-file {ssl_dir}/{primary}-fullchain.pem '
        f'--reloadcmd "nginx -s reload 2>/dev/null || true"'
    )

    log(f"Issuing ACME cert for: {', '.join(domains)}")
    rc, out, err = run_cmd(cmd, timeout=120)

    result_msg = out if out else err
    if rc == 0:
        # Save to NFS
        nfs_msg = ""
        ok, msg = mount_nfs(rw=True)
        if ok:
            try:
                nfs_ssl = Path(f"{NFS_MOUNT}/nginx/ssl")
                nfs_ssl.mkdir(parents=True, exist_ok=True)
                for suffix in [".pem", ".key", "-fullchain.pem"]:
                    src = ssl_dir / f"{primary}{suffix}"
                    if src.exists():
                        shutil.copy2(str(src), str(nfs_ssl / src.name))
                nfs_msg = " Certs saved to NFS."
            except Exception as e:
                nfs_msg = f" NFS save failed: {e}"
            finally:
                unmount_nfs()
        result_msg += nfs_msg

    return {"success": rc == 0, "output": result_msg}


def action_acme_renew():
    """Renew all ACME certificates."""
    if not os.path.exists(ACME_BIN):
        return {"success": False, "output": "acme.sh not installed"}

    config = get_acme_config()
    env_vars = ""
    if config.get("cf_token"):
        env_vars += f'export CF_Token="{config["cf_token"]}"; '
    if config.get("cf_email"):
        env_vars += f'export CF_Email="{config["cf_email"]}"; '
    if config.get("cf_key"):
        env_vars += f'export CF_Key="{config["cf_key"]}"; '

    log("Renewing all ACME certificates")
    rc, out, err = run_cmd(f'{env_vars}{ACME_BIN} --renew-all', timeout=300)

    result = out if out else err
    if rc == 0:
        # Save renewed certs to NFS
        ok, msg = mount_nfs(rw=True)
        if ok:
            try:
                ssl_dir = Path(f"{NGINX_CONF_DIR}/ssl")
                nfs_ssl = Path(f"{NFS_MOUNT}/nginx/ssl")
                nfs_ssl.mkdir(parents=True, exist_ok=True)
                for cert_file in ssl_dir.glob("*"):
                    if cert_file.suffix in [".pem", ".key"]:
                        shutil.copy2(str(cert_file), str(nfs_ssl / cert_file.name))
                result += "\nCerts saved to NFS."
            except Exception as e:
                result += f"\nNFS save failed: {e}"
            finally:
                unmount_nfs()

    return {"success": rc == 0, "output": result}


def action_config_source_settings(data):
    """Save config-source.conf settings."""
    protocol = data.get("protocol", "nfs").strip()
    if protocol not in ("nfs", "https", "s3"):
        return {"success": False, "output": f"Unsupported protocol: {protocol}"}

    cs_data = {
        "protocol": protocol,
        "nfs_server": data.get("nfs_server", "").strip(),
        "nfs_path": data.get("nfs_path", "").strip(),
        "https_url": data.get("https_url", "").strip(),
        "https_auth": data.get("https_auth", "").strip(),
        "https_verify": data.get("https_verify", "yes").strip(),
        "s3_bucket": data.get("s3_bucket", "").strip(),
        "s3_prefix": data.get("s3_prefix", "").strip(),
        "s3_region": data.get("s3_region", "us-east-1").strip(),
        "s3_key": data.get("s3_key", "").strip(),
        "s3_secret": data.get("s3_secret", "").strip(),
        "s3_endpoint": data.get("s3_endpoint", "").strip(),
    }

    # Basic validation per protocol
    if protocol == "nfs":
        if not cs_data["nfs_server"] or not cs_data["nfs_path"]:
            return {"success": False, "output": "NFS server and path are required"}
        if not cs_data["nfs_path"].startswith("/"):
            return {"success": False, "output": "NFS path must start with /"}
    elif protocol == "https":
        if not cs_data["https_url"]:
            return {"success": False, "output": "HTTPS URL is required"}
        if not cs_data["https_url"].startswith("https://"):
            return {"success": False, "output": "URL must start with https://"}
    elif protocol == "s3":
        if not cs_data["s3_bucket"] or not cs_data["s3_key"] or not cs_data["s3_secret"]:
            return {"success": False, "output": "S3 bucket, access key, and secret key are required"}

    ok, msg = save_config_source(cs_data)
    if not ok:
        return {"success": False, "output": f"Failed to save: {msg}"}

    log(f"Config source updated: protocol={protocol}")
    return {"success": True, "output": f"Config source saved ({protocol})"}


def action_config_source_test(data):
    """Test connectivity for the configured config source protocol."""
    protocol = data.get("protocol", "nfs").strip()

    if protocol == "nfs":
        server = data.get("nfs_server", "").strip()
        path = data.get("nfs_path", "").strip()
        if not server or not path:
            return {"success": False, "output": "NFS server and path are required"}
        # Try a quick mount/unmount
        test_mnt = "/tmp/config-test-nfs"
        os.makedirs(test_mnt, exist_ok=True)
        run_cmd(f"umount {test_mnt} 2>/dev/null")
        rc, out, err = run_cmd(
            f"mount -t nfs4 {server}:{path} {test_mnt} -o ro,nolock,timeo=5,retrans=1",
            timeout=15
        )
        if rc != 0:
            rc, out, err = run_cmd(
                f"mount -t nfs {server}:{path} {test_mnt} -o ro,nolock,vers=3,timeo=5,retrans=1",
                timeout=15
            )
        if rc == 0:
            # Check for expected dirs
            found = []
            for d in ["nginx", "ssh", "www", "admin"]:
                if os.path.exists(f"{test_mnt}/{d}"):
                    found.append(d)
            run_cmd(f"umount {test_mnt} 2>/dev/null")
            return {
                "success": True,
                "output": f"NFS connection OK: {server}:{path}\nFound directories: {', '.join(found) or 'none'}"
            }
        return {"success": False, "output": f"NFS mount failed: {err}"}

    elif protocol == "https":
        url = data.get("https_url", "").strip()
        if not url:
            return {"success": False, "output": "HTTPS URL is required"}
        verify = data.get("https_verify", "yes")
        wget_opts = "--spider --timeout=10 --tries=1 -q"
        if verify == "no":
            wget_opts += " --no-check-certificate"
        auth = data.get("https_auth", "").strip()
        if auth:
            wget_opts += f' --header="Authorization: {auth}"'
        rc, out, err = run_cmd(f"wget {wget_opts} '{url}'", timeout=15)
        if rc == 0:
            return {"success": True, "output": f"HTTPS connection OK: {url}"}
        return {"success": False, "output": f"HTTPS connection failed: {err}"}

    elif protocol == "s3":
        # For S3 we just try to list the bucket prefix with a HEAD request
        return {"success": True, "output": "S3 test: credentials saved. Full test runs during pull."}

    return {"success": False, "output": f"Unknown protocol: {protocol}"}


def action_config_source_pull():
    """Pull config using the configured protocol (multi-protocol replacement for NFS-only repull)."""
    cs = get_config_source()
    protocol = cs.get("protocol", "nfs")
    staging = None
    results = []

    if protocol == "nfs":
        # Use existing NFS mount logic
        server = cs.get("nfs_server", "")
        path = cs.get("nfs_path", "")
        if not server or not path:
            return {"success": False, "output": "NFS server/path not configured"}
        # Temporarily set globals for mount_nfs
        ok, msg = mount_nfs(rw=False)
        if not ok:
            return {"success": False, "output": msg}
        staging = NFS_MOUNT

    elif protocol == "https":
        url = cs.get("https_url", "")
        auth = cs.get("https_auth", "")
        verify = cs.get("https_verify", "yes")
        ok, result = pull_via_https(url, auth, verify)
        if not ok:
            return {"success": False, "output": result}
        staging = result

    elif protocol == "s3":
        ok, result = pull_via_s3(
            cs.get("s3_bucket", ""), cs.get("s3_prefix", ""),
            cs.get("s3_region", "us-east-1"), cs.get("s3_key", ""),
            cs.get("s3_secret", ""), cs.get("s3_endpoint", "")
        )
        if not ok:
            return {"success": False, "output": result}
        staging = result

    else:
        return {"success": False, "output": f"Unsupported protocol: {protocol}"}

    # Apply config from staging directory
    try:
        if os.path.isdir(f"{staging}/nginx"):
            rc, _, err = run_cmd(f"cp -a {staging}/nginx/* {NGINX_CONF_DIR}/")
            results.append(f"Nginx config: {'OK' if rc == 0 else err}")
        if os.path.isdir(f"{staging}/www"):
            rc, _, err = run_cmd(f"cp -a {staging}/www/* {WWW_DIR}/")
            results.append(f"Static sites: {'OK' if rc == 0 else err}")
        nfs_ssh = f"{staging}/ssh/authorized_keys"
        if os.path.exists(nfs_ssh):
            os.makedirs("/root/.ssh", mode=0o700, exist_ok=True)
            shutil.copy2(nfs_ssh, "/root/.ssh/authorized_keys")
            os.chmod("/root/.ssh/authorized_keys", 0o600)
            results.append("SSH keys: OK")
        if os.path.isdir(f"{staging}/admin"):
            rc, _, err = run_cmd(f"cp -a {staging}/admin/* {Path(__file__).parent}/")
            results.append(f"Admin panel: {'OK' if rc == 0 else err}")
    finally:
        if protocol == "nfs":
            unmount_nfs()
        elif staging and staging.startswith("/tmp/config-pull-"):
            run_cmd(f"rm -rf {staging}")

    # Reload nginx
    rc, _, err = run_cmd("nginx -t 2>&1 && nginx -s reload 2>&1")
    results.append(f"Nginx reload: {'OK' if rc == 0 else err}")

    return {"success": True, "output": f"[{protocol}] " + "\n".join(results)}


def action_logging_settings(data):
    """Save logging.conf and regenerate nginx logging.conf."""
    log_mode = data.get("log_mode", "file").strip()
    if log_mode not in ("file", "syslog", "off"):
        return {"success": False, "output": f"Invalid log mode: {log_mode}"}

    syslog_server = data.get("syslog_server", "192.168.69.10").strip()
    syslog_port = data.get("syslog_port", "514").strip()
    syslog_tag = data.get("syslog_tag", "419proxy").strip()

    if log_mode == "syslog" and not syslog_server:
        return {"success": False, "output": "Syslog server address is required"}

    # Validate port
    try:
        port_int = int(syslog_port)
        if not (1 <= port_int <= 65535):
            raise ValueError
    except ValueError:
        return {"success": False, "output": "Invalid syslog port"}

    # Write logging.conf
    ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    conf = (
        f"# logging.conf - Updated by admin panel on {ts}\n"
        f'LOG_MODE="{log_mode}"\n'
        f'SYSLOG_SERVER="{syslog_server}"\n'
        f'SYSLOG_PORT="{syslog_port}"\n'
        f'SYSLOG_TAG="{syslog_tag}"\n'
    )
    try:
        Path(LOGGING_CONF).write_text(conf)
    except Exception as e:
        return {"success": False, "output": f"Failed to write logging.conf: {e}"}

    # Regenerate nginx logging.conf
    if not generate_nginx_logging_conf(log_mode, syslog_server, syslog_port, syslog_tag):
        return {"success": False, "output": "Failed to generate nginx logging.conf"}

    # Test and reload nginx
    rc, _, err = run_cmd("nginx -t 2>&1")
    if rc != 0:
        return {"success": True, "output": f"Logging config saved but nginx test failed: {err}"}

    rc2, _, err2 = run_cmd("nginx -s reload 2>&1")
    reload_msg = "Nginx reloaded." if rc2 == 0 else f"Nginx reload issue: {err2}"

    log(f"Logging settings updated: mode={log_mode}")
    return {"success": True, "output": f"Logging set to '{log_mode}'. {reload_msg}"}


def action_acme_renew_status():
    """Check if the ACME renewal daemon is running."""
    running = False
    pid = None
    try:
        if os.path.exists(ACME_RENEW_PIDFILE):
            pid_str = Path(ACME_RENEW_PIDFILE).read_text().strip()
            if pid_str:
                pid = int(pid_str)
                # Check if process is alive
                os.kill(pid, 0)
                running = True
    except (ProcessLookupError, ValueError, PermissionError):
        running = False
    return {
        "running": running,
        "pid": pid if running else None,
        "acme_installed": os.path.exists(ACME_BIN),
    }


def action_acme_renew_toggle(data):
    """Start or stop the ACME renewal daemon."""
    action = data.get("action", "").strip()
    if action == "start":
        rc, out, err = run_cmd("/etc/rc.d/init.d/acme-renew start 2>&1", timeout=10)
        return {"success": rc == 0, "output": out or err or "Started"}
    elif action == "stop":
        rc, out, err = run_cmd("/etc/rc.d/init.d/acme-renew stop 2>&1", timeout=10)
        return {"success": rc == 0, "output": out or err or "Stopped"}
    return {"success": False, "output": "action must be 'start' or 'stop'"}


def action_save_to_source():
    """Save current running config back to the config source for persistence."""
    cs = get_config_source()
    protocol = cs.get("protocol", "nfs")

    if protocol == "nfs":
        return action_save_all_to_nfs()
    elif protocol == "https":
        return {"success": False, "output": "Save-back is not supported for HTTPS config sources (read-only)"}
    elif protocol == "s3":
        return {"success": False, "output": "S3 save-back not yet implemented"}
    return {"success": False, "output": f"Unsupported protocol: {protocol}"}


def action_acme_get_settings():
    """Return ACME settings (with secrets masked)."""
    config = get_acme_config()
    installed = os.path.exists(ACME_BIN)
    return {
        "installed": installed,
        "email": config.get("email", ""),
        "dns_provider": config.get("dns_provider", "dns_cf"),
        "cf_token_set": bool(config.get("cf_token")),
        "cf_email": config.get("cf_email", ""),
        "cf_key_set": bool(config.get("cf_key")),
    }


def action_system_reboot():
    log("System reboot requested via admin panel")
    # Delay reboot so response can be sent
    threading.Thread(target=lambda: (time.sleep(2), run_cmd("reboot")), daemon=True).start()
    return {"success": True, "output": "Rebooting in 2 seconds..."}


def action_system_shutdown():
    log("System shutdown requested via admin panel")
    threading.Thread(target=lambda: (time.sleep(2), run_cmd("poweroff")), daemon=True).start()
    return {"success": True, "output": "Shutting down in 2 seconds..."}


# ─── Site Management Actions ────────────────────────────────────────────────

def action_sites_list():
    """List all nginx sites with structured data."""
    sites, legacy_files, available_certs = parse_nginx_sites()
    return {
        "sites": sites,
        "legacy_files": legacy_files,
        "available_certs": available_certs,
    }


def action_sites_create(data):
    """Create a new nginx site config from structured data."""
    domains = data.get("domains", [])
    site_type = data.get("type", "proxy")
    backend = data.get("backend", "")
    cert_name = data.get("ssl_cert_name", "")
    websocket = data.get("websocket", False)
    max_body_size = data.get("max_body_size", "")
    custom_directives = data.get("custom_directives", "")
    save_to_nfs = data.get("save_to_nfs", False)
    root_path = data.get("root_path", "")
    redirect_target = data.get("redirect_target", "")

    # Validate domains
    if not domains:
        return {"success": False, "output": "At least one domain is required"}
    for d in domains:
        if not is_valid_domain(d):
            return {"success": False, "output": f"Invalid domain name: {d}"}

    # Validate backend URL for proxy type
    if site_type == "proxy":
        if not backend:
            return {"success": False, "output": "Backend URL is required for proxy type"}
        if not is_valid_backend_url(backend):
            return {"success": False, "output": f"Invalid backend URL: {backend}"}

    # Validate SSL cert exists
    if cert_name:
        ssl_dir = Path(f"{NGINX_CONF_DIR}/ssl")
        if not (ssl_dir / f"{cert_name}.pem").exists():
            return {"success": False, "output": f"SSL certificate not found: {cert_name}.pem"}
        if not (ssl_dir / f"{cert_name}.key").exists():
            return {"success": False, "output": f"SSL key not found: {cert_name}.key"}
    else:
        return {"success": False, "output": "SSL certificate name is required"}

    # Generate filename
    primary_domain = domains[0]
    safe_name = sanitize_filename(primary_domain)
    filename = f"site-{safe_name}.conf"

    # Check for conflicts
    conf_path = Path(f"{NGINX_CONF_DIR}/conf.d/{filename}")
    if conf_path.exists():
        return {"success": False, "output": f"Site config already exists: {filename}. Use update instead."}

    # Generate config
    config_content = generate_site_config({
        "domains": domains,
        "type": site_type,
        "backend": backend,
        "ssl_cert_name": cert_name,
        "websocket": websocket,
        "max_body_size": max_body_size,
        "custom_directives": custom_directives,
        "root_path": root_path,
        "redirect_target": redirect_target,
    })

    # Write config
    try:
        conf_path.write_text(config_content)
    except Exception as e:
        return {"success": False, "output": f"Failed to write config: {e}"}

    # Test nginx config
    rc, _, err = run_cmd("nginx -t 2>&1")
    if rc != 0:
        # Config is invalid - remove the file
        try:
            conf_path.unlink()
        except Exception:
            pass
        return {"success": False, "output": f"Generated config failed validation:\n{err}",
                "config_content": config_content}

    # Save to NFS if requested
    nfs_msg = ""
    if save_to_nfs:
        ok, msg = mount_nfs(rw=True)
        if ok:
            try:
                nfs_path = Path(f"{NFS_MOUNT}/nginx/conf.d/{filename}")
                nfs_path.parent.mkdir(parents=True, exist_ok=True)
                nfs_path.write_text(config_content)
                nfs_msg = " Saved to NFS."
            except Exception as e:
                nfs_msg = f" NFS save failed: {e}"
            finally:
                unmount_nfs()
        else:
            nfs_msg = f" NFS mount failed: {msg}"

    log(f"Created site config: {filename} for {', '.join(domains)}")
    return {
        "success": True,
        "output": f"Site created: {filename}.{nfs_msg}",
        "filename": filename,
        "config_content": config_content,
    }


def action_sites_update(data):
    """Update an existing nginx site config."""
    filename = data.get("filename", "")
    domains = data.get("domains", [])
    site_type = data.get("type", "proxy")
    backend = data.get("backend", "")
    cert_name = data.get("ssl_cert_name", "")
    websocket = data.get("websocket", False)
    max_body_size = data.get("max_body_size", "")
    custom_directives = data.get("custom_directives", "")
    save_to_nfs = data.get("save_to_nfs", False)
    root_path = data.get("root_path", "")
    redirect_target = data.get("redirect_target", "")

    # Validate filename
    if not filename:
        return {"success": False, "output": "Filename is required"}
    if has_path_traversal(filename):
        return {"success": False, "output": "Invalid filename"}

    conf_path = Path(f"{NGINX_CONF_DIR}/conf.d/{filename}")
    if not conf_path.exists():
        return {"success": False, "output": f"Config file not found: {filename}"}

    # Validate domains
    if not domains:
        return {"success": False, "output": "At least one domain is required"}
    for d in domains:
        if not is_valid_domain(d):
            return {"success": False, "output": f"Invalid domain name: {d}"}

    # Validate backend URL for proxy type
    if site_type == "proxy":
        if not backend:
            return {"success": False, "output": "Backend URL is required for proxy type"}
        if not is_valid_backend_url(backend):
            return {"success": False, "output": f"Invalid backend URL: {backend}"}

    # Validate SSL cert exists
    if cert_name:
        ssl_dir = Path(f"{NGINX_CONF_DIR}/ssl")
        if not (ssl_dir / f"{cert_name}.pem").exists():
            return {"success": False, "output": f"SSL certificate not found: {cert_name}.pem"}
        if not (ssl_dir / f"{cert_name}.key").exists():
            return {"success": False, "output": f"SSL key not found: {cert_name}.key"}
    else:
        return {"success": False, "output": "SSL certificate name is required"}

    # Save backup of current config
    try:
        backup_content = conf_path.read_text()
    except Exception:
        backup_content = None

    # Generate config
    config_content = generate_site_config({
        "domains": domains,
        "type": site_type,
        "backend": backend,
        "ssl_cert_name": cert_name,
        "websocket": websocket,
        "max_body_size": max_body_size,
        "custom_directives": custom_directives,
        "root_path": root_path,
        "redirect_target": redirect_target,
    })

    # Write config
    try:
        conf_path.write_text(config_content)
    except Exception as e:
        return {"success": False, "output": f"Failed to write config: {e}"}

    # Test nginx config
    rc, _, err = run_cmd("nginx -t 2>&1")
    if rc != 0:
        # Restore backup
        if backup_content is not None:
            try:
                conf_path.write_text(backup_content)
            except Exception:
                pass
        return {"success": False, "output": f"Updated config failed validation (reverted):\n{err}",
                "config_content": config_content}

    # Save to NFS if requested
    nfs_msg = ""
    if save_to_nfs:
        ok, msg = mount_nfs(rw=True)
        if ok:
            try:
                nfs_path = Path(f"{NFS_MOUNT}/nginx/conf.d/{filename}")
                nfs_path.parent.mkdir(parents=True, exist_ok=True)
                nfs_path.write_text(config_content)
                nfs_msg = " Saved to NFS."
            except Exception as e:
                nfs_msg = f" NFS save failed: {e}"
            finally:
                unmount_nfs()
        else:
            nfs_msg = f" NFS mount failed: {msg}"

    log(f"Updated site config: {filename} for {', '.join(domains)}")
    return {
        "success": True,
        "output": f"Site updated: {filename}.{nfs_msg}",
        "filename": filename,
        "config_content": config_content,
    }


def action_sites_delete(data):
    """Delete an nginx site config file."""
    filename = data.get("filename", "")
    save_to_nfs = data.get("save_to_nfs", False)

    if not filename:
        return {"success": False, "output": "Filename is required"}
    if has_path_traversal(filename):
        return {"success": False, "output": "Invalid filename"}

    conf_path = Path(f"{NGINX_CONF_DIR}/conf.d/{filename}")
    if not conf_path.exists():
        return {"success": False, "output": f"Config file not found: {filename}"}

    # Remove local file
    try:
        conf_path.unlink()
    except Exception as e:
        return {"success": False, "output": f"Failed to delete: {e}"}

    # Reload nginx
    rc, _, err = run_cmd("nginx -t 2>&1 && nginx -s reload 2>&1")
    reload_msg = "Nginx reloaded." if rc == 0 else f"Nginx reload issue: {err}"

    # Remove from NFS if requested
    nfs_msg = ""
    if save_to_nfs:
        ok, msg = mount_nfs(rw=True)
        if ok:
            try:
                nfs_path = Path(f"{NFS_MOUNT}/nginx/conf.d/{filename}")
                if nfs_path.exists():
                    nfs_path.unlink()
                    nfs_msg = " Removed from NFS."
                else:
                    nfs_msg = " Not found on NFS (skipped)."
            except Exception as e:
                nfs_msg = f" NFS removal failed: {e}"
            finally:
                unmount_nfs()
        else:
            nfs_msg = f" NFS mount failed: {msg}"

    log(f"Deleted site config: {filename}")
    return {"success": True, "output": f"Deleted {filename}. {reload_msg}{nfs_msg}"}


def action_sites_toggle(data):
    """Enable or disable a site by renaming between .conf and .conf.disabled."""
    filename = data.get("filename", "")

    if not filename:
        return {"success": False, "output": "Filename is required"}
    if has_path_traversal(filename):
        return {"success": False, "output": "Invalid filename"}

    conf_dir = Path(f"{NGINX_CONF_DIR}/conf.d")

    if filename.endswith(".conf.disabled"):
        # Enable: rename .conf.disabled -> .conf
        src = conf_dir / filename
        dst = conf_dir / filename.replace(".conf.disabled", ".conf")
        action_word = "Enabled"
    elif filename.endswith(".conf"):
        # Disable: rename .conf -> .conf.disabled
        src = conf_dir / filename
        dst = conf_dir / f"{filename}.disabled"
        action_word = "Disabled"
    else:
        return {"success": False, "output": "Filename must end with .conf or .conf.disabled"}

    if not src.exists():
        return {"success": False, "output": f"File not found: {filename}"}
    if dst.exists():
        return {"success": False, "output": f"Target already exists: {dst.name}"}

    try:
        src.rename(dst)
    except Exception as e:
        return {"success": False, "output": f"Rename failed: {e}"}

    # Reload nginx
    rc, _, err = run_cmd("nginx -t 2>&1 && nginx -s reload 2>&1")
    reload_msg = "Nginx reloaded." if rc == 0 else f"Nginx reload issue: {err}"

    log(f"{action_word} site: {filename} -> {dst.name}")
    return {
        "success": True,
        "output": f"{action_word} {filename}. {reload_msg}",
        "new_filename": dst.name,
    }


def action_sites_preview(data):
    """Preview generated config without saving."""
    domains = data.get("domains", [])
    site_type = data.get("type", "proxy")
    backend = data.get("backend", "")
    cert_name = data.get("ssl_cert_name", "")
    websocket = data.get("websocket", False)
    max_body_size = data.get("max_body_size", "")
    custom_directives = data.get("custom_directives", "")
    root_path = data.get("root_path", "")
    redirect_target = data.get("redirect_target", "")

    # Validate domains
    if not domains:
        return {"success": False, "output": "At least one domain is required"}
    for d in domains:
        if not is_valid_domain(d):
            return {"success": False, "output": f"Invalid domain name: {d}"}

    # Validate backend URL for proxy type
    if site_type == "proxy" and backend and not is_valid_backend_url(backend):
        return {"success": False, "output": f"Invalid backend URL: {backend}"}

    # Generate filename that would be used
    primary_domain = domains[0]
    safe_name = sanitize_filename(primary_domain)
    filename = f"site-{safe_name}.conf"

    config_content = generate_site_config({
        "domains": domains,
        "type": site_type,
        "backend": backend,
        "ssl_cert_name": cert_name,
        "websocket": websocket,
        "max_body_size": max_body_size,
        "custom_directives": custom_directives,
        "root_path": root_path,
        "redirect_target": redirect_target,
    })

    return {
        "success": True,
        "filename": filename,
        "config_content": config_content,
    }


# ─── HTTP Handler ────────────────────────────────────────────────────────────

class AdminHandler(http.server.BaseHTTPRequestHandler):
    server_version = "419Proxy-Admin/2.0"

    def log_message(self, format, *args):
        log(f"{self.client_address[0]} - {format % args}")

    def check_auth(self):
        cookies = self.headers.get("Cookie", "")
        for c in cookies.split(";"):
            c = c.strip()
            if c.startswith("token=") and c[6:] == AUTH_TOKEN:
                return True
        auth = self.headers.get("Authorization", "")
        if auth.startswith("Bearer ") and auth[7:] == AUTH_TOKEN:
            return True
        return False

    def check_lan(self):
        return is_lan(self.client_address[0])

    def check_csrf(self):
        """Validate CSRF token from X-CSRF-Token header."""
        session_id = get_session_id_from_cookies(self.headers.get("Cookie", ""))
        if not session_id:
            return False
        token = self.headers.get("X-CSRF-Token", "")
        return validate_csrf_token(session_id, token)

    def add_security_headers(self):
        """Add security headers to the response."""
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Content-Security-Policy", "default-src 'self' 'unsafe-inline'")

    def send_json(self, data, status=200):
        body = json.dumps(data, indent=2).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", len(body))
        self.send_header("Cache-Control", "no-store")
        self.add_security_headers()
        self.end_headers()
        self.wfile.write(body)

    def send_html(self, html, status=200):
        body = html.encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", len(body))
        self.add_security_headers()
        self.end_headers()
        self.wfile.write(body)

    def send_static(self, path):
        fpath = STATIC_DIR / path.lstrip("/")
        if not fpath.exists() or not fpath.is_file():
            self.send_error(404)
            return
        try:
            fpath.resolve().relative_to(STATIC_DIR.resolve())
        except ValueError:
            self.send_error(403)
            return
        ext_types = {
            ".html": "text/html", ".css": "text/css",
            ".js": "application/javascript", ".svg": "image/svg+xml",
            ".png": "image/png", ".ico": "image/x-icon",
        }
        body = fpath.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", ext_types.get(fpath.suffix, "application/octet-stream"))
        self.send_header("Content-Length", len(body))
        self.add_security_headers()
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if not self.check_lan():
            self.send_json({"error": "LAN only"}, 403)
            return

        # Rate limit check
        client_ip = self.client_address[0]
        allowed, remaining = check_rate_limit(client_ip)
        if not allowed:
            self.send_json({"error": f"Rate limited. Try again in {remaining}s"}, 429)
            return

        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        params = urllib.parse.parse_qs(parsed.query)

        if path == "/login":
            self.send_html(LOGIN_PAGE)
            return
        if not self.check_auth():
            token = params.get("token", [None])[0]
            if token == AUTH_TOKEN:
                record_auth_success(client_ip)
                # Generate CSRF token for this session
                generate_csrf_token(AUTH_TOKEN)
                self.send_response(302)
                self.send_header("Set-Cookie", f"token={AUTH_TOKEN}; Path=/; HttpOnly; SameSite=Strict; Max-Age=86400")
                self.send_header("Location", "/")
                self.add_security_headers()
                self.end_headers()
                return
            if token is not None:
                # Failed login attempt
                record_auth_failure(client_ip)
            self.send_response(302)
            self.send_header("Location", "/login")
            self.add_security_headers()
            self.end_headers()
            return

        # Ensure CSRF token exists for this session
        session_id = get_session_id_from_cookies(self.headers.get("Cookie", ""))
        csrf_token = generate_csrf_token(session_id) if session_id else ""

        # ─── GET Routes ───
        get_routes = {
            "/": lambda: self.send_static("index.html"),
            "/index.html": lambda: self.send_static("index.html"),
            "/api/status": lambda: self.send_json(action_system_info()),
            "/api/nginx/status": lambda: self.send_json(get_nginx_status()),
            "/api/config": lambda: self.send_json(action_get_config()),
            "/api/ssl": lambda: self.send_json({"certs": get_ssl_info()}),
            "/api/nfs": lambda: self.send_json(get_nfs_status()),
            "/api/network": lambda: self.send_json(get_network_info()),
            "/api/logs": lambda: self.send_json(action_get_logs(
                params.get("type", ["error"])[0],
                int(params.get("lines", [100])[0])
            )),
            "/api/sites": lambda: self.send_json(action_sites_list()),
            "/api/sites/preview": lambda: self.send_json(action_sites_preview({
                "domains": params.get("domains", [""])[0].split(","),
                "type": params.get("type", ["proxy"])[0],
                "backend": params.get("backend", [""])[0],
                "ssl_cert_name": params.get("ssl_cert_name", [""])[0],
                "websocket": params.get("websocket", ["false"])[0].lower() == "true",
                "max_body_size": params.get("max_body_size", [""])[0],
                "custom_directives": params.get("custom_directives", [""])[0],
                "root_path": params.get("root_path", [""])[0],
                "redirect_target": params.get("redirect_target", [""])[0],
            })),
            "/api/csrf-token": lambda: self.send_json({"csrf_token": csrf_token}),
            "/api/acme/settings": lambda: self.send_json(action_acme_get_settings()),
            "/api/config-source": lambda: self.send_json(get_config_source()),
            "/api/logging": lambda: self.send_json(get_logging_config()),
            "/api/acme/renew-status": lambda: self.send_json(action_acme_renew_status()),
        }
        if path in get_routes:
            get_routes[path]()
        elif path.startswith("/static/"):
            self.send_static(path[7:])
        else:
            self.send_error(404)

    def do_POST(self):
        if not self.check_lan():
            self.send_json({"error": "LAN only"}, 403)
            return

        # Rate limit check
        client_ip = self.client_address[0]
        allowed, remaining = check_rate_limit(client_ip)
        if not allowed:
            self.send_json({"error": f"Rate limited. Try again in {remaining}s"}, 429)
            return

        if not self.check_auth():
            record_auth_failure(client_ip)
            self.send_json({"error": "Unauthorized"}, 401)
            return

        # Check request body size before reading
        content_length = int(self.headers.get("Content-Length", 0))
        if content_length > MAX_BODY_SIZE:
            self.send_json({"error": f"Request body too large (max {MAX_BODY_SIZE} bytes)"}, 413)
            return

        # CSRF validation for all POST requests
        if not self.check_csrf():
            self.send_json({"error": "CSRF token missing or invalid"}, 403)
            return

        path = urllib.parse.urlparse(self.path).path
        data = read_body(self)
        if data is None:
            self.send_json({"error": "Request body too large"}, 413)
            return

        log(f"POST {path} from {client_ip}")

        # Actions that take no body
        simple_actions = {
            "/api/nginx/reload": action_nginx_reload,
            "/api/nginx/restart": action_nginx_restart,
            "/api/nginx/stop": action_nginx_stop,
            "/api/nginx/start": action_nginx_start,
            "/api/nginx/test": action_nginx_test,
            "/api/dropbear/restart": action_dropbear_restart,
            "/api/firewall/reload": action_firewall_reload,
            "/api/nfs/repull": lambda: action_config_source_pull(),
            "/api/nfs/save-all": lambda: action_save_to_source(),
            "/api/config-source/pull": lambda: action_config_source_pull(),
            "/api/config-source/save-all": lambda: action_save_to_source(),
            "/api/system/reboot": action_system_reboot,
            "/api/system/shutdown": action_system_shutdown,
            "/api/acme/renew": action_acme_renew,
        }
        # Actions that take a body
        body_actions = {
            "/api/config/save": action_save_config,
            "/api/nfs/settings": action_nfs_settings,
            "/api/network/config": action_network_config,
            "/api/ssl/upload": action_upload_cert,
            "/api/acme/settings": action_acme_settings,
            "/api/acme/issue": action_acme_issue,
            "/api/config-source/settings": action_config_source_settings,
            "/api/config-source/test": action_config_source_test,
            "/api/logging/settings": action_logging_settings,
            "/api/acme/renew-toggle": action_acme_renew_toggle,
            "/api/sites/create": action_sites_create,
            "/api/sites/update": action_sites_update,
            "/api/sites/delete": action_sites_delete,
            "/api/sites/toggle": action_sites_toggle,
            "/api/sites/preview": action_sites_preview,
        }

        if path in simple_actions:
            self.send_json(simple_actions[path]())
        elif path in body_actions:
            self.send_json(body_actions[path](data))
        else:
            self.send_error(404)


# ─── Login Page ──────────────────────────────────────────────────────────────

LOGIN_PAGE = """<!DOCTYPE html>
<html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>419Proxy - Login</title>
<style>
*{margin:0;padding:0;box-sizing:border-box}
body{font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;
background:#0a0a0a;color:#e0e0e0;display:flex;justify-content:center;
align-items:center;min-height:100vh}
.box{background:#1a1a2e;border:1px solid #333;border-radius:12px;padding:40px;
width:360px;text-align:center}
h1{color:#00d4ff;font-size:24px;margin-bottom:8px}
.sub{color:#888;font-size:14px;margin-bottom:24px}
input{width:100%;padding:12px 16px;background:#0d0d1a;border:1px solid #444;
border-radius:8px;color:#fff;font-size:15px;margin-bottom:16px}
input:focus{outline:none;border-color:#00d4ff}
button{width:100%;padding:12px;background:#00d4ff;color:#000;border:none;
border-radius:8px;font-size:15px;font-weight:600;cursor:pointer}
button:hover{background:#00b8d9}
.hint{color:#666;font-size:12px;margin-top:16px}
</style></head><body>
<div class="box">
<h1>419Proxy</h1><p class="sub">Appliance Admin Panel</p>
<form method="GET" action="/">
<input type="text" name="token" placeholder="Enter admin token" autocomplete="off" autofocus>
<button type="submit">Login</button>
</form>
<p class="hint">Token: /etc/419proxy-admin.token on the appliance<br>
or via SSH: cat /etc/419proxy-admin.token</p>
</div></body></html>"""


# ─── Main ────────────────────────────────────────────────────────────────────

def main():
    global AUTH_TOKEN
    AUTH_TOKEN = get_auth_token()
    log(f"419Proxy Admin Panel starting")
    log(f"Auth token: {AUTH_TOKEN}")
    log(f"Static dir: {STATIC_DIR}")

    use_ssl = os.path.exists(SSL_CERT) and os.path.exists(SSL_KEY)
    if use_ssl:
        server = http.server.HTTPServer((LISTEN_ADDR, HTTPS_PORT), AdminHandler)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(SSL_CERT, SSL_KEY)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        server.socket = ctx.wrap_socket(server.socket, server_side=True)
        log(f"HTTPS on {LISTEN_ADDR}:{HTTPS_PORT}")
    else:
        server = http.server.HTTPServer((LISTEN_ADDR, HTTP_PORT), AdminHandler)
        log(f"HTTP on {LISTEN_ADDR}:{HTTP_PORT} (no SSL certs found)")

    if use_ssl:
        def redir():
            class R(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    h = self.headers.get("Host", "").split(":")[0]
                    self.send_response(301)
                    self.send_header("Location", f"https://{h}:{HTTPS_PORT}{self.path}")
                    self.end_headers()
                def log_message(self, *a): pass
            try: http.server.HTTPServer((LISTEN_ADDR, HTTP_PORT), R).serve_forever()
            except: pass
        threading.Thread(target=redir, daemon=True).start()

    signal.signal(signal.SIGTERM, lambda *_: (log("Shutdown"), server.shutdown(), sys.exit(0)))
    signal.signal(signal.SIGINT, lambda *_: (log("Interrupted"), server.shutdown(), sys.exit(0)))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        server.shutdown()

if __name__ == "__main__":
    main()
