#!/bin/sh
# ==============================================================================
# Automated Mock-OpenWrt Test Suite for SnakeoilWRT
# Runs under strict POSIX shell (dash / sh) without touching host OS!
# ==============================================================================
set -eu

REPO_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SCRIPT="${REPO_DIR}/snakeoilwrt.sh"
PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf "  [PASS] %s\n" "$1"; }
fail() { FAIL=$((FAIL + 1)); printf "  [FAIL] %s\n" "$1" >&2; }

assert_eq() {
    if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (got '$1', expected '$2')"; fi
}

assert_file_contains() {
    if grep -Fq "$2" "$1" 2>/dev/null; then pass "$3"; else fail "$3 (missing '$2' in $1)"; fi
}

assert_file_not_contains() {
    if ! grep -Fq "$2" "$1" 2>/dev/null; then pass "$3"; else fail "$3 (unexpected '$2' in $1)"; fi
}

assert_exists() {
    if [ -e "$1" ]; then pass "$2"; else fail "$2 (missing $1)"; fi
}

assert_not_exists() {
    if [ ! -e "$1" ]; then pass "$2"; else fail "$2 (unexpectedly exists: $1)"; fi
}

# Build a realistic mock OpenWrt sandbox with Python-powered UCI CLI
create_mock_router() {
    _dir="$1"
    _topo="$2"
    mkdir -p "${_dir}/bin" "${_dir}/etc/config" "${_dir}/etc/init.d" \
             "${_dir}/etc/sysctl.d" "${_dir}/etc/nftables.d" \
             "${_dir}/tmp/sysinfo" "${_dir}/proc/net" \
             "${_dir}/proc/sys/net/ipv4" \
             "${_dir}/sys/class/leds/power:green" \
             "${_dir}/sys/class/leds/lan4:amber" \
             "${_dir}/sys/devices/system/cpu/cpu0/cpufreq" \
             "${_dir}/sys/bus/usb/devices/usb1" \
             "${_dir}/usr/bin"

    echo "Generic 5-Port Router (Mock OpenWrt)" > "${_dir}/tmp/sysinfo/model"
    printf "DISTRIB_RELEASE='23.05.5'\nDISTRIB_DESCRIPTION='OpenWrt 23.05.5'\n" > "${_dir}/etc/openwrt_release"
    printf "MemTotal:         262144 kB\n" > "${_dir}/proc/meminfo"
    printf "cubic reno bbr\n" > "${_dir}/proc/sys/net/ipv4/tcp_available_congestion_control"
    printf "/dev/mtdblock5 /overlay jffs2 rw 0 0\n" > "${_dir}/proc/mounts"
    printf "default-on\n" > "${_dir}/sys/class/leds/power:green/trigger"
    printf "255\n" > "${_dir}/sys/class/leds/power:green/brightness"
    printf "netdev\n" > "${_dir}/sys/class/leds/lan4:amber/trigger"
    printf "255\n" > "${_dir}/sys/class/leds/lan4:amber/brightness"
    printf "ondemand\n" > "${_dir}/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
    printf "1\n" > "${_dir}/sys/bus/usb/devices/usb1/authorized"

    cat <<'EOF' > "${_dir}/bin/ubus"
#!/bin/sh
[ "$*" = 'call session get {"ubus_rpc_session":"0123456789abcdef0123456789abcdef"}' ] || exit 1
printf '%s\n' '{"values":{"username":"root"}}'
EOF
    cat <<'EOF' > "${_dir}/bin/jsonfilter"
#!/usr/bin/env python3
import json
import sys

print(json.load(sys.stdin)["values"]["username"])
EOF
    chmod +x "${_dir}/bin/ubus" "${_dir}/bin/jsonfilter"

    # Common base configs
    cat <<'EOF' > "${_dir}/etc/config/system"
config system
	option hostname 'OpenWrt'
	option conloglevel '8'

config led 'led_sys'
	option name 'Power'
	option sysfs 'power:green'
	option trigger 'default-on'
EOF

    cat <<'EOF' > "${_dir}/etc/config/dhcp"
config dnsmasq
	option domainneeded '1'
	option cachesize '150'

config dhcp 'lan'
	option interface 'lan'
	option start '100'
	option limit '150'
	option leasetime '12h'
EOF

    cat <<'EOF' > "${_dir}/etc/config/firewall"
config defaults
	option input 'REJECT'
	option output 'ACCEPT'
	option forward 'REJECT'

config zone
	option name 'lan'
	list network 'lan'
	option input 'ACCEPT'
	option output 'ACCEPT'
	option forward 'ACCEPT'

config zone
	option name 'wan'
	list network 'wan'
	option input 'REJECT'
	option output 'ACCEPT'
	option forward 'REJECT'
	option masq '1'
EOF

    cat <<'EOF' > "${_dir}/etc/config/wireless"
config wifi-device 'radio0'
	option type 'mac80211'
	option channel '36'

config wifi-iface 'default_radio0'
	option device 'radio0'
	option network 'lan'
	option mode 'ap'
	option ssid 'HomeWiFi'
EOF

    case "$_topo" in
        dsa_plain)
            for p in lan1 lan2 lan3 lan4 wan; do
                mkdir -p "${_dir}/sys/class/net/${p}"
            done
            echo 1 > "${_dir}/sys/class/net/lan1/carrier"
            echo 1 > "${_dir}/sys/class/net/lan2/carrier"
            echo 0 > "${_dir}/sys/class/net/lan3/carrier"
            echo 0 > "${_dir}/sys/class/net/lan4/carrier"
            echo 1 > "${_dir}/sys/class/net/wan/carrier"
            cat <<'EOF' > "${_dir}/etc/config/network"
config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'lan1'
	list ports 'lan2'
	list ports 'lan3'
	list ports 'lan4'

config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'

config interface 'wan'
	option device 'wan'
	option proto 'dhcp'
EOF
            ;;
        dsa_vlan)
            for p in lan1 lan2 lan3 lan4; do
                mkdir -p "${_dir}/sys/class/net/${p}"
                echo 0 > "${_dir}/sys/class/net/${p}/carrier"
            done
            echo 1 > "${_dir}/sys/class/net/lan1/carrier"
            cat <<'EOF' > "${_dir}/etc/config/network"
config device
	option name 'br-lan'
	option type 'bridge'
	option vlan_filtering '1'
	list ports 'lan1'
	list ports 'lan2'
	list ports 'lan3'
	list ports 'lan4'

config bridge-vlan
	option device 'br-lan'
	option vlan '1'
	list ports 'lan1:u*'
	list ports 'lan2:u*'
	list ports 'lan3:u*'
	list ports 'lan4:u*'

config interface 'lan'
	option device 'br-lan.1'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'
EOF
            ;;
        swconfig)
            mkdir -p "${_dir}/sys/class/net/eth0"
            echo 1 > "${_dir}/sys/class/net/eth0/carrier"
            cat <<'EOF' > "${_dir}/etc/config/network"
config interface 'lan'
	option type 'bridge'
	option ifname 'eth0.1'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'

config switch
	option name 'switch0'
	option enable_vlan '1'

config switch_vlan
	option device 'switch0'
	option vlan '1'
	option ports '1 2 3 4 0t'
EOF
            ;;
        single_port)
            mkdir -p "${_dir}/sys/class/net/eth0"
            echo 1 > "${_dir}/sys/class/net/eth0/carrier"
            cat <<'EOF' > "${_dir}/etc/config/network"
config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'eth0'

config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'
EOF
            ;;
    esac

    # Real working Python mock of OpenWrt 'uci'
    cat <<'PYEOF' > "${_dir}/bin/uci"
#!/usr/bin/env python3
import os, sys, re

root = os.environ.get("SNAKEOIL_ROOT", "")
cfg_dir = os.path.join(root, "etc", "config")

def parse_uci(path):
    sections = []
    cur = None
    if not os.path.exists(path):
        return sections
    with open(path) as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            m = re.match(r"^config\s+(\S+)(?:\s+'([^']+)'|\s+(\S+))?$", line)
            if m:
                stype = m.group(1)
                sname = m.group(2) or m.group(3)
                cur = {"type": stype, "name": sname, "opts": {}, "lists": {}}
                sections.append(cur)
                continue
            if cur is None:
                continue
            m = re.match(r"^(option|list)\s+(\S+)\s+(?:'([^']*)'|\"([^\"]*)\"|(\S+))$", line)
            if m:
                kind, key = m.group(1), m.group(2)
                val = m.group(3) if m.group(3) is not None else (m.group(4) if m.group(4) is not None else m.group(5))
                if kind == "option":
                    cur["opts"][key] = val
                else:
                    cur["lists"].setdefault(key, []).append(val)
    return sections

def write_uci(path, sections):
    lines = []
    for s in sections:
        if s["name"]:
            lines.append(f"config {s['type']} '{s['name']}'")
        else:
            lines.append(f"config {s['type']}")
        for k, v in s["opts"].items():
            lines.append(f"\toption {k} '{v}'")
        for k, vals in s["lists"].items():
            for v in vals:
                lines.append(f"\tlist {k} '{v}'")
        lines.append("")
    with open(path, "w") as f:
        f.write("\n".join(lines))

def resolve_sec(sections, sec_ref):
    m = re.match(r"^@([^\[]+)\[(-?\d+)\]$", sec_ref)
    if m:
        stype, idx = m.group(1), int(m.group(2))
        matches = [s for s in sections if s["type"] == stype]
        if -len(matches) <= idx < len(matches):
            return matches[idx]
        return None
    for s in sections:
        if s["name"] == sec_ref:
            return s
    return None

def split_target(spec):
    # cfg.sec[.opt]
    parts = spec.split(".", 2)
    cfg = parts[0]
    sec = parts[1] if len(parts) > 1 else None
    opt = parts[2] if len(parts) > 2 else None
    return cfg, sec, opt

args = sys.argv[1:]
quiet = False
while args and args[0].startswith("-"):
    if args[0] == "-q":
        quiet = True
    args.pop(0)

if not args:
    sys.exit(1)

cmd = args[0]
if cmd == "commit":
    sys.exit(0)
elif cmd == "show":
    cfg = args[1]
    secs = parse_uci(os.path.join(cfg_dir, cfg))
    type_counts = {}
    for s in secs:
        t = s["type"]
        idx = type_counts.get(t, 0)
        type_counts[t] = idx + 1
        sid = s["name"] if s["name"] else f"@{t}[{idx}]"
        print(f"{cfg}.{sid}={t}")
        for k, v in s["opts"].items():
            print(f"{cfg}.{sid}.{k}='{v}'")
        for k, vals in s["lists"].items():
            joined = " ".join(f"'{v}'" for v in vals)
            print(f"{cfg}.{sid}.{k}={joined}")
elif cmd == "get":
    cfg, sec, opt = split_target(args[1])
    secs = parse_uci(os.path.join(cfg_dir, cfg))
    s = resolve_sec(secs, sec)
    if not s:
        sys.exit(1)
    if opt is None:
        print(s["type"])
    elif opt in s["opts"]:
        print(s["opts"][opt])
    elif opt in s["lists"]:
        print(" ".join(s["lists"][opt]))
    else:
        sys.exit(1)
elif cmd in ("set", "add_list", "del_list"):
    spec, val = args[1].split("=", 1)
    val = val.strip("'")
    cfg, sec, opt = split_target(spec)
    path = os.path.join(cfg_dir, cfg)
    secs = parse_uci(path)
    s = resolve_sec(secs, sec)
    if opt is None and cmd == "set":
        if s is None:
            secs.append({"type": val, "name": sec, "opts": {}, "lists": {}})
        else:
            s["type"] = val
    else:
        if s is None:
            sys.exit(1)
        if cmd == "set":
            s["opts"][opt] = val
        elif cmd == "add_list":
            lst = s["lists"].setdefault(opt, [])
            if val not in lst:
                lst.append(val)
        elif cmd == "del_list":
            if opt in s["lists"] and val in s["lists"][opt]:
                s["lists"][opt].remove(val)
    write_uci(path, secs)
elif cmd == "delete":
    cfg, sec, opt = split_target(args[1])
    path = os.path.join(cfg_dir, cfg)
    secs = parse_uci(path)
    s = resolve_sec(secs, sec)
    if s is None:
        sys.exit(1)
    if opt is None:
        secs.remove(s)
    else:
        s["opts"].pop(opt, None)
        s["lists"].pop(opt, None)
    write_uci(path, secs)
else:
    sys.exit(0)
PYEOF
    chmod +x "${_dir}/bin/uci"

    # Mock ethtool / ip / bridge / fw4 / sysctl logging their calls
    cat <<EOF > "${_dir}/bin/ethtool"
#!/bin/sh
echo "ethtool \$*" >> "${_dir}/mock_calls.log"
exit 0
EOF
    cat <<EOF > "${_dir}/bin/ip"
#!/bin/sh
if [ "\$1" = "neigh" ] && [ "\$2" = "show" ]; then
    echo "192.168.1.50 dev br-lan lladdr aa:bb:cc:dd:ee:01 REACHABLE"
    exit 0
fi
echo "ip \$*" >> "${_dir}/mock_calls.log"
exit 0
EOF
    cat <<EOF > "${_dir}/bin/bridge"
#!/bin/sh
if [ "\$1" = "fdb" ] && [ "\$2" = "show" ]; then
    echo "\${MOCK_FDB_LINE:-aa:bb:cc:dd:ee:01 dev lan1 master br-lan}"
    exit 0
fi
exit 0
EOF
    cat <<EOF > "${_dir}/bin/fw4"
#!/bin/sh
echo "fw4 \$*" >> "${_dir}/mock_calls.log"
exit 0
EOF
    cat <<EOF > "${_dir}/bin/sysctl"
#!/bin/sh
echo "sysctl \$*" >> "${_dir}/mock_calls.log"
exit 0
EOF
    chmod +x "${_dir}/bin/ethtool" "${_dir}/bin/ip" "${_dir}/bin/bridge" "${_dir}/bin/fw4" "${_dir}/bin/sysctl"
}

TMPBASE="$(mktemp -d)"
trap 'rm -rf "$TMPBASE"' EXIT

# ------------------------------------------------------------------------------
# Test 1: POSIX syntax check & --help
# ------------------------------------------------------------------------------
echo "=== Test 1: POSIX syntax & --help ==="
dash -n "$SCRIPT" && pass "dash -n strict POSIX check" || fail "dash -n failed"
dash "$SCRIPT" --help | grep -q "Boutique" && pass "--help prints usage & presets" || fail "--help failed"

# ------------------------------------------------------------------------------
# Test 2: --dry-run modifies zero files
# ------------------------------------------------------------------------------
echo "=== Test 2: --dry-run safety ==="
R2="${TMPBASE}/r2"
create_mock_router "$R2" dsa_plain
cp "${R2}/etc/config/network" "${R2}/network.orig"
SNAKEOIL_ROOT="$R2" PATH="${R2}/bin:${PATH}" SSH_CONNECTION="192.168.1.50 55555 192.168.1.1 22" \
    dash "$SCRIPT" --dry-run >/dev/null
cmp -s "${R2}/etc/config/network" "${R2}/network.orig" && pass "--dry-run left network config untouched" || fail "--dry-run modified network config"
assert_not_exists "${R2}/etc/snakeoilwrt/backup" "--dry-run did not create backup dir"
assert_not_exists "${R2}/etc/sysctl.d/99-snakeoil-audio.conf" "--dry-run did not create sysctl file"

# ------------------------------------------------------------------------------
# Test 3: DSA Multi-Port — Balanced Preset + SSH Port Protection
# ------------------------------------------------------------------------------
echo "=== Test 3: DSA Multi-Port (Balanced Preset + SSH Protection) ==="
R3="${TMPBASE}/r3"
create_mock_router "$R3" dsa_plain
cp "${R3}/etc/config/network" "${R3}/network.orig"
SNAKEOIL_ROOT="$R3" PATH="${R3}/bin:${PATH}" SSH_CONNECTION="192.168.1.50 55555 192.168.1.1 22" \
    dash "$SCRIPT" --preset balanced >/dev/null

assert_file_contains "${R3}/etc/config/network" "option name 'br-audio'" "Created isolated br-audio bridge"
assert_file_contains "${R3}/etc/config/network" "option vlan '88'" "Configured Audio VLAN 88"
assert_file_contains "${R3}/etc/config/network" "list ports 'lan4:u*'" "Selected unplugged non-SSH port lan4"
assert_file_contains "${R3}/etc/config/network" "list ports 'lan1'" "Kept active SSH port lan1 in br-lan"
assert_file_contains "${R3}/etc/config/network" "option igmp_snooping '1'" "Enabled IGMP snooping"
assert_file_contains "${R3}/etc/config/dhcp" "option leasetime '168h'" "Set 7-day DHCP lease on Audio VLAN"
assert_file_contains "${R3}/etc/config/dhcp" "option cachesize '2048'" "Boosted dnsmasq cache"
assert_file_contains "${R3}/etc/config/firewall" "option name 'audio'" "Created audio firewall zone"
assert_file_contains "${R3}/etc/nftables.d/99-snakeoil-audio.nft" "snakeoil_audio_storm_control" "Installed fw4 storm control chain"
assert_file_contains "${R3}/etc/nftables.d/99-snakeoil-audio.nft" "ip dscp set cs4" "Installed DSCP CS4 marking in balanced mode"
if ! grep -Eq '^[[:space:]]*table ' "${R3}/etc/nftables.d/99-snakeoil-audio.nft" 2>/dev/null; then
    pass "No illegal nested table inet fw4 in /etc/nftables.d"
else
    fail "Illegal nested table declaration found in /etc/nftables.d/99-snakeoil-audio.nft"
fi
assert_file_contains "${R3}/etc/sysctl.d/99-snakeoil-audio.conf" "tcp_congestion_control = bbr" "Enabled BBR when available"
assert_file_contains "${R3}/etc/sysctl.d/99-snakeoil-audio.conf" "default_qdisc = fq_codel" "Enabled fq_codel qdisc"
assert_eq "$(cat "${R3}/sys/class/leds/power:green/brightness")" "0" "LED Silence Mode turned off sysfs LEDs"
assert_eq "$(cat "${R3}/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")" "performance" "CPU governor locked to performance"
assert_file_contains "${R3}/mock_calls.log" "ethtool --set-eee lan4 eee off" "Disabled EEE via ethtool"
assert_eq "$(cat "${R3}/sys/bus/usb/devices/usb1/authorized")" "1" "Balanced mode kept USB enabled"
assert_exists "${R3}/usr/bin/snakeoilwrt-revert" "Installed standalone snakeoilwrt-revert helper"
assert_exists "${R3}/www/snakeoil/index.html" "Installed LuCI crayon Web UI HTML"
assert_exists "${R3}/www/cgi-bin/snakeoilwrt" "Installed LuCI CGI backend"
assert_exists "${R3}/usr/share/luci/menu.d/luci-app-snakeoilwrt.json" "Registered LuCI Network -> SnakeoilWRT menu"
assert_exists "${R3}/www/luci-static/resources/view/snakeoilwrt/main.js" "Installed LuCI view module"
assert_file_contains "${R3}/usr/share/luci/menu.d/luci-app-snakeoilwrt.json" '"admin/status/snakeoilwrt"' "Registered LuCI Status -> SnakeoilWRT menu"

# CGI GET status & POST dry-run check
SNAKEOIL_ROOT="$R3" PATH="${R3}/bin:${PATH}" REQUEST_METHOD=GET HTTP_X_SNAKEOIL_SESSION= \
    dash "${R3}/www/cgi-bin/snakeoilwrt" | grep -Fq '403 Forbidden' \
    && pass "CGI denies unauthenticated reads" || fail "CGI accepted an unauthenticated read"

printf 'action=revert' | \
    SNAKEOIL_ROOT="$R3" PATH="${R3}/bin:${PATH}" REQUEST_METHOD=POST HTTP_X_SNAKEOIL_SESSION=ffffffffffffffffffffffffffffffff \
    dash "${R3}/www/cgi-bin/snakeoilwrt" | grep -Fq '403 Forbidden' \
    && pass "CGI denies writes from an unknown session" || fail "CGI accepted an unknown session"

export HTTP_X_SNAKEOIL_SESSION=0123456789abcdef0123456789abcdef
SNAKEOIL_ROOT="$R3" PATH="${R3}/bin:${PATH}" REQUEST_METHOD=GET \
    dash "${R3}/www/cgi-bin/snakeoilwrt" | grep -Fq '"installed":true' \
    && pass "CGI GET status returns installed=true JSON" || fail "CGI GET status failed"

printf 'action=dry-run&preset=purist&vlan=77&subnet=192.168.77&leds=1&dscp=0&force_100m=1&disable_usb=1&disable_unused=1&disable_wifi=0' | \
    SNAKEOIL_ROOT="$R3" PATH="${R3}/bin:${PATH}" REQUEST_METHOD=POST \
    dash "${R3}/www/cgi-bin/snakeoilwrt" | grep -Fq "DRY-RUN" \
    && pass "CGI POST dry-run executes cleanly" || fail "CGI POST dry-run failed"

# Idempotency check (run twice!)
SNAKEOIL_ROOT="$R3" PATH="${R3}/bin:${PATH}" SSH_CONNECTION="192.168.1.50 55555 192.168.1.1 22" \
    dash "$SCRIPT" --preset balanced >/dev/null
_cnt="$(grep -c "option name 'br-audio'" "${R3}/etc/config/network")"
assert_eq "$_cnt" "1" "Idempotent: second run did not duplicate br-audio"

# Status check
SNAKEOIL_ROOT="$R3" PATH="${R3}/bin:${PATH}" dash "$SCRIPT" --status | grep -q "Active Preset     : balanced" \
    && pass "--status reports active balanced preset" || fail "--status output unexpected"

# Revert check
SNAKEOIL_ROOT="$R3" PATH="${R3}/bin:${PATH}" dash "$SCRIPT" --revert >/dev/null
cmp -s "${R3}/etc/config/network" "${R3}/network.orig" && pass "--revert restored exact original network config" || fail "--revert failed to restore network config"
assert_not_exists "${R3}/etc/init.d/snakeoil-tune" "--revert removed init script"
assert_not_exists "${R3}/etc/nftables.d/99-snakeoil-audio.nft" "--revert removed nftables drop-in"
assert_not_exists "${R3}/etc/sysctl.d/99-snakeoil-audio.conf" "--revert removed sysctl drop-in"
assert_not_exists "${R3}/www/snakeoil/index.html" "--revert removed LuCI crayon Web UI"
assert_not_exists "${R3}/www/cgi-bin/snakeoilwrt" "--revert removed CGI backend"
assert_not_exists "${R3}/usr/share/luci/menu.d/luci-app-snakeoilwrt.json" "--revert removed LuCI menu entry"

# ------------------------------------------------------------------------------
# Test 4: Purist Preset (100Mbps, USB Off, Unused Ports Off, Zero-QoS)
# ------------------------------------------------------------------------------
echo "=== Test 4: Purist Preset (100Mbps, USB Off, Unused Ports Off, Zero-QoS) ==="
R4="${TMPBASE}/r4"
create_mock_router "$R4" dsa_plain
SNAKEOIL_ROOT="$R4" PATH="${R4}/bin:${PATH}" SSH_CONNECTION="192.168.1.50 55555 192.168.1.1 22" \
    dash "$SCRIPT" --preset purist >/dev/null

assert_file_contains "${R4}/mock_calls.log" "ethtool -s lan4 speed 100 duplex full autoneg on" "Purist preset locked lan4 to 100Mbps Full Duplex"
assert_eq "$(cat "${R4}/sys/bus/usb/devices/usb1/authorized")" "0" "Purist preset disabled USB host controller"
assert_file_contains "${R4}/mock_calls.log" "ip link set lan3 down" "Purist preset shut down unplugged spare port lan3"
assert_file_not_contains "${R4}/mock_calls.log" "ip link set lan1 down" "Purist preset did NOT shut down active SSH port lan1"
assert_file_not_contains "${R4}/etc/nftables.d/99-snakeoil-audio.nft" "ip dscp set" "Purist preset skipped DSCP (Zero-QoS)"

# Verify standalone snakeoilwrt-revert restores USB authorized=1
SNAKEOIL_ROOT="$R4" PATH="${R4}/bin:${PATH}" dash "${R4}/usr/bin/snakeoilwrt-revert" >/dev/null
assert_eq "$(cat "${R4}/sys/bus/usb/devices/usb1/authorized")" "1" "snakeoilwrt-revert re-enabled USB controller"

# ------------------------------------------------------------------------------
# Test 5: USB Extroot Safety Protection
# ------------------------------------------------------------------------------
echo "=== Test 5: USB Extroot Safety Check ==="
R5="${TMPBASE}/r5"
create_mock_router "$R5" dsa_plain
printf "/dev/sda1 /overlay ext4 rw 0 0\n" > "${R5}/proc/mounts"
SNAKEOIL_ROOT="$R5" PATH="${R5}/bin:${PATH}" dash "$SCRIPT" --disable-usb >/dev/null
assert_eq "$(cat "${R5}/sys/bus/usb/devices/usb1/authorized")" "1" "Protected USB extroot from --disable-usb!"

# ------------------------------------------------------------------------------
# Test 6: SSH-over-Wi-Fi Lockout Guard
# ------------------------------------------------------------------------------
echo "=== Test 6: SSH-over-Wi-Fi Guard (--preset extreme) ==="
R6="${TMPBASE}/r6"
create_mock_router "$R6" dsa_plain
SNAKEOIL_ROOT="$R6" PATH="${R6}/bin:${PATH}" \
    SSH_CONNECTION="192.168.1.50 55555 192.168.1.1 22" \
    MOCK_FDB_LINE="aa:bb:cc:dd:ee:01 dev phy0-ap0 master br-lan" \
    dash "$SCRIPT" --preset extreme >/dev/null
assert_file_not_contains "${R6}/etc/config/wireless" "option disabled '1'" "Refused to kill Wi-Fi when SSH session is over Wi-Fi"

# ------------------------------------------------------------------------------
# Test 7: Existing DSA VLAN-filtered bridge, swconfig, and single-port topologies
# ------------------------------------------------------------------------------
echo "=== Test 7: DSA-VLAN, Legacy swconfig, and Single-Port Topologies ==="
R7A="${TMPBASE}/r7a"
create_mock_router "$R7A" dsa_vlan
SNAKEOIL_ROOT="$R7A" PATH="${R7A}/bin:${PATH}" dash "$SCRIPT" --vlan 66 --subnet 192.168.66 >/dev/null
assert_file_contains "${R7A}/etc/config/network" "option device 'br-lan.66'" "dsa_vlan created br-lan.66"
assert_file_contains "${R7A}/etc/config/network" "option vlan '66'" "dsa_vlan created bridge-vlan 66"

R7B="${TMPBASE}/r7b"
create_mock_router "$R7B" swconfig
SNAKEOIL_ROOT="$R7B" PATH="${R7B}/bin:${PATH}" dash "$SCRIPT" >/dev/null
assert_file_contains "${R7B}/etc/config/network" "option vlan '88'" "swconfig created switch_vlan 88"
assert_file_contains "${R7B}/etc/config/network" "option ports '4 0t'" "swconfig moved port 4 + tagged CPU 0t to VLAN 88"
assert_file_contains "${R7B}/etc/config/network" "option ports '1 2 3 0t'" "swconfig kept ports 1-3 + 0t on VLAN 1"

R7C="${TMPBASE}/r7c"
create_mock_router "$R7C" single_port
SNAKEOIL_ROOT="$R7C" PATH="${R7C}/bin:${PATH}" dash "$SCRIPT" >/dev/null
assert_file_contains "${R7C}/etc/config/network" "option type '8021q'" "single_port created tagged 802.1Q VLAN device"
assert_file_contains "${R7C}/etc/config/network" "option vid '88'" "single_port set VID 88"

# ------------------------------------------------------------------------------
# Test 8: Offline One-Liner End-to-End Execution
# ------------------------------------------------------------------------------
echo "=== Test 8: Offline One-Liner End-to-End Execution ==="
sh "${REPO_DIR}/tools/build-oneliner.sh" >/dev/null
R8="${TMPBASE}/r8"
create_mock_router "$R8" dsa_plain
SNAKEOIL_ROOT="$R8" PATH="${R8}/bin:${PATH}" SSH_CONNECTION="192.168.1.50 55555 192.168.1.1 22" \
    dash "${REPO_DIR}/dist/oneliner-purist.txt" >/dev/null
assert_file_contains "${R8}/etc/config/network" "option name 'br-audio'" "Offline Purist one-liner executed cleanly end-to-end"
assert_eq "$(cat "${R8}/sys/bus/usb/devices/usb1/authorized")" "0" "Offline Purist one-liner applied USB Silence Mode"
cmp -s "${REPO_DIR}/webui/index.html" "${R8}/www/snakeoil/index.html" \
    && pass "Offline Purist one-liner unpacked the exact embedded LuCI Web UI" \
    || fail "Offline Purist one-liner unpacked an incorrect LuCI Web UI"
assert_file_contains "${R8}/www/snakeoil/index.html" "จัดการเครือข่ายเสียง" "Embedded LuCI EazyUI includes Thai language support"
assert_file_contains "${R8}/www/snakeoil/index.html" "data:font/woff2;base64," "Embedded LuCI EazyUI inlines WOFF2 fonts for offline use"
assert_file_not_contains "${R8}/www/snakeoil/index.html" "https://fonts.googleapis.com" "Embedded LuCI EazyUI has zero external Google Fonts dependencies"
assert_file_not_contains "${R8}/www/snakeoil/index.html" "https://fonts.gstatic.com" "Embedded LuCI EazyUI has zero external gstatic dependencies"

# ------------------------------------------------------------------------------
# Test 9: EazyUI CGI Endpoints (Ports, VLAN Matrix, Wireless Manager, WAN)
# ------------------------------------------------------------------------------
echo "=== Test 9: EazyUI CGI Endpoints (Ports, VLANs, Wireless, WAN) ==="
R9="${TMPBASE}/r9"
create_mock_router "$R9" dsa_plain
SNAKEOIL_ROOT="$R9" PATH="${R9}/bin:${PATH}" dash "$SCRIPT" --preset balanced >/dev/null

# 9a. Status JSON returns ports, radios, ssids, wan
_st="$(SNAKEOIL_ROOT="$R9" PATH="${R9}/bin:${PATH}" REQUEST_METHOD=GET dash "${R9}/www/cgi-bin/snakeoilwrt")"
printf '%s' "$_st" | grep -Fq '"ports":[' && pass "CGI status returns live ports JSON" || fail "CGI status missing ports"
printf '%s' "$_st" | grep -Fq '"radios":[' && pass "CGI status returns live radios JSON" || fail "CGI status missing radios"
printf '%s' "$_st" | grep -Fq '"wan":{' && pass "CGI status returns live WAN JSON" || fail "CGI status missing wan"

# 9b. Save Ports (move lan3 -> audio @ 100Mbps, lan2 -> disabled)
printf 'action=save-ports&ports=lan1%%3Alan%%3Aauto%%3Aoff%%3A1%%2Clan2%%3Adisabled%%3Aauto%%3Aoff%%3A0%%2Clan3%%3Aaudio%%3A100%%3Aoff%%3A1' | \
    SNAKEOIL_ROOT="$R9" PATH="${R9}/bin:${PATH}" REQUEST_METHOD=POST dash "${R9}/www/cgi-bin/snakeoilwrt" >/dev/null
assert_file_contains "${R9}/mock_calls.log" "ethtool -s lan3 speed 100 duplex full autoneg on" "EazyUI save-ports set lan3 to 100Mbps"
assert_file_contains "${R9}/mock_calls.log" "ip link set lan2 down" "EazyUI save-ports disabled lan2"

# 9c. Save VLANs (create VLAN 30 iot with lan2 tagged + DHCP)
printf 'action=save-vlans&vlans=30%%7Ciot%%7C192.168.30%%7Cisolated%%7C1%%7Clan1%%3D-%%3Blan2%%3Dt%%3Blan3%%3D-%%3Blan4%%3D-' | \
    SNAKEOIL_ROOT="$R9" PATH="${R9}/bin:${PATH}" REQUEST_METHOD=POST dash "${R9}/www/cgi-bin/snakeoilwrt" >/dev/null
assert_file_contains "${R9}/etc/config/network" "option vlan '30'" "EazyUI save-vlans created bridge-vlan 30"
assert_file_contains "${R9}/etc/config/network" "list ports 'lan2:t'" "EazyUI save-vlans tagged lan2 on VLAN 30"
assert_file_contains "${R9}/etc/config/network" "option ipaddr '192.168.30.1'" "EazyUI save-vlans set VLAN 30 gateway"
assert_file_contains "${R9}/etc/config/firewall" "option name 'iot'" "EazyUI save-vlans created iot firewall zone"

# 9d. Save Wireless (update radio0 + add new SSID mapped to audio VLAN)
printf 'action=save-wireless&radios=radio0%%7C36%%7CHE80%%7C18%%7CTH%%7C0&ssids=eazy_audio%%7Cradio0%%7CAudioWiFi%%7Csae-mixed%%7Csecret1234%%7Caudio%%7C0%%7C1%%7C1%%7C0' | \
    SNAKEOIL_ROOT="$R9" PATH="${R9}/bin:${PATH}" REQUEST_METHOD=POST dash "${R9}/www/cgi-bin/snakeoilwrt" >/dev/null
assert_file_contains "${R9}/etc/config/wireless" "option htmode 'HE80'" "EazyUI save-wireless updated radio0 htmode"
assert_file_contains "${R9}/etc/config/wireless" "option ssid 'AudioWiFi'" "EazyUI save-wireless created AudioWiFi SSID"
assert_file_contains "${R9}/etc/config/wireless" "option network 'audio'" "EazyUI save-wireless mapped SSID to audio VLAN"
assert_file_contains "${R9}/etc/config/wireless" "option isolate '1'" "EazyUI save-wireless enabled client isolation"

# 9e. Save WAN (PPPoE + ISP VLAN 10 + MTU 1492 + Hardware Offloading + Custom DNS)
printf 'action=save-wan&proto=pppoe&device=wan&vid=10&mtu=1492&username=user%%40isp&password=pppoepass&dns=1.1.1.1%%2C9.9.9.9&macaddr=AA%%3ABB%%3ACC%%3ADD%%3AEE%%3AFF&offload=hw&ipv6=0&peerdns=0&mtufix=1&synflood=1' | \
    SNAKEOIL_ROOT="$R9" PATH="${R9}/bin:${PATH}" REQUEST_METHOD=POST dash "${R9}/www/cgi-bin/snakeoilwrt" >/dev/null
assert_file_contains "${R9}/etc/config/network" "option proto 'pppoe'" "EazyUI save-wan set PPPoE protocol"
assert_file_contains "${R9}/etc/config/network" "option device 'wan.10'" "EazyUI save-wan bound wan.10 ISP VLAN"
assert_file_contains "${R9}/etc/config/network" "option mtu '1492'" "EazyUI save-wan set MTU 1492"
assert_file_contains "${R9}/etc/config/network" "option username 'user@isp'" "EazyUI save-wan saved PPPoE username"
assert_file_contains "${R9}/etc/config/network" "option macaddr 'AA:BB:CC:DD:EE:FF'" "EazyUI save-wan cloned MAC address"
assert_file_contains "${R9}/etc/config/firewall" "option flow_offloading_hw '1'" "EazyUI save-wan enabled hardware flow offloading"

echo ""
echo "======================================================================"
printf "Test Summary: %d passed, %d failed\n" "$PASS" "$FAIL"
echo "======================================================================"
[ "$FAIL" -eq 0 ]
