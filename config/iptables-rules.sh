#!/bin/bash
# iptables-rules.sh - Firewall rules for LFS Nginx Proxy Appliance
# Default DROP policy, allow only SSH (22), HTTP (80), HTTPS (443)
# Includes rate limiting for SSH and SYN flood protection

PATH=/usr/sbin:/usr/bin:/sbin:/bin

# Flush existing rules
iptables -F
iptables -X
iptables -t nat -F
iptables -t nat -X
iptables -t mangle -F
iptables -t mangle -X

# ─── Default policies: DROP everything ───
iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT ACCEPT

# ─── Loopback: allow all ───
iptables -A INPUT -i lo -j ACCEPT

# ─── Established/related connections: allow ───
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# ─── Drop invalid packets ───
iptables -A INPUT -m conntrack --ctstate INVALID -j DROP

# ─── SYN flood protection ───
iptables -N SYN_FLOOD
iptables -A INPUT -p tcp --syn -j SYN_FLOOD
iptables -A SYN_FLOOD -m limit --limit 10/s --limit-burst 20 -j RETURN
iptables -A SYN_FLOOD -j DROP

# ─── SSH (port 22): allow with rate limiting ───
# Limit to 5 new connections per minute per source IP
iptables -A INPUT -p tcp --dport 22 -m conntrack --ctstate NEW \
    -m recent --set --name SSH
iptables -A INPUT -p tcp --dport 22 -m conntrack --ctstate NEW \
    -m recent --update --seconds 60 --hitcount 5 --name SSH -j DROP
iptables -A INPUT -p tcp --dport 22 -m conntrack --ctstate NEW -j ACCEPT

# ─── HTTP (port 80): allow ───
iptables -A INPUT -p tcp --dport 80 -m conntrack --ctstate NEW -j ACCEPT

# ─── HTTPS (port 443): allow ───
iptables -A INPUT -p tcp --dport 443 -m conntrack --ctstate NEW -j ACCEPT

# ─── Admin Panel (ports 9443/9080): LAN only ───
iptables -A INPUT -p tcp --dport 9443 -s 10.0.0.0/8 -m conntrack --ctstate NEW -j ACCEPT
iptables -A INPUT -p tcp --dport 9443 -s 172.16.0.0/12 -m conntrack --ctstate NEW -j ACCEPT
iptables -A INPUT -p tcp --dport 9443 -s 192.168.0.0/16 -m conntrack --ctstate NEW -j ACCEPT
iptables -A INPUT -p tcp --dport 9080 -s 10.0.0.0/8 -m conntrack --ctstate NEW -j ACCEPT
iptables -A INPUT -p tcp --dport 9080 -s 172.16.0.0/12 -m conntrack --ctstate NEW -j ACCEPT
iptables -A INPUT -p tcp --dport 9080 -s 192.168.0.0/16 -m conntrack --ctstate NEW -j ACCEPT

# ─── ICMP: allow ping (limited) ───
iptables -A INPUT -p icmp --icmp-type echo-request \
    -m limit --limit 1/s --limit-burst 4 -j ACCEPT

# ─── Drop and log everything else ───
iptables -A INPUT -m limit --limit 5/min -j LOG \
    --log-prefix "iptables-dropped: " --log-level 4
iptables -A INPUT -j DROP

# ─── FORWARD chain: drop everything (not a router) ───
iptables -A FORWARD -j DROP

echo "Firewall rules applied: DROP policy, allow 22/80/443 + 9443/9080 (LAN admin)"
