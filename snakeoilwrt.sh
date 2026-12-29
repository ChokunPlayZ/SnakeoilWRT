#!/bin/sh
# ==============================================================================
# SnakeoilWRT — Free OpenWrt "Audiophile Network Optimization" Suite
# ==============================================================================
# Applies every software tweak commonly marketed inside overpriced "audiophile
# routers", boutique network switches, and paid "audio network tuning" services
# for ฿0.00 on any OpenWrt router.
#
# Spoiler: TCP/IP is checksummed and asynchronous DACs buffer & re-clock locally.
# Your bits were already bit-perfect. Still, you get a tidy isolated VLAN,
# IGMP snooping, lower bufferbloat, dark LEDs, and your money stays in your
# wallet.
#
# POSIX / BusyBox ash compatible. Zero external dependencies required.
# ==============================================================================

set -eu

VERSION="1.0.0"

# Allow sandboxed testing via SNAKEOIL_ROOT (empty on real OpenWrt routers)
ROOT="${SNAKEOIL_ROOT:-}"
STATE_DIR="${ROOT}/etc/snakeoilwrt"
BACKUP_DIR="${STATE_DIR}/backup"
META_FILE="${STATE_DIR}/state.env"
SYSCTL_FILE="${ROOT}/etc/sysctl.d/99-snakeoil-audio.conf"
NFT_FILE="${ROOT}/etc/nftables.d/99-snakeoil-audio.nft"
FW3_USER_FILE="${ROOT}/etc/firewall.user"
INIT_FILE="${ROOT}/etc/init.d/snakeoil-tune"
REVERT_BIN="${ROOT}/usr/bin/snakeoilwrt-revert"
SELF_BIN="${ROOT}/usr/bin/snakeoilwrt"
WEBUI_DIR="${ROOT}/www/snakeoil"
CGI_FILE="${ROOT}/www/cgi-bin/snakeoilwrt"
LUCI_MENU="${ROOT}/usr/share/luci/menu.d/luci-app-snakeoilwrt.json"
LUCI_ACL="${ROOT}/usr/share/rpcd/acl.d/luci-app-snakeoilwrt.json"
LUCI_VIEW_DIR="${ROOT}/www/luci-static/resources/view/snakeoilwrt"

# Defaults (safe balanced preset)
ACTION="apply"
PRESET="balanced"
DRY_RUN=0
ASSUME_YES=0
AUDIO_VLAN="88"
AUDIO_SUBNET="192.168.88"
AUDIO_PORT=""
ENABLE_VLAN=1
ENABLE_IGMP=1
ENABLE_STORM_CTRL=1
DISABLE_EEE=1
DISABLE_LEDS=1
ENABLE_SYSCTL=1
ENABLE_CPU_PERF=1
ENABLE_DNS_TUNE=1
ENABLE_DSCP=1
FORCE_100M=0
DISABLE_USB=0
DISABLE_UNUSED_PORTS=0
DISABLE_WIFI=0
ALLOW_AUDIO_TO_LAN=0
CUSTOM_DNS=""
INSTALL_TOOLS=0
INSTALL_WEBUI=1
SKIP_RELOAD=0

# Detected runtime facts
TOPOLOGY="unknown"
BR_LAN_SEC=""
SSH_PORT=""
SSH_OVER_WIFI=0
CHOSEN_AUDIO_PORT=""
AUDIO_IFACE_DEV=""
SW_DEV=""
SW_CPU_PORT=""
SW_LAN_VLAN_SEC=""
LAN_BASE_DEV=""
CHANGED_COUNT=0

# Colors (disabled automatically when not a TTY)
if [ -t 1 ]; then
    C_RST='\033[0m'
    C_BOLD='\033[1m'
    C_DIM='\033[2m'
    C_GRN='\033[32m'
    C_YEL='\033[33m'
    C_CYN='\033[36m'
    C_MAG='\033[35m'
    C_RED='\033[31m'
else
    C_RST='' C_BOLD='' C_DIM='' C_GRN='' C_YEL='' C_CYN='' C_MAG='' C_RED=''
fi

# ------------------------------------------------------------------------------
# Logging & Helpers
# ------------------------------------------------------------------------------
banner() {
    printf "%b\n" "${C_MAG}${C_BOLD}======================================================================${C_RST}"
    printf "%b\n" "${C_MAG}${C_BOLD}  SnakeoilWRT v${VERSION} — OpenWrt Audio Network Path Optimizer${C_RST}"
    printf "%b\n" "${C_MAG}${C_BOLD}======================================================================${C_RST}"
}

info()  { printf "%b\n" "${C_CYN}[INFO]${C_RST}  $*"; }
ok()    { printf "%b\n" "${C_GRN}[OK]${C_RST}    $*"; }
warn()  { printf "%b\n" "${C_YEL}[WARN]${C_RST}  $*"; }
err()   { printf "%b\n" "${C_RED}[ERR]${C_RST}   $*" >&2; }
step()  { printf "\n%b\n" "${C_BOLD}==> $*${C_RST}"; }

dry() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf "%b\n" "${C_DIM}[DRY-RUN] $*${C_RST}"
        return 0
    fi
    return 1
}

has_cmd() {
    command -v "$1" >/dev/null 2>&1
}

is_uint() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

usage() {
    cat <<'EOF'
SnakeoilWRT — Replicate overpriced "audiophile router" software tweaks
on any OpenWrt router for free.

USAGE:
  snakeoilwrt.sh [OPTIONS]
  wget -qO- <URL>/snakeoilwrt.sh | sh
  wget -qO- <URL>/snakeoilwrt.sh | sh -s -- --preset purist

ACTIONS:
  --apply                  Apply optimizations (default)
  --dry-run                Show every change without modifying the router
  --status                 Inspect current SnakeoilWRT status and active tweaks
  --revert                 Restore original pre-SnakeoilWRT configuration cleanly
  -h, --help               Show this help message

PRESETS:
  --preset balanced        (Default) Safe on any router: dedicated Audio VLAN 88,
                           IGMP snooping, broadcast storm control, EEE off, LED
                           Silence Mode, fq_codel/BBR sysctl, CPU performance
                           governor, DNS cache boost, 7-day DHCP lease, DSCP CS4.
  --preset purist          Boutique "dedicated audio router" profile: adds
                           100Mbps Fixed Profile, USB Port Disabled, Unused
                           Ethernet Ports Disabled, and Zero-QoS bypass mode.
  --preset extreme         "Monastery Silence" mode: everything in 'purist' plus
                           disables all Wi-Fi radios (refuses if SSH is on Wi-Fi
                           unless --yes is also passed).

GRANULAR FLAGS:
  --vlan <2-4094>          Audio VLAN ID (default: 88)
  --subnet <A.B.C>         Audio /24 subnet prefix (default: 192.168.88)
  --audio-port <port>      Explicit physical LAN port for Audio VLAN (e.g. lan4)
  --no-vlan                Skip Audio VLAN creation (apply all other tweaks)
  --force-100m             Lock Audio port to 100Mbps Full Duplex (2-pair MLT-3)
  --disable-usb            Disable USB host ports (auto-skips if USB extroot)
  --disable-unused-ports   Shut down unplugged spare LAN ports ("no crosstalk")
  --no-wifi                Disable all Wi-Fi radios ("Zero-RF listening room")
  --keep-leds              Leave router status LEDs enabled
  --purist-no-qos          Skip DSCP CS4 marking ("zero packet inspection")
  --allow-audio-to-lan     Allow Audio VLAN -> Main LAN forwarding (e.g. NAS on LAN)
  --dns <ip1[,ip2]>        Set custom upstream DNS resolvers (e.g. 1.1.1.1,9.9.9.9)
  --install-tools          Try installing ethtool via opkg/apk if missing
  --no-webui               Skip installing the LuCI / uhttpd crayon Web UI
  --no-reload              Write configs without restarting network/firewall
  -y, --yes                Non-interactive confirmation for risky flags
EOF
}

# ------------------------------------------------------------------------------
# Argument Parsing
# ------------------------------------------------------------------------------
apply_preset() {
    case "$1" in
        balanced)
            PRESET="balanced"
            ;;
        purist)
            PRESET="purist"
            FORCE_100M=1
            DISABLE_USB=1
            DISABLE_UNUSED_PORTS=1
            ENABLE_DSCP=0
            ;;
        extreme)
            PRESET="extreme"
            FORCE_100M=1
            DISABLE_USB=1
            DISABLE_UNUSED_PORTS=1
            DISABLE_WIFI=1
            ENABLE_DSCP=0
            ;;
        *)
            err "Unknown preset: '$1' (expected: balanced, purist, extreme)"
            exit 1
            ;;
    esac
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --apply)                ACTION="apply" ;;
            --dry-run)              DRY_RUN=1 ;;
            --status)               ACTION="status" ;;
            --revert)               ACTION="revert" ;;
            --preset)
                [ $# -ge 2 ] || { err "--preset requires an argument"; exit 1; }
                shift
                apply_preset "$1"
                ;;
            --vlan)
                [ $# -ge 2 ] || { err "--vlan requires a VLAN ID"; exit 1; }
                shift
                is_uint "$1" && [ "$1" -ge 2 ] && [ "$1" -le 4094 ] || {
                    err "Invalid VLAN ID '$1' (must be 2..4094)"
                    exit 1
                }
                AUDIO_VLAN="$1"
                ;;
            --subnet)
                [ $# -ge 2 ] || { err "--subnet requires A.B.C prefix"; exit 1; }
                shift
                AUDIO_SUBNET="$1"
                ;;
            --audio-port)
                [ $# -ge 2 ] || { err "--audio-port requires a port name"; exit 1; }
                shift
                AUDIO_PORT="$1"
                ;;
            --no-vlan)              ENABLE_VLAN=0 ;;
            --force-100m)           FORCE_100M=1 ;;
            --disable-usb)          DISABLE_USB=1 ;;
            --disable-unused-ports) DISABLE_UNUSED_PORTS=1 ;;
            --no-wifi)              DISABLE_WIFI=1 ;;
            --keep-leds)            DISABLE_LEDS=0 ;;
            --purist-no-qos)        ENABLE_DSCP=0 ;;
            --allow-audio-to-lan)   ALLOW_AUDIO_TO_LAN=1 ;;
            --dns)
                [ $# -ge 2 ] || { err "--dns requires comma-separated IPs"; exit 1; }
                shift
                CUSTOM_DNS="$1"
                ;;
            --install-tools)        INSTALL_TOOLS=1 ;;
            --no-webui)             INSTALL_WEBUI=0 ;;
            --no-reload)            SKIP_RELOAD=1 ;;
            -y|--yes)               ASSUME_YES=1 ;;
            -h|--help)              usage; exit 0 ;;
            *)
                err "Unknown option: $1 (try --help)"
                exit 1
                ;;
        esac
        shift
    done
}

# ------------------------------------------------------------------------------
# Environment & Topology Discovery
# ------------------------------------------------------------------------------
check_openwrt() {
    if [ -z "$ROOT" ] && [ "$(id -u)" -ne 0 ]; then
        err "SnakeoilWRT must be run as root on your OpenWrt router."
        exit 1
    fi
    if ! has_cmd uci; then
        err "'uci' not found — this script is designed for OpenWrt routers."
        exit 1
    fi
    if [ ! -f "${ROOT}/etc/openwrt_release" ] && [ ! -f "${ROOT}/etc/config/network" ]; then
        err "OpenWrt configuration files not found under ${ROOT}/etc."
        exit 1
    fi
}

get_openwrt_model() {
    if [ -f "${ROOT}/tmp/sysinfo/model" ]; then
        cat "${ROOT}/tmp/sysinfo/model" 2>/dev/null || echo "Unknown OpenWrt Device"
    elif [ -f "${ROOT}/etc/openwrt_release" ]; then
        awk -F"'" '/DISTRIB_DESCRIPTION/ {print $2; exit}' "${ROOT}/etc/openwrt_release" 2>/dev/null || echo "OpenWrt Router"
    else
        echo "OpenWrt Router"
    fi
}

get_openwrt_version() {
    if [ -f "${ROOT}/etc/openwrt_release" ]; then
        awk -F"'" '/DISTRIB_RELEASE/ {print $2; exit}' "${ROOT}/etc/openwrt_release" 2>/dev/null || echo "unknown"
    else
        echo "unknown"
    fi
}

get_total_ram_kb() {
    if [ -r "${ROOT}/proc/meminfo" ]; then
        awk '/^MemTotal:/ {print $2; exit}' "${ROOT}/proc/meminfo" 2>/dev/null || echo 131072
    else
        echo 131072
    fi
}

# Find UCI section ID (e.g. @device[0] or br_lan) for a given config/type/option=value
find_uci_section() {
    _cfg="$1"
    _type="$2"
    _opt="$3"
    _val="$4"
    uci show "$_cfg" 2>/dev/null | awk -v t="$_type" -v o="$_opt" -v v="$_val" '
        $0 ~ ("=" t "$") {
            sec = $0
            sub(/=.*$/, "", sec)
            is_type[sec] = 1
        }
        $0 ~ ("\\." o "='\''" v "'\''$") {
            sec = $0
            sub("\\." o "=.*$", "", sec)
            if (is_type[sec]) {
                print sec
                exit
            }
        }
    '
}

# Detect which physical port (and whether Wi-Fi) carries the current SSH session
detect_ssh_port() {
    SSH_PORT=""
    SSH_OVER_WIFI=0
    [ -n "${SSH_CONNECTION:-}" ] || return 0

    _client_ip="$(printf '%s' "$SSH_CONNECTION" | awk '{print $1}')"
    [ -n "$_client_ip" ] || return 0

    _mac=""
    _dev=""
    if has_cmd ip; then
        _neigh="$(ip neigh show "$_client_ip" 2>/dev/null | head -n 1 || true)"
        _mac="$(printf '%s' "$_neigh" | awk '{for(i=1;i<=NF;i++) if($i=="lladdr") print $(i+1)}')"
        _dev="$(printf '%s' "$_neigh" | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}')"
    fi
    if [ -z "$_mac" ] && [ -r "${ROOT}/proc/net/arp" ]; then
        _mac="$(awk -v ip="$_client_ip" '$1==ip {print $4; exit}' "${ROOT}/proc/net/arp" 2>/dev/null || true)"
        _dev="$(awk -v ip="$_client_ip" '$1==ip {print $6; exit}' "${ROOT}/proc/net/arp" 2>/dev/null || true)"
    fi

    if [ -n "$_mac" ] && has_cmd bridge; then
        _fdb_dev="$(bridge fdb show 2>/dev/null | awk -v m="$(printf '%s' "$_mac" | tr 'A-Z' 'a-z')" '
            tolower($1)==m {
                for(i=1;i<=NF;i++) if($i=="dev") { print $(i+1); exit }
            }
        ')"
        [ -n "$_fdb_dev" ] && SSH_PORT="$_fdb_dev"
    fi
    if [ -z "$SSH_PORT" ] && [ -n "$_dev" ] && [ "$_dev" != "br-lan" ]; then
        SSH_PORT="$_dev"
    fi

    case "$SSH_PORT" in
        wlan*|phy*|ath*|rax*|ra[0-9]*|wl*)
            SSH_OVER_WIFI=1
            ;;
    esac
}

# Detect router switch/bridge architecture: dsa_plain, dsa_vlan, swconfig, single_port
detect_topology() {
    BR_LAN_SEC="$(find_uci_section network device name br-lan || true)"

    if [ -n "$BR_LAN_SEC" ]; then
        _vf="$(uci -q get "${BR_LAN_SEC}.vlan_filtering" || echo "0")"
        _ports="$(uci -q get "${BR_LAN_SEC}.ports" || true)"
        _pcount=0
        for _p in $_ports; do
            _pcount=$((_pcount + 1))
        done

        if [ "$_vf" = "1" ]; then
            TOPOLOGY="dsa_vlan"
            return 0
        elif [ "$_pcount" -ge 2 ]; then
            TOPOLOGY="dsa_plain"
            return 0
        else
            if uci show network 2>/dev/null | grep -q '=switch_vlan$'; then
                TOPOLOGY="swconfig"
                return 0
            fi
            TOPOLOGY="single_port"
            LAN_BASE_DEV="${_ports:-br-lan}"
            return 0
        fi
    fi

    if uci show network 2>/dev/null | grep -q '=switch_vlan$'; then
        TOPOLOGY="swconfig"
        return 0
    fi

    TOPOLOGY="single_port"
    LAN_BASE_DEV="$(uci -q get network.lan.device || uci -q get network.lan.ifname || echo "eth0")"
    LAN_BASE_DEV="$(printf '%s' "$LAN_BASE_DEV" | awk '{print $1}')"
}

# Choose a safe physical LAN port for the Audio VLAN (never stealing SSH port)
pick_dsa_audio_port() {
    _ports="$1"
    if [ -n "$AUDIO_PORT" ]; then
        _found=0
        for _p in $_ports; do
            [ "$_p" = "$AUDIO_PORT" ] && _found=1
        done
        _existing_audio_ports="$(uci -q get network.snakeoil_br_audio.ports || true)"
        for _p in $_existing_audio_ports; do
            [ "$_p" = "$AUDIO_PORT" ] && _found=1
        done
        if [ "$_found" -eq 0 ]; then
            warn "Requested --audio-port '${AUDIO_PORT}' not found in br-lan (${_ports}); using it anyway."
        fi
        if [ -n "$SSH_PORT" ] && [ "$AUDIO_PORT" = "$SSH_PORT" ] && [ "$ASSUME_YES" -ne 1 ]; then
            err "Refusing to move active SSH port '${SSH_PORT}' to Audio VLAN (pass --yes to override)."
            exit 1
        fi
        CHOSEN_AUDIO_PORT="$AUDIO_PORT"
        return 0
    fi

    # Reuse existing Audio port on re-runs for idempotency
    _prev="$(uci -q get network.snakeoil_br_audio.ports || true)"
    if [ -n "$_prev" ]; then
        CHOSEN_AUDIO_PORT="$(printf '%s' "$_prev" | awk '{print $1}')"
        return 0
    fi

    # Prefer an unplugged non-SSH port (last one first), else last non-SSH port
    _unplugged=""
    _fallback=""
    for _p in $_ports; do
        [ "$_p" = "$SSH_PORT" ] && continue
        _fallback="$_p"
        if [ -r "${ROOT}/sys/class/net/${_p}/carrier" ]; then
            _car="$(cat "${ROOT}/sys/class/net/${_p}/carrier" 2>/dev/null || echo "1")"
            [ "$_car" = "0" ] && _unplugged="$_p"
        fi
    done

    if [ -n "$_unplugged" ]; then
        CHOSEN_AUDIO_PORT="$_unplugged"
    elif [ -n "$_fallback" ]; then
        CHOSEN_AUDIO_PORT="$_fallback"
    else
        CHOSEN_AUDIO_PORT=""
    fi
}

# ------------------------------------------------------------------------------
# Backup & Revert Script Installation
# ------------------------------------------------------------------------------
create_backup() {
    step "Snapshotting pristine OpenWrt configuration"
    if [ -d "$BACKUP_DIR" ] && [ -f "${BACKUP_DIR}/network" ]; then
        ok "Original backup already exists at ${BACKUP_DIR} (preserved intact)"
        return 0
    fi
    if dry "mkdir -p ${BACKUP_DIR} && cp /etc/config/{network,firewall,dhcp,system,wireless} ${BACKUP_DIR}/"; then
        return 0
    fi
    mkdir -p "$BACKUP_DIR"
    for _cfg in network firewall dhcp system wireless; do
        if [ -f "${ROOT}/etc/config/${_cfg}" ]; then
            cp -p "${ROOT}/etc/config/${_cfg}" "${BACKUP_DIR}/${_cfg}"
        fi
    done
    ok "Original configs backed up to ${BACKUP_DIR}"
}

install_revert_helper() {
    if dry "Install standalone revert helper at ${REVERT_BIN}"; then
        return 0
    fi
    mkdir -p "$(dirname "$REVERT_BIN")"
    cat <<'EOF' > "$REVERT_BIN"
#!/bin/sh
# Standalone revert tool installed by SnakeoilWRT
set -eu
ROOT="${SNAKEOIL_ROOT:-}"
STATE_DIR="${ROOT}/etc/snakeoilwrt"
BACKUP_DIR="${STATE_DIR}/backup"

if [ ! -d "$BACKUP_DIR" ]; then
    echo "[ERR] No SnakeoilWRT backup found at ${BACKUP_DIR}" >&2
    exit 1
fi

echo "==> Stopping and removing SnakeoilWRT runtime tuning..."
if [ -x "${ROOT}/etc/init.d/snakeoil-tune" ]; then
    "${ROOT}/etc/init.d/snakeoil-tune" disable 2>/dev/null || true
    rm -f "${ROOT}/etc/init.d/snakeoil-tune"
fi
rm -f "${ROOT}/etc/sysctl.d/99-snakeoil-audio.conf"
rm -f "${ROOT}/etc/nftables.d/99-snakeoil-audio.nft"
rm -rf "${ROOT}/www/snakeoil" "${ROOT}/www/luci-static/resources/view/snakeoilwrt"
rm -f "${ROOT}/www/cgi-bin/snakeoilwrt" \
      "${ROOT}/usr/share/luci/menu.d/luci-app-snakeoilwrt.json" \
      "${ROOT}/usr/share/rpcd/acl.d/luci-app-snakeoilwrt.json" \
      "${ROOT}/usr/bin/snakeoilwrt"

if [ -f "${ROOT}/etc/firewall.user" ]; then
    awk '
        /^# BEGIN SNAKEOILWRT$/ { skip=1; next }
        /^# END SNAKEOILWRT$/   { skip=0; next }
        !skip { print }
    ' "${ROOT}/etc/firewall.user" > "${ROOT}/etc/firewall.user.tmp"
    mv "${ROOT}/etc/firewall.user.tmp" "${ROOT}/etc/firewall.user"
fi

echo "==> Restoring original /etc/config files..."
for cfg in network firewall dhcp system wireless; do
    if [ -f "${BACKUP_DIR}/${cfg}" ]; then
        cp -p "${BACKUP_DIR}/${cfg}" "${ROOT}/etc/config/${cfg}"
    fi
done

for auth in "${ROOT}"/sys/bus/usb/devices/*/authorized; do
    [ -w "$auth" ] && echo 1 > "$auth" 2>/dev/null || true
done

rm -rf "$STATE_DIR"

if [ -z "$ROOT" ]; then
    echo "==> Reloading OpenWrt services..."
    sysctl --system >/dev/null 2>&1 || true
    /etc/init.d/system reload 2>/dev/null || true
    /etc/init.d/dnsmasq restart 2>/dev/null || true
    /etc/init.d/firewall restart 2>/dev/null || true
    /etc/init.d/network restart 2>/dev/null || true
fi

echo "[OK] SnakeoilWRT completely reverted. Your router is back to stock configuration."
EOF
    chmod +x "$REVERT_BIN"
    ok "Installed standalone undo command: ${REVERT_BIN}"
}

do_revert() {
    banner
    step "Reverting SnakeoilWRT"
    if [ ! -d "$BACKUP_DIR" ]; then
        err "No backup found at ${BACKUP_DIR}. Nothing to revert."
        exit 1
    fi
    if dry "Would restore configs from ${BACKUP_DIR} and remove SnakeoilWRT files"; then
        return 0
    fi

    if [ -x "$INIT_FILE" ]; then
        if [ -z "$ROOT" ]; then
            "$INIT_FILE" disable 2>/dev/null || true
        fi
        rm -f "$INIT_FILE"
    fi
    rm -f "$SYSCTL_FILE" "$NFT_FILE" "$REVERT_BIN" "$SELF_BIN" "$CGI_FILE" "$LUCI_MENU" "$LUCI_ACL"
    rm -rf "$WEBUI_DIR" "$LUCI_VIEW_DIR"

    if [ -f "$FW3_USER_FILE" ]; then
        awk '
            /^# BEGIN SNAKEOILWRT$/ { skip=1; next }
            /^# END SNAKEOILWRT$/   { skip=0; next }
            !skip { print }
        ' "$FW3_USER_FILE" > "${FW3_USER_FILE}.tmp"
        mv "${FW3_USER_FILE}.tmp" "$FW3_USER_FILE"
    fi

    for _cfg in network firewall dhcp system wireless; do
        if [ -f "${BACKUP_DIR}/${_cfg}" ]; then
            cp -p "${BACKUP_DIR}/${_cfg}" "${ROOT}/etc/config/${_cfg}"
            ok "Restored /etc/config/${_cfg}"
        fi
    done

    for _auth in "${ROOT}"/sys/bus/usb/devices/*/authorized; do
        [ -w "$_auth" ] && echo 1 > "$_auth" 2>/dev/null || true
    done

    rm -rf "$STATE_DIR"

    # Refresh LuCI menu cache if present
    rm -f "${ROOT}"/tmp/luci-indexcache* 2>/dev/null || true

    if [ "$SKIP_RELOAD" -eq 0 ] && [ -z "$ROOT" ]; then
        info "Reloading OpenWrt services..."
        sysctl --system >/dev/null 2>&1 || true
        /etc/init.d/system reload 2>/dev/null || true
        /etc/init.d/dnsmasq restart 2>/dev/null || true
        /etc/init.d/firewall restart 2>/dev/null || true
        /etc/init.d/network restart 2>/dev/null || true
    fi
    ok "SnakeoilWRT reverted cleanly. Enjoy your ฿0 stock OpenWrt router!"
}

# ------------------------------------------------------------------------------
# Optimization Modules
# ------------------------------------------------------------------------------

# Module 1: Dedicated Audio Streaming VLAN & Subnet
configure_audio_vlan() {
    [ "$ENABLE_VLAN" -eq 1 ] || { info "Audio VLAN skipped (--no-vlan)"; return 0; }
    step "1. Dedicated 'Audio Streaming' VLAN (VLAN ${AUDIO_VLAN}, ${AUDIO_SUBNET}.0/24)"

    case "$TOPOLOGY" in
        dsa_plain)
            _lan_ports="$(uci -q get "${BR_LAN_SEC}.ports" || true)"
            pick_dsa_audio_port "$_lan_ports"
            if [ -z "$CHOSEN_AUDIO_PORT" ]; then
                warn "No spare non-SSH LAN port available on ${BR_LAN_SEC}; falling back to tagged VLAN on br-lan."
                TOPOLOGY="single_port"
                LAN_BASE_DEV="br-lan"
                configure_audio_vlan
                return 0
            fi

            AUDIO_IFACE_DEV="br-audio.${AUDIO_VLAN}"
            info "DSA router detected (${BR_LAN_SEC}). Isolating port '${CHOSEN_AUDIO_PORT}' into dedicated br-audio VLAN ${AUDIO_VLAN}."
            [ -n "$SSH_PORT" ] && info "Active SSH session protected on port '${SSH_PORT}' (untouched)."

            if ! dry "Move '${CHOSEN_AUDIO_PORT}' -> br-audio (VLAN ${AUDIO_VLAN}, ${AUDIO_SUBNET}.1/24)"; then
                uci -q del_list "${BR_LAN_SEC}.ports=${CHOSEN_AUDIO_PORT}" || true
                uci -q delete network.snakeoil_br_audio || true
                uci -q delete network.snakeoil_bvlan_audio || true
                uci -q delete network.audio || true

                uci set network.snakeoil_br_audio='device'
                uci set network.snakeoil_br_audio.name='br-audio'
                uci set network.snakeoil_br_audio.type='bridge'
                uci set network.snakeoil_br_audio.vlan_filtering='1'
                uci set network.snakeoil_br_audio.igmp_snooping='1'
                uci set network.snakeoil_br_audio.multicast_querier='1'
                uci add_list network.snakeoil_br_audio.ports="$CHOSEN_AUDIO_PORT"

                uci set network.snakeoil_bvlan_audio='bridge-vlan'
                uci set network.snakeoil_bvlan_audio.device='br-audio'
                uci set network.snakeoil_bvlan_audio.vlan="$AUDIO_VLAN"
                uci add_list network.snakeoil_bvlan_audio.ports="${CHOSEN_AUDIO_PORT}:u*"

                uci set network.audio='interface'
                uci set network.audio.device="$AUDIO_IFACE_DEV"
                uci set network.audio.proto='static'
                uci set network.audio.ipaddr="${AUDIO_SUBNET}.1"
                uci set network.audio.netmask='255.255.255.0'
            fi
            ok "Port '${CHOSEN_AUDIO_PORT}' isolated onto Audio VLAN ${AUDIO_VLAN} (${AUDIO_SUBNET}.1/24)"
            ;;

        dsa_vlan)
            _lan_ports="$(uci -q get "${BR_LAN_SEC}.ports" || true)"
            pick_dsa_audio_port "$_lan_ports"
            if [ -z "$CHOSEN_AUDIO_PORT" ]; then
                warn "No spare port found on VLAN-filtered br-lan; creating tagged VLAN ${AUDIO_VLAN} only."
            fi
            AUDIO_IFACE_DEV="br-lan.${AUDIO_VLAN}"
            info "DSA VLAN-filtered bridge detected. Adding bridge-vlan ${AUDIO_VLAN} on br-lan."

            if ! dry "Configure bridge-vlan ${AUDIO_VLAN} on br-lan (port: ${CHOSEN_AUDIO_PORT:-none})"; then
                uci -q delete network.snakeoil_bvlan_audio || true
                uci -q delete network.audio || true

                if [ -n "$CHOSEN_AUDIO_PORT" ]; then
                    _v1_sec="$(find_uci_section network bridge-vlan vlan 1 || true)"
                    if [ -n "$_v1_sec" ]; then
                        uci -q del_list "${_v1_sec}.ports=${CHOSEN_AUDIO_PORT}:u*" || true
                        uci -q del_list "${_v1_sec}.ports=${CHOSEN_AUDIO_PORT}:u" || true
                        uci -q del_list "${_v1_sec}.ports=${CHOSEN_AUDIO_PORT}" || true
                    fi
                fi

                uci set network.snakeoil_bvlan_audio='bridge-vlan'
                uci set network.snakeoil_bvlan_audio.device='br-lan'
                uci set network.snakeoil_bvlan_audio.vlan="$AUDIO_VLAN"
                if [ -n "$CHOSEN_AUDIO_PORT" ]; then
                    uci add_list network.snakeoil_bvlan_audio.ports="${CHOSEN_AUDIO_PORT}:u*"
                fi

                uci set network.audio='interface'
                uci set network.audio.device="$AUDIO_IFACE_DEV"
                uci set network.audio.proto='static'
                uci set network.audio.ipaddr="${AUDIO_SUBNET}.1"
                uci set network.audio.netmask='255.255.255.0'
            fi
            ok "Configured bridge-vlan ${AUDIO_VLAN} on br-lan (${AUDIO_SUBNET}.1/24)"
            ;;

        swconfig)
            SW_LAN_VLAN_SEC="$(find_uci_section network switch_vlan vlan 1 || true)"
            if [ -z "$SW_LAN_VLAN_SEC" ]; then
                warn "Could not locate switch_vlan 1; falling back to tagged 802.1Q VLAN."
                TOPOLOGY="single_port"
                LAN_BASE_DEV="$(uci -q get network.lan.ifname || uci -q get network.lan.device || echo eth0)"
                LAN_BASE_DEV="$(printf '%s' "$LAN_BASE_DEV" | awk '{print $1}' | cut -d. -f1)"
                configure_audio_vlan
                return 0
            fi
            SW_DEV="$(uci -q get "${SW_LAN_VLAN_SEC}.device" || echo "switch0")"
            _sw_ports="$(uci -q get "${SW_LAN_VLAN_SEC}.ports" || true)"
            SW_CPU_PORT=""
            _ext_ports=""
            for _p in $_sw_ports; do
                case "$_p" in
                    *t) SW_CPU_PORT="$_p" ;;
                    *)  _ext_ports="${_ext_ports:+$_ext_ports }$_p" ;;
                esac
            done

            if [ -n "$AUDIO_PORT" ]; then
                CHOSEN_AUDIO_PORT="$AUDIO_PORT"
            else
                CHOSEN_AUDIO_PORT="$(printf '%s' "$_ext_ports" | awk '{print $NF}')"
            fi

            _lan_if="$(uci -q get network.lan.ifname || uci -q get network.lan.device || echo "eth0.1")"
            _eth_base="$(printf '%s' "$_lan_if" | awk '{print $1}' | cut -d. -f1)"
            AUDIO_IFACE_DEV="${_eth_base}.${AUDIO_VLAN}"

            info "Legacy swconfig switch (${SW_DEV}) detected. Moving switch port '${CHOSEN_AUDIO_PORT}' to VLAN ${AUDIO_VLAN}."
            if ! dry "Move swconfig port '${CHOSEN_AUDIO_PORT}' to VLAN ${AUDIO_VLAN} on ${AUDIO_IFACE_DEV}"; then
                _new_lan_ports=""
                for _p in $_sw_ports; do
                    [ "$_p" = "$CHOSEN_AUDIO_PORT" ] && continue
                    _new_lan_ports="${_new_lan_ports:+$_new_lan_ports }$_p"
                done
                uci set "${SW_LAN_VLAN_SEC}.ports=${_new_lan_ports}"

                uci -q delete network.snakeoil_swvlan_audio || true
                uci -q delete network.audio || true

                uci set network.snakeoil_swvlan_audio='switch_vlan'
                uci set network.snakeoil_swvlan_audio.device="$SW_DEV"
                uci set network.snakeoil_swvlan_audio.vlan="$AUDIO_VLAN"
                uci set network.snakeoil_swvlan_audio.ports="${CHOSEN_AUDIO_PORT} ${SW_CPU_PORT}"

                uci set network.audio='interface'
                uci set network.audio.device="$AUDIO_IFACE_DEV"
                uci set network.audio.ifname="$AUDIO_IFACE_DEV"
                uci set network.audio.proto='static'
                uci set network.audio.ipaddr="${AUDIO_SUBNET}.1"
                uci set network.audio.netmask='255.255.255.0'
            fi
            ok "Swconfig port '${CHOSEN_AUDIO_PORT}' isolated onto ${AUDIO_IFACE_DEV} (${AUDIO_SUBNET}.1/24)"
            ;;

        single_port|*)
            _base="${LAN_BASE_DEV:-br-lan}"
            AUDIO_IFACE_DEV="audio.${AUDIO_VLAN}"
            info "Single-port LAN detected (${_base}). Creating tagged 802.1Q Audio VLAN ${AUDIO_VLAN} (${AUDIO_IFACE_DEV})."
            info "Untagged LAN remains 100% untouched (plug a managed switch or VLAN-capable streamer for VLAN ${AUDIO_VLAN})."
            if ! dry "Create 802.1Q VLAN device ${AUDIO_IFACE_DEV} on ${_base} (${AUDIO_SUBNET}.1/24)"; then
                uci -q delete network.snakeoil_dev_audio || true
                uci -q delete network.audio || true

                uci set network.snakeoil_dev_audio='device'
                uci set network.snakeoil_dev_audio.name="$AUDIO_IFACE_DEV"
                uci set network.snakeoil_dev_audio.type='8021q'
                uci set network.snakeoil_dev_audio.ifname="$_base"
                uci set network.snakeoil_dev_audio.vid="$AUDIO_VLAN"

                uci set network.audio='interface'
                uci set network.audio.device="$AUDIO_IFACE_DEV"
                uci set network.audio.proto='static'
                uci set network.audio.ipaddr="${AUDIO_SUBNET}.1"
                uci set network.audio.netmask='255.255.255.0'
            fi
            ok "Created tagged 802.1Q Audio VLAN ${AUDIO_VLAN} (${AUDIO_SUBNET}.1/24)"
            ;;
    esac

    # DHCP server for Audio VLAN with 7-day lease (minimizes DHCP renewal broadcast chatter)
    if ! dry "Configure DHCP pool on Audio VLAN (168h lease to minimize renewal chatter)"; then
        uci -q delete dhcp.snakeoil_audio || true
        uci set dhcp.snakeoil_audio='dhcp'
        uci set dhcp.snakeoil_audio.interface='audio'
        uci set dhcp.snakeoil_audio.start='100'
        uci set dhcp.snakeoil_audio.limit='50'
        uci set dhcp.snakeoil_audio.leasetime='168h'
    fi

    # Firewall zone & inter-VLAN hygiene
    if ! dry "Configure 'audio' firewall zone (WAN access + LAN->Audio control, block NetBIOS/SSDP chatter)"; then
        uci -q delete firewall.snakeoil_zone_audio || true
        uci -q delete firewall.snakeoil_fwd_audio_wan || true
        uci -q delete firewall.snakeoil_fwd_lan_audio || true
        uci -q delete firewall.snakeoil_fwd_audio_lan || true
        uci -q delete firewall.snakeoil_rule_no_chatter || true

        uci set firewall.snakeoil_zone_audio='zone'
        uci set firewall.snakeoil_zone_audio.name='audio'
        uci add_list firewall.snakeoil_zone_audio.network='audio'
        uci set firewall.snakeoil_zone_audio.input='ACCEPT'
        uci set firewall.snakeoil_zone_audio.output='ACCEPT'
        uci set firewall.snakeoil_zone_audio.forward='REJECT'

        # Allow Audio -> WAN (online music streaming services)
        uci set firewall.snakeoil_fwd_audio_wan='forwarding'
        uci set firewall.snakeoil_fwd_audio_wan.src='audio'
        uci set firewall.snakeoil_fwd_audio_wan.dest='wan'

        # Allow Main LAN -> Audio (mobile/desktop remote control apps)
        uci set firewall.snakeoil_fwd_lan_audio='forwarding'
        uci set firewall.snakeoil_fwd_lan_audio.src='lan'
        uci set firewall.snakeoil_fwd_lan_audio.dest='audio'

        # Optional: allow Audio -> Main LAN (if local NAS lives on main LAN)
        if [ "$ALLOW_AUDIO_TO_LAN" -eq 1 ]; then
            uci set firewall.snakeoil_fwd_audio_lan='forwarding'
            uci set firewall.snakeoil_fwd_audio_lan.src='audio'
            uci set firewall.snakeoil_fwd_audio_lan.dest='lan'
        fi

        # Drop noisy host/IoT discovery chatter (NetBIOS 137-138, SSDP 1900) into Audio VLAN
        uci set firewall.snakeoil_rule_no_chatter='rule'
        uci set firewall.snakeoil_rule_no_chatter.name='SnakeoilWRT-Drop-Chatter-To-Audio'
        uci set firewall.snakeoil_rule_no_chatter.src='lan'
        uci set firewall.snakeoil_rule_no_chatter.dest='audio'
        uci set firewall.snakeoil_rule_no_chatter.proto='udp'
        uci set firewall.snakeoil_rule_no_chatter.dest_port='137-138 1900'
        uci set firewall.snakeoil_rule_no_chatter.target='DROP'
    fi
    CHANGED_COUNT=$((CHANGED_COUNT + 1))
}

# Module 2: Broadcast & Multicast Noise Floor Reduction
configure_broadcast_control() {
    step "2. Broadcast & Multicast 'Noise Floor' Reduction"

    if [ "$ENABLE_IGMP" -eq 1 ] && [ -n "$BR_LAN_SEC" ]; then
        if ! dry "Enable igmp_snooping=1 and multicast_querier=1 on ${BR_LAN_SEC}"; then
            uci set "${BR_LAN_SEC}.igmp_snooping='1'"
            uci set "${BR_LAN_SEC}.multicast_querier='1'"
        fi
        ok "IGMP Snooping & Multicast Querier enabled on br-lan"
    fi

    if [ -f "${ROOT}/etc/config/wireless" ]; then
        _wifaces="$(uci show wireless 2>/dev/null | awk '/=wifi-iface$/ {sub(/=.*$/,""); print}')"
        for _wi in $_wifaces; do
            if ! dry "Enable multicast_to_unicast=1 on ${_wi}"; then
                uci set "${_wi}.multicast_to_unicast='1'"
            fi
        done
        [ -n "$_wifaces" ] && ok "Wi-Fi multicast-to-unicast enabled (stops low-rate multicast floods)"
    fi

    _target_dev="${AUDIO_IFACE_DEV:-br-lan}"
    if has_cmd fw4 || [ -d "${ROOT}/etc/nftables.d" ]; then
        if ! dry "Write nftables broadcast storm control + DSCP rules to ${NFT_FILE}"; then
            mkdir -p "$(dirname "$NFT_FILE")"
            {
                echo "# SnakeoilWRT — Broadcast/Multicast Storm Control & Audio QoS"
                echo "# Included inside 'table inet fw4' automatically by firewall4."
                echo ""
                echo "chain snakeoil_audio_storm_control {"
                echo "    type filter hook prerouting priority -140; policy accept;"
                echo "    # Throttle broadcast/multicast storms on Audio interface (keeps ARP/DHCP/mDNS working)"
                echo "    iifname \"${_target_dev}\" pkttype { broadcast, multicast } limit rate over 30/second burst 50 packets counter drop comment \"SnakeoilWRT storm control\""
                echo "}"
                if [ "$ENABLE_DSCP" -eq 1 ] && [ "$ENABLE_VLAN" -eq 1 ]; then
                    echo ""
                    echo "chain snakeoil_audio_dscp {"
                    echo "    type filter hook postrouting priority -140; policy accept;"
                    echo "    # Mark Audio VLAN IPv4 traffic with DSCP CS4 for fq_codel/CAKE priority"
                    echo "    ip saddr ${AUDIO_SUBNET}.0/24 ip dscp set cs4 comment \"SnakeoilWRT audio priority\""
                    echo "    ip daddr ${AUDIO_SUBNET}.0/24 ip dscp set cs4 comment \"SnakeoilWRT audio priority\""
                    echo "}"
                fi
            } > "$NFT_FILE"
        fi
        if [ "$ENABLE_DSCP" -eq 1 ] && [ "$ENABLE_VLAN" -eq 1 ]; then
            ok "fw4 nftables storm control (30 pkt/s cap) + DSCP CS4 audio marking installed"
        else
            ok "fw4 nftables storm control (30 pkt/s cap) installed (Purist Zero-QoS mode: no DSCP rewriting)"
        fi
    elif [ -f "$FW3_USER_FILE" ] || has_cmd iptables; then
        if ! dry "Write fw3 iptables broadcast storm control rules to ${FW3_USER_FILE}"; then
            [ -f "$FW3_USER_FILE" ] || : > "$FW3_USER_FILE"
            awk '
                /^# BEGIN SNAKEOILWRT$/ { skip=1; next }
                /^# END SNAKEOILWRT$/   { skip=0; next }
                !skip { print }
            ' "$FW3_USER_FILE" > "${FW3_USER_FILE}.tmp"
            mv "${FW3_USER_FILE}.tmp" "$FW3_USER_FILE"
            cat <<EOF >> "$FW3_USER_FILE"
# BEGIN SNAKEOILWRT
iptables -N SNAKEOIL_STORM 2>/dev/null || iptables -F SNAKEOIL_STORM
iptables -A SNAKEOIL_STORM -m limit --limit 30/sec --limit-burst 50 -j RETURN
iptables -A SNAKEOIL_STORM -j DROP
iptables -C PREROUTING -t mangle -i "${_target_dev}" -m pkttype --pkt-type broadcast -j SNAKEOIL_STORM 2>/dev/null || \
    iptables -A PREROUTING -t mangle -i "${_target_dev}" -m pkttype --pkt-type broadcast -j SNAKEOIL_STORM 2>/dev/null || true
# END SNAKEOILWRT
EOF
        fi
        ok "fw3 iptables broadcast storm control rules installed"
    fi
    CHANGED_COUNT=$((CHANGED_COUNT + 1))
}

# Module 3: LED Silence Mode (UCI + Runtime sysfs)
configure_leds() {
    if [ "$DISABLE_LEDS" -ne 1 ]; then
        info "LED Silence Mode skipped (--keep-leds)"
        return 0
    fi
    step "3. LED Silence Mode (Zero PCB Ground-Plane Switching Noise)"

    _leds="$(uci show system 2>/dev/null | awk '/=led$/ {sub(/=.*$/,""); print}')"
    for _l in $_leds; do
        if ! dry "Disable UCI LED ${_l} (trigger=none, default=0)"; then
            uci set "${_l}.trigger='none'"
            uci set "${_l}.default='0'"
        fi
    done
    ok "All UCI LEDs silenced (plus runtime /sys/class/leds blackout in boot script)"
    CHANGED_COUNT=$((CHANGED_COUNT + 1))
}

# Module 4: Kernel TCP/IP & Bufferbloat Sysctl Tuning
configure_sysctl() {
    [ "$ENABLE_SYSCTL" -eq 1 ] || return 0
    step "4. Kernel TCP/IP & ARP 'Deterministic Pacing' (sysctl)"

    _ram_kb="$(get_total_ram_kb)"
    if [ "$_ram_kb" -ge 262144 ]; then
        _rmem_max=4194304
        _wmem_max=4194304
    elif [ "$_ram_kb" -ge 131072 ]; then
        _rmem_max=1048576
        _wmem_max=1048576
    else
        _rmem_max=524288
        _wmem_max=524288
    fi

    _qdisc="fq_codel"
    _cc=""
    if [ -r "${ROOT}/proc/sys/net/ipv4/tcp_available_congestion_control" ]; then
        if grep -qw "bbr" "${ROOT}/proc/sys/net/ipv4/tcp_available_congestion_control" 2>/dev/null; then
            _cc="bbr"
        fi
    fi

    if ! dry "Write RAM-safe kernel tuning (${_ram_kb}KB RAM -> ${_rmem_max}B max sockbuf) to ${SYSCTL_FILE}"; then
        mkdir -p "$(dirname "$SYSCTL_FILE")"
        {
            echo "# SnakeoilWRT — Kernel Network & ARP Chatter Tuning"
            echo "# RAM detected: ${_ram_kb} KB"
            echo ""
            echo "# Keep TCP cwnd steady between tracks (no slow-start stutter after idle)"
            echo "net.ipv4.tcp_slow_start_after_idle = 0"
            echo "net.ipv4.tcp_no_metrics_save = 1"
            echo "net.ipv4.tcp_sack = 1"
            echo "net.ipv4.tcp_timestamps = 1"
            if [ -e "${ROOT}/proc/sys/net/ipv4/tcp_low_latency" ]; then
                echo "net.ipv4.tcp_low_latency = 1"
            fi
            echo ""
            echo "# Reduce bufferbloat with fair queueing (legitimately useful!)"
            echo "net.core.default_qdisc = ${_qdisc}"
            if [ -n "$_cc" ]; then
                echo "net.ipv4.tcp_congestion_control = ${_cc}"
            fi
            echo ""
            echo "# Extended ARP neighbor cache to cut periodic ARP broadcast chatter"
            echo "net.ipv4.neigh.default.gc_stale_time = 300"
            echo "net.ipv4.neigh.default.base_reachable_time_ms = 120000"
            echo ""
            echo "# RAM-safe socket buffer ceilings"
            echo "net.core.rmem_max = ${_rmem_max}"
            echo "net.core.wmem_max = ${_wmem_max}"
        } > "$SYSCTL_FILE"
    fi
    ok "Sysctl tuning written (${_qdisc}${_cc:+ + $_cc}, extended ARP cache, ${_rmem_max}B cap)"
    CHANGED_COUNT=$((CHANGED_COUNT + 1))
}

# Module 5: DNS Cache Boost & Quiet Daemons
configure_dns_and_daemons() {
    step "5. Local DNS Caching & Stripping Background Chatter"

    if [ "$ENABLE_DNS_TUNE" -eq 1 ] && [ -f "${ROOT}/etc/config/dhcp" ]; then
        if ! dry "Boost dnsmasq local cache (cachesize=2048, min_cache_ttl=300)"; then
            uci set dhcp.@dnsmasq[0].cachesize='2048'
            uci set dhcp.@dnsmasq[0].min_cache_ttl='300'
            uci set dhcp.@dnsmasq[0].rebind_protection='1'
            if [ -n "$CUSTOM_DNS" ]; then
                uci set dhcp.@dnsmasq[0].noresolv='1'
                uci -q delete dhcp.@dnsmasq[0].server || true
                _old_ifs="$IFS"
                IFS=','
                for _ns in $CUSTOM_DNS; do
                    uci add_list dhcp.@dnsmasq[0].server="$_ns"
                done
                IFS="$_old_ifs"
            fi
        fi
        ok "dnsmasq cache boosted to 2048 entries${CUSTOM_DNS:+ (upstream: $CUSTOM_DNS)}"
    fi

    if [ -f "${ROOT}/etc/config/system" ]; then
        if ! dry "Reduce system log noise (conloglevel=4, cronloglevel=9)"; then
            uci set system.@system[0].conloglevel='4'
            uci set system.@system[0].cronloglevel='9'
        fi
    fi

    if [ -x "${ROOT}/etc/init.d/miniupnpd" ]; then
        if ! dry "Disable miniupnpd daemon"; then
            if [ -z "$ROOT" ]; then
                /etc/init.d/miniupnpd stop 2>/dev/null || true
                /etc/init.d/miniupnpd disable 2>/dev/null || true
            fi
        fi
        ok "Disabled miniupnpd background daemon"
    fi
    CHANGED_COUNT=$((CHANGED_COUNT + 1))
}

# Module 6: Optional Zero-RF Mode (Disable Wi-Fi)
configure_wifi_silence() {
    [ "$DISABLE_WIFI" -eq 1 ] || return 0
    step "6. Zero-RF Listening Room Mode (Disable Wi-Fi Radios)"

    if [ ! -f "${ROOT}/etc/config/wireless" ]; then
        info "No wireless configuration found (router is already wired-only)."
        return 0
    fi

    if [ "$SSH_OVER_WIFI" -eq 1 ] && [ "$ASSUME_YES" -ne 1 ]; then
        warn "Your current SSH session appears to be over Wi-Fi (${SSH_PORT})!"
        warn "Skipping Wi-Fi shutdown to avoid locking you out (pass --yes to force)."
        return 0
    fi

    _radios="$(uci show wireless 2>/dev/null | awk '/=wifi-device$/ {sub(/=.*$/,""); print}')"
    for _r in $_radios; do
        if ! dry "Disable wireless radio ${_r}"; then
            uci set "${_r}.disabled='1'"
        fi
    done
    ok "All Wi-Fi radios disabled (Zero 2.4/5/6GHz RF pollution)"
    CHANGED_COUNT=$((CHANGED_COUNT + 1))
}

# Module 7: Optional ethtool installation
maybe_install_tools() {
    [ "$INSTALL_TOOLS" -eq 1 ] || return 0
    has_cmd ethtool && return 0
    step "Installing optional 'ethtool' for PHY EEE / 100Mbps control"
    if dry "Install ethtool via opkg or apk"; then
        return 0
    fi
    if has_cmd apk; then
        apk update >/dev/null 2>&1 && apk add ethtool >/dev/null 2>&1 && ok "Installed ethtool (apk)" || warn "Could not install ethtool (offline?); continuing gracefully"
    elif has_cmd opkg; then
        opkg update >/dev/null 2>&1 && opkg install ethtool >/dev/null 2>&1 && ok "Installed ethtool (opkg)" || warn "Could not install ethtool (offline?); continuing gracefully"
    fi
}

# Module 8: Persistent Hardware/Boot Tuning Script (/etc/init.d/snakeoil-tune)
install_boot_tuner() {
    step "7. Persistent Hardware Tuning (EEE Off, CPU Performance, Optional 100M / USB / Unused Ports)"

    if ! dry "Install boot-time hardware tuning service at ${INIT_FILE}"; then
        mkdir -p "$(dirname "$INIT_FILE")"
        cat <<EOF > "$INIT_FILE"
#!/bin/sh /etc/rc.common
# SnakeoilWRT persistent runtime hardware tuning
START=99

SNAKEOIL_ROOT="\${SNAKEOIL_ROOT:-}"
DISABLE_EEE="${DISABLE_EEE}"
DISABLE_LEDS="${DISABLE_LEDS}"
ENABLE_CPU_PERF="${ENABLE_CPU_PERF}"
FORCE_100M="${FORCE_100M}"
DISABLE_USB="${DISABLE_USB}"
DISABLE_UNUSED_PORTS="${DISABLE_UNUSED_PORTS}"
AUDIO_PORT="${CHOSEN_AUDIO_PORT}"
SSH_PORT="${SSH_PORT}"

is_usb_extroot() {
    # Safety check: never disable USB if rootfs/overlay is mounted from a USB drive!
    [ -r "\${SNAKEOIL_ROOT}/proc/mounts" ] || return 1
    awk '\$2=="/" || \$2=="/overlay" {print \$1}' "\${SNAKEOIL_ROOT}/proc/mounts" | while read -r dev; do
        case "\$dev" in
            /dev/sd*|/dev/usb*) echo "USB"; break ;;
        esac
    done | grep -q "USB"
}

start() {
    # 1. Disable Energy Efficient Ethernet (IEEE 802.3az / Green Ethernet)
    if [ "\$DISABLE_EEE" = "1" ] && command -v ethtool >/dev/null 2>&1; then
        for netpath in "\${SNAKEOIL_ROOT}"/sys/class/net/*; do
            [ -d "\$netpath" ] || continue
            iface="\$(basename "\$netpath")"
            case "\$iface" in
                lo|br-*|wlan*|phy*|wg*|tun*|tap*|*.*) continue ;;
            esac
            ethtool --set-eee "\$iface" eee off tx-lpi off >/dev/null 2>&1 || \
                ethtool --set-eee "\$iface" eee off >/dev/null 2>&1 || true
        done
    fi

    # 2. LED Silence Mode via sysfs
    if [ "\$DISABLE_LEDS" = "1" ]; then
        for led in "\${SNAKEOIL_ROOT}"/sys/class/leds/*; do
            [ -d "\$led" ] || continue
            [ -w "\$led/trigger" ] && echo none > "\$led/trigger" 2>/dev/null || true
            [ -w "\$led/brightness" ] && echo 0 > "\$led/brightness" 2>/dev/null || true
        done
    fi

    # 3. Lock CPU Scaling Governor to 'performance' (zero DVFS voltage stepping)
    if [ "\$ENABLE_CPU_PERF" = "1" ]; then
        for gov in "\${SNAKEOIL_ROOT}"/sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
            [ -w "\$gov" ] && echo performance > "\$gov" 2>/dev/null || true
        done
    fi

    # 4. Optional 100Mbps Fixed Profile on Audio Port (2-pair MLT-3 mode)
    if [ "\$FORCE_100M" = "1" ] && [ -n "\$AUDIO_PORT" ] && command -v ethtool >/dev/null 2>&1; then
        if [ -d "\${SNAKEOIL_ROOT}/sys/class/net/\${AUDIO_PORT}" ]; then
            ethtool -s "\$AUDIO_PORT" speed 100 duplex full autoneg on >/dev/null 2>&1 || \
                ethtool -s "\$AUDIO_PORT" advertise 0x008 >/dev/null 2>&1 || true
        fi
    fi

    # 5. Optional USB Port Silence Mode
    if [ "\$DISABLE_USB" = "1" ]; then
        if ! is_usb_extroot; then
            for auth in "\${SNAKEOIL_ROOT}"/sys/bus/usb/devices/*/authorized; do
                [ -w "\$auth" ] && echo 0 > "\$auth" 2>/dev/null || true
            done
        fi
    fi

    # 6. Optional Unused Physical LAN Port Shutdown ("Zero Crosstalk")
    if [ "\$DISABLE_UNUSED_PORTS" = "1" ] && command -v ip >/dev/null 2>&1; then
        for netpath in "\${SNAKEOIL_ROOT}"/sys/class/net/lan*; do
            [ -d "\$netpath" ] || continue
            p="\$(basename "\$netpath")"
            [ "\$p" = "\$AUDIO_PORT" ] && continue
            [ "\$p" = "\$SSH_PORT" ] && continue
            carrier="\$(cat "\$netpath/carrier" 2>/dev/null || echo "1")"
            if [ "\$carrier" = "0" ]; then
                ip link set "\$p" down >/dev/null 2>&1 || true
            fi
        done
    fi

    # 7. Apply sysctl tuning
    if [ -f "\${SNAKEOIL_ROOT}/etc/sysctl.d/99-snakeoil-audio.conf" ] && command -v sysctl >/dev/null 2>&1; then
        sysctl -p "\${SNAKEOIL_ROOT}/etc/sysctl.d/99-snakeoil-audio.conf" >/dev/null 2>&1 || true
    fi
}
EOF
        chmod +x "$INIT_FILE"
        if [ -z "$ROOT" ]; then
            "$INIT_FILE" enable 2>/dev/null || true
        fi
    fi

    ok "EEE disable configured $(has_cmd ethtool && echo '(ethtool present)' || echo '(install ethtool with --install-tools for PHY control)')"
    ok "CPU governor 'performance' lock configured"
    [ "$FORCE_100M" -eq 1 ] && ok "100Mbps Fixed Profile enabled on '${CHOSEN_AUDIO_PORT:-audio port}'"
    [ "$DISABLE_USB" -eq 1 ] && ok "USB Port Silence Mode enabled (auto-protects USB extroot)"
    [ "$DISABLE_UNUSED_PORTS" -eq 1 ] && ok "Unused LAN Port Shutdown enabled (unplugged spare ports powered down)"
    CHANGED_COUNT=$((CHANGED_COUNT + 1))
}

# BusyBox awk's %c drops NUL bytes. Emit octal escapes and let the shell write them.
decode_base64() {
    if command -v base64 >/dev/null 2>&1; then
        base64 -d;
    else
        LC_ALL=C awk '
            BEGIN {
                alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
                for (i = 0; i < 64; i++) value[substr(alphabet, i + 1, 1)] = i;
            }
            {
                sub(/\r$/, "");
                line_length = length($0);
                for (i = 1; i <= line_length; i += 4) {
                    a = value[substr($0, i, 1)];
                    b = value[substr($0, i + 1, 1)];
                    c = substr($0, i + 2, 1);
                    d = substr($0, i + 3, 1);
                    printf "\\0%03o", a * 4 + int(b / 16);
                    if (c != "=") printf "\\0%03o", (b % 16) * 16 + int(value[c] / 4);
                    if (d != "=") printf "\\0%03o", (value[c] % 4) * 64 + value[d];
                }
                print "";
            }
        ' | while IFS= read -r octets; do
            printf '%b' "$octets";
        done;
    fi;
}

# Module 9: LuCI & uhttpd Crayon Web UI + Sanitized CGI Backend
install_webui() {
    [ "$INSTALL_WEBUI" -eq 1 ] || { info "LuCI Web UI skipped (--no-webui)"; return 0; }
    step "8. Installing LuCI Crayon Web UI (EN / ไทย)"

    if dry "Install ${WEBUI_DIR}/index.html, ${CGI_FILE}, and LuCI menu/view registration"; then
        return 0
    fi

    # Install local copy of CLI if invoked from a file path so CGI can call it
    if [ -r "$0" ] && [ "$0" != "sh" ] && [ "$0" != "-sh" ] && [ "$0" != "dash" ] && [ "$0" != "/bin/sh" ]; then
        mkdir -p "$(dirname "$SELF_BIN")"
        cp -p "$0" "$SELF_BIN" 2>/dev/null || true
        chmod +x "$SELF_BIN" 2>/dev/null || true
    fi

    mkdir -p "$WEBUI_DIR" "$(dirname "$CGI_FILE")" "$(dirname "$LUCI_MENU")" "$LUCI_VIEW_DIR"

    # Prefer local webui/index.html when run from repo; else unpack embedded gzip+base64 payload
    _script_dir=""
    if [ -r "$0" ]; then
        _script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd || true)"
    fi
    if [ -n "$_script_dir" ] && [ -f "${_script_dir}/webui/index.html" ]; then
        cp "${_script_dir}/webui/index.html" "${WEBUI_DIR}/index.html"
    elif [ -n "${EMBEDDED_WEBUI_B64:-}" ]; then
        _webui_tmp="$(mktemp "${WEBUI_DIR}/.index.html.XXXXXX")"
        if ! printf '%s\n' "$EMBEDDED_WEBUI_B64" | decode_base64 | gzip -d > "$_webui_tmp"; then
            rm -f "$_webui_tmp"
            err "Could not decompress the embedded LuCI Web UI."
            return 1
        fi
        chmod 644 "$_webui_tmp"
        mv -f "$_webui_tmp" "${WEBUI_DIR}/index.html"
    fi

    # Strictly-validated CGI backend for LuCI EazyUI (Audio, Ports, VLANs, Wireless, WAN)
    cat <<'CGIEOF' > "$CGI_FILE"
#!/bin/sh
# SnakeoilWRT EazyUI OpenWrt CGI backend (strictly validated inputs, POSIX sh)
set -eu
ROOT="${SNAKEOIL_ROOT:-}"
META="${ROOT}/etc/snakeoilwrt/state.env"
CLI="${ROOT}/usr/bin/snakeoilwrt"
REV="${ROOT}/usr/bin/snakeoilwrt-revert"

# The browser sends its LuCI session in a header, which form submissions from
# other origins cannot set. Validate it with rpcd before reading any state.
session="${HTTP_X_SNAKEOIL_SESSION:-}"
session_user=""
case "$session" in
    ''|*[!0-9a-f]*) ;;
    *)
        if [ "${#session}" -eq 32 ]; then
            session_user="$(ubus call session get "{\"ubus_rpc_session\":\"$session\"}" 2>/dev/null |
                jsonfilter -e '@.values.username' 2>/dev/null || true)"
        fi
        ;;
esac
if [ "$session_user" != "root" ]; then
    printf 'Status: 403 Forbidden\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\n\r\n'
    printf '%s\n' 'Sign in to LuCI as root to access SnakeoilWRT controls.'
    exit 0
fi
case "${REQUEST_METHOD:-}" in
    GET|POST) ;;
    *)
        printf 'Status: 405 Method Not Allowed\r\nAllow: GET, POST\r\n\r\n'
        exit 0
        ;;
esac

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n\r' '  '
}

urldecode() {
    printf '%s' "$1" | awk '
        BEGIN {
            hex = "0123456789ABCDEF"
            for (i = 0; i < 16; i++) h[substr(hex, i+1, 1)] = i
        }
        {
            gsub(/\+/, " ")
            out = ""
            n = length($0)
            for (i = 1; i <= n; i++) {
                c = substr($0, i, 1)
                if (c == "%" && i + 2 <= n) {
                    c1 = toupper(substr($0, i+1, 1))
                    c2 = toupper(substr($0, i+2, 1))
                    if ((c1 in h) && (c2 in h)) {
                        out = out sprintf("%c", h[c1] * 16 + h[c2])
                        i += 2
                        continue
                    }
                }
                out = out c
            }
            printf "%s", out
        }
    '
}

get_param() {
    _raw="$(printf '%s' "$BODY" | tr '&' '\n' | awk -F= -v k="$1" '$1==k {print substr($0, index($0,"=")+1); exit}')"
    urldecode "$_raw"
}

find_br_lan() {
    uci show network 2>/dev/null | awk '
        /=device$/ { s=$0; sub(/=.*$/,"",s); dev[s]=1 }
        /\.name='\''br-lan'\''$/ { s=$0; sub(/\.name=.*$/,"",s); if (dev[s]) { print s; exit } }
    '
}

reload_net_fw() {
    if [ -z "$ROOT" ]; then
        /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
        /etc/init.d/firewall restart >/dev/null 2>&1 || true
        /etc/init.d/network restart >/dev/null 2>&1 || true
    fi
}

# --- GET ?action=status : Return full live router state JSON ---
if [ "${REQUEST_METHOD:-GET}" = "GET" ]; then
    printf "Content-Type: application/json\r\nCache-Control: no-store\r\n\r\n"
    _model="OpenWrt Router"
    [ -f "${ROOT}/tmp/sysinfo/model" ] && _model="$(cat "${ROOT}/tmp/sysinfo/model" 2>/dev/null || echo 'OpenWrt Router')"
    _inst="false"
    _preset="balanced"
    _topo="unknown"
    _vlan="88"
    if [ -f "$META" ]; then
        # shellcheck disable=SC1090
        . "$META"
        _inst="true"
        _preset="${SNAKEOIL_PRESET:-balanced}"
        _topo="${SNAKEOIL_TOPOLOGY:-unknown}"
        _vlan="${SNAKEOIL_VLAN:-88}"
    fi

    # WAN state
    _w_proto="$(uci -q get network.wan.proto || echo 'dhcp')"
    _w_dev="$(uci -q get network.wan.device || uci -q get network.wan.ifname || echo 'wan')"
    _w_vid=""
    case "$_w_dev" in
        *.*) _w_vid="${_w_dev##*.}"; _w_dev="${_w_dev%.*}" ;;
    esac
    _w_mtu="$(uci -q get network.wan.mtu || echo '1500')"
    _w_user="$(uci -q get network.wan.username || true)"
    _w_ip="$(uci -q get network.wan.ipaddr || true)"
    _w_mask="$(uci -q get network.wan.netmask || echo '255.255.255.0')"
    _w_gw="$(uci -q get network.wan.gateway || true)"
    _w_dns="$(uci -q get network.wan.dns | tr ' ' ',' || true)"
    _w_mac="$(uci -q get network.wan.macaddr || true)"
    _w_peer="$(uci -q get network.wan.peerdns || echo '1')"
    _fw_sw="$(uci -q get firewall.@defaults[0].flow_offloading || echo '0')"
    _fw_hw="$(uci -q get firewall.@defaults[0].flow_offloading_hw || echo '0')"
    _w_off="off"
    [ "$_fw_sw" = "1" ] && _w_off="sw"
    [ "$_fw_hw" = "1" ] && _w_off="hw"

    # Physical ports JSON
    _br_audio_ports="$(uci -q get network.snakeoil_br_audio.ports || true)"
    _ports_json=""
    for _np in "${ROOT}"/sys/class/net/wan "${ROOT}"/sys/class/net/lan*; do
        [ -d "$_np" ] || continue
        _pn="$(basename "$_np")"
        _car="$(cat "$_np/carrier" 2>/dev/null || echo '0')"
        _role="lan"
        [ "$_pn" = "wan" ] && _role="wan"
        for _ap in $_br_audio_ports; do [ "$_ap" = "$_pn" ] && _role="audio"; done
        _entry="$(printf '{"name":"%s","role":"%s","carrier":%s,"speed":"auto","eee":"off","up":true,"ssh":false}' \
            "$(json_escape "$_pn")" "$_role" "$_car")"
        _ports_json="${_ports_json:+${_ports_json},}${_entry}"
    done

    # Radios & SSIDs JSON from /etc/config/wireless
    _radios_json=""
    _ssids_json=""
    if [ -f "${ROOT}/etc/config/wireless" ]; then
        for _r in $(uci show wireless 2>/dev/null | awk '/=wifi-device$/ {sub(/^wireless\./,""); sub(/=.*$/,""); print}'); do
            _ch="$(uci -q get "wireless.${_r}.channel" || echo 'auto')"
            _ht="$(uci -q get "wireless.${_r}.htmode" || echo 'HT20')"
            _tx="$(uci -q get "wireless.${_r}.txpower" || echo '20')"
            _cc="$(uci -q get "wireless.${_r}.country" || echo 'TH')"
            _dis="$(uci -q get "wireless.${_r}.disabled" || echo '0')"
            _band="2.4 GHz"
            _bval="$(uci -q get "wireless.${_r}.band" || true)"
            if [ "$_bval" = "5g" ] || { case "$_ch" in ''|*[!0-9]*) false ;; *) [ "$_ch" -ge 36 ] ;; esac }; then
                _band="5 GHz"
            fi
            _re="$(printf '{"id":"%s","band":"%s","channel":"%s","htmode":"%s","txpower":"%s","country":"%s","disabled":%s}' \
                "$(json_escape "$_r")" "$_band" "$(json_escape "$_ch")" "$(json_escape "$_ht")" "$(json_escape "$_tx")" "$(json_escape "$_cc")" \
                "$( [ "$_dis" = "1" ] && echo true || echo false )")"
            _radios_json="${_radios_json:+${_radios_json},}${_re}"
        done
        for _s in $(uci show wireless 2>/dev/null | awk '/=wifi-iface$/ {sub(/^wireless\./,""); sub(/=.*$/,""); print}'); do
            _sd="$(uci -q get "wireless.${_s}.device" || echo 'radio0')"
            _sn="$(uci -q get "wireless.${_s}.ssid" || echo 'OpenWrt')"
            _se="$(uci -q get "wireless.${_s}.encryption" || echo 'psk2')"
            _sk="$(uci -q get "wireless.${_s}.key" || true)"
            _snet="$(uci -q get "wireless.${_s}.network" || echo 'lan')"
            _sdis="$(uci -q get "wireless.${_s}.disabled" || echo '0')"
            _siso="$(uci -q get "wireless.${_s}.isolate" || echo '0')"
            _sm2u="$(uci -q get "wireless.${_s}.multicast_to_unicast" || echo '1')"
            _shid="$(uci -q get "wireless.${_s}.hidden" || echo '0')"
            _sej="$(printf '{"id":"%s","device":"%s","ssid":"%s","encryption":"%s","key":"%s","network":"%s","disabled":%s,"isolate":%s,"m2u":%s,"hidden":%s}' \
                "$(json_escape "$_s")" "$(json_escape "$_sd")" "$(json_escape "$_sn")" "$(json_escape "$_se")" \
                "$(json_escape "$_sk")" "$(json_escape "$_snet")" \
                "$( [ "$_sdis" = "1" ] && echo true || echo false )" \
                "$( [ "$_siso" = "1" ] && echo true || echo false )" \
                "$( [ "$_sm2u" = "1" ] && echo true || echo false )" \
                "$( [ "$_shid" = "1" ] && echo true || echo false )")"
            _ssids_json="${_ssids_json:+${_ssids_json},}${_sej}"
        done
    fi

    printf '{"installed":%s,"preset":"%s","topology":"%s","vlan":"%s","model":"%s","ports":[%s],"radios":[%s],"ssids":[%s],"wan":{"proto":"%s","device":"%s","vid":"%s","mtu":"%s","username":"%s","ipaddr":"%s","netmask":"%s","gateway":"%s","dns":"%s","macaddr":"%s","offload":"%s","peerdns":%s}}\n' \
        "$_inst" "$(json_escape "$_preset")" "$(json_escape "$_topo")" "$(json_escape "$_vlan")" "$(json_escape "$_model")" \
        "$_ports_json" "$_radios_json" "$_ssids_json" \
        "$(json_escape "$_w_proto")" "$(json_escape "$_w_dev")" "$(json_escape "$_w_vid")" "$(json_escape "$_w_mtu")" \
        "$(json_escape "$_w_user")" "$(json_escape "$_w_ip")" "$(json_escape "$_w_mask")" "$(json_escape "$_w_gw")" \
        "$(json_escape "$_w_dns")" "$(json_escape "$_w_mac")" "$_w_off" "$( [ "$_w_peer" = "1" ] && echo true || echo false )"
    exit 0
fi

# --- POST actions ---
printf "Content-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\n\r\n"
BODY="$(cat)"
ACTION="$(get_param action)"

case "$ACTION" in
    revert)
        [ -x "$REV" ] && "$REV" 2>&1 || echo "[ERR] Revert helper not found."
        exit 0
        ;;

    save-ports)
        PORTS_RAW="$(get_param ports)"
        BR_LAN="$(find_br_lan || true)"
        _old_ifs="$IFS"; IFS=','
        for row in $PORTS_RAW; do
            IFS=':'
            set -- $row
            IFS=','
            _p="${1:-}" _role="${2:-lan}" _spd="${3:-auto}" _eee="${4:-off}" _up="${5:-1}"
            printf '%s' "$_p" | grep -Eq '^[a-zA-Z0-9._-]{1,16}$' || continue
            [ "$_p" = "wan" ] && _role="wan"
            if [ -n "$BR_LAN" ] && [ "$_role" != "wan" ]; then
                uci -q del_list "${BR_LAN}.ports=${_p}" || true
                uci -q del_list network.snakeoil_br_audio.ports="$_p" || true
                uci -q del_list network.snakeoil_bvlan_audio.ports="${_p}:u*" || true
                if [ "$_role" = "lan" ]; then
                    uci add_list "${BR_LAN}.ports=${_p}"
                elif [ "$_role" = "audio" ]; then
                    uci set network.snakeoil_br_audio='device'
                    uci set network.snakeoil_br_audio.name='br-audio'
                    uci set network.snakeoil_br_audio.type='bridge'
                    uci set network.snakeoil_br_audio.vlan_filtering='1'
                    uci add_list network.snakeoil_br_audio.ports="$_p"
                    uci set network.snakeoil_bvlan_audio='bridge-vlan'
                    uci set network.snakeoil_bvlan_audio.device='br-audio'
                    uci add_list network.snakeoil_bvlan_audio.ports="${_p}:u*"
                fi
            fi
            if command -v ethtool >/dev/null 2>&1 && [ -d "${ROOT}/sys/class/net/${_p}" ]; then
                [ "$_eee" = "off" ] && ethtool --set-eee "$_p" eee off >/dev/null 2>&1 || true
                [ "$_eee" = "on" ]  && ethtool --set-eee "$_p" eee on  >/dev/null 2>&1 || true
                [ "$_spd" = "100" ] && ethtool -s "$_p" speed 100 duplex full autoneg on >/dev/null 2>&1 || true
                [ "$_spd" = "10" ]  && ethtool -s "$_p" speed 10  duplex full autoneg on >/dev/null 2>&1 || true
                [ "$_spd" = "auto" ] && ethtool -s "$_p" autoneg on >/dev/null 2>&1 || true
            fi
            if command -v ip >/dev/null 2>&1 && [ "$_role" != "wan" ]; then
                [ "$_up" = "0" ] && ip link set "$_p" down >/dev/null 2>&1 || true
                [ "$_up" = "1" ] && ip link set "$_p" up   >/dev/null 2>&1 || true
            fi
            echo "[OK] Port ${_p}: role=${_role}, speed=${_spd}, eee=${_eee}, up=${_up}"
        done
        IFS="$_old_ifs"
        uci commit network 2>/dev/null || true
        reload_net_fw
        echo "[DONE] Port configuration saved."
        exit 0
        ;;

    save-vlans)
        VLANS_RAW="$(get_param vlans)"
        BR_LAN="$(find_br_lan || true)"
        [ -n "$BR_LAN" ] && uci set "${BR_LAN}.vlan_filtering='1'"
        _old_ifs="$IFS"; IFS=','
        for row in $VLANS_RAW; do
            IFS='|'
            set -- $row
            IFS=','
            _vid="${1:-}" _vname="${2:-}" _vsub="${3:-}" _vzone="${4:-isolated}" _vdhcp="${5:-1}" _vports="${6:-}"
            printf '%s' "$_vid" | grep -Eq '^[0-9]{1,4}$' || continue
            [ "$_vid" -ge 1 ] && [ "$_vid" -le 4094 ] || continue
            printf '%s' "$_vname" | grep -Eq '^[a-zA-Z0-9_]{1,16}$' || continue
            printf '%s' "$_vsub" | grep -Eq '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$' || continue

            _bsec="eazy_vlan_${_vid}"
            uci -q delete "network.${_bsec}" || true
            uci set "network.${_bsec}=bridge-vlan"
            uci set "network.${_bsec}.device=br-lan"
            uci set "network.${_bsec}.vlan=${_vid}"

            _ifs2="$IFS"; IFS=';'
            for pm in $_vports; do
                _pn="${pm%%=*}"
                _md="${pm#*=}"
                printf '%s' "$_pn" | grep -Eq '^[a-zA-Z0-9._-]{1,16}$' || continue
                case "$_md" in
                    'u*') uci add_list "network.${_bsec}.ports=${_pn}:u*" ;;
                    't')  uci add_list "network.${_bsec}.ports=${_pn}:t" ;;
                esac
            done
            IFS="$_ifs2"

            uci set "network.${_vname}=interface"
            uci set "network.${_vname}.device=br-lan.${_vid}"
            uci set "network.${_vname}.proto=static"
            uci set "network.${_vname}.ipaddr=${_vsub}.1"
            uci set "network.${_vname}.netmask=255.255.255.0"

            if [ "$_vdhcp" = "1" ]; then
                uci set "dhcp.${_vname}=dhcp"
                uci set "dhcp.${_vname}.interface=${_vname}"
                uci set "dhcp.${_vname}.start=100"
                uci set "dhcp.${_vname}.limit=100"
                uci set "dhcp.${_vname}.leasetime=24h"
            else
                uci set "dhcp.${_vname}=dhcp"
                uci set "dhcp.${_vname}.interface=${_vname}"
                uci set "dhcp.${_vname}.ignore=1"
            fi

            if [ "$_vname" != "lan" ]; then
                uci set "firewall.eazy_zone_${_vname}=zone"
                uci set "firewall.eazy_zone_${_vname}.name=${_vname}"
                uci -q delete "firewall.eazy_zone_${_vname}.network" || true
                uci add_list "firewall.eazy_zone_${_vname}.network=${_vname}"
                uci set "firewall.eazy_zone_${_vname}.input=ACCEPT"
                uci set "firewall.eazy_zone_${_vname}.output=ACCEPT"
                uci set "firewall.eazy_zone_${_vname}.forward=REJECT"
                uci set "firewall.eazy_fwd_${_vname}_wan=forwarding"
                uci set "firewall.eazy_fwd_${_vname}_wan.src=${_vname}"
                uci set "firewall.eazy_fwd_${_vname}_wan.dest=wan"
            fi
            echo "[OK] VLAN ${_vid} (${_vname}): ${_vsub}.1/24 zone=${_vzone} dhcp=${_vdhcp}"
        done
        IFS="$_old_ifs"
        uci commit network 2>/dev/null || true
        uci commit dhcp 2>/dev/null || true
        uci commit firewall 2>/dev/null || true
        reload_net_fw
        echo "[DONE] VLAN mappings saved."
        exit 0
        ;;

    save-wireless)
        RADIOS_RAW="$(get_param radios)"
        SSIDS_RAW="$(get_param ssids)"
        _old_ifs="$IFS"; IFS=','
        for row in $RADIOS_RAW; do
            IFS='|'
            set -- $row
            IFS=','
            _rid="${1:-}" _ch="${2:-auto}" _ht="${3:-HT20}" _tx="${4:-20}" _cc="${5:-TH}" _dis="${6:-0}"
            printf '%s' "$_rid" | grep -Eq '^[a-zA-Z0-9_]{1,16}$' || continue
            printf '%s' "$_ch"  | grep -Eq '^(auto|[0-9]{1,3})$' || _ch="auto"
            printf '%s' "$_ht"  | grep -Eq '^(HT20|HT40|VHT20|VHT40|VHT80|HE20|HE40|HE80|HE160)$' || _ht="HT20"
            printf '%s' "$_tx"  | grep -Eq '^[0-9]{1,2}$' || _tx="20"
            printf '%s' "$_cc"  | grep -Eq '^[A-Z0-9]{2}$' || _cc="TH"
            uci set "wireless.${_rid}.channel=${_ch}"
            uci set "wireless.${_rid}.htmode=${_ht}"
            uci set "wireless.${_rid}.txpower=${_tx}"
            uci set "wireless.${_rid}.country=${_cc}"
            uci set "wireless.${_rid}.disabled=${_dis}"
            echo "[OK] Radio ${_rid}: ch=${_ch}, width=${_ht}, tx=${_tx}dBm, country=${_cc}, disabled=${_dis}"
        done

        for row in $SSIDS_RAW; do
            IFS='|'
            set -- $row
            IFS=','
            _sid="${1:-}" _dev="${2:-radio0}" _ssid="${3:-OpenWrt}" _enc="${4:-psk2}" _key="${5:-}" _net="${6:-lan}" _dis="${7:-0}" _iso="${8:-0}" _m2u="${9:-1}" _hid="${10:-0}"
            printf '%s' "$_sid" | grep -Eq '^[a-zA-Z0-9_]{1,24}$' || continue
            printf '%s' "$_dev" | grep -Eq '^[a-zA-Z0-9_]{1,16}$' || continue
            printf '%s' "$_net" | grep -Eq '^[a-zA-Z0-9_]{1,16}$' || _net="lan"
            case "$_enc" in psk2|sae-mixed|sae|none) ;; *) _enc="psk2" ;; esac
            uci set "wireless.${_sid}=wifi-iface"
            uci set "wireless.${_sid}.device=${_dev}"
            uci set "wireless.${_sid}.mode=ap"
            uci set "wireless.${_sid}.ssid=${_ssid}"
            uci set "wireless.${_sid}.encryption=${_enc}"
            if [ "$_enc" != "none" ] && [ -n "$_key" ]; then
                uci set "wireless.${_sid}.key=${_key}"
            else
                uci -q delete "wireless.${_sid}.key" || true
            fi
            uci set "wireless.${_sid}.network=${_net}"
            uci set "wireless.${_sid}.disabled=${_dis}"
            uci set "wireless.${_sid}.isolate=${_iso}"
            uci set "wireless.${_sid}.multicast_to_unicast=${_m2u}"
            uci set "wireless.${_sid}.hidden=${_hid}"
            echo "[OK] SSID '${_ssid}' (${_sid} on ${_dev}): net=${_net}, enc=${_enc}, m2u=${_m2u}"
        done
        IFS="$_old_ifs"
        uci commit wireless 2>/dev/null || true
        [ -z "$ROOT" ] && command -v wifi >/dev/null 2>&1 && wifi reload >/dev/null 2>&1 || true
        echo "[DONE] Wireless configuration saved."
        exit 0
        ;;

    save-wan)
        _proto="$(get_param proto)"
        _dev="$(get_param device)"
        _vid="$(get_param vid)"
        _mtu="$(get_param mtu)"
        _user="$(get_param username)"
        _pass="$(get_param password)"
        _ip="$(get_param ipaddr)"
        _mask="$(get_param netmask)"
        _gw="$(get_param gateway)"
        _dns="$(get_param dns)"
        _mac="$(get_param macaddr)"
        _off="$(get_param offload)"
        _ipv6="$(get_param ipv6)"
        _peer="$(get_param peerdns)"
        _mfix="$(get_param mtufix)"
        _syn="$(get_param synflood)"

        case "$_proto" in dhcp|pppoe|static) ;; *) echo "[ERR] Invalid WAN protocol"; exit 0 ;; esac
        printf '%s' "$_dev" | grep -Eq '^[a-zA-Z0-9._-]{1,16}$' || _dev="wan"

        _target_dev="$_dev"
        if printf '%s' "$_vid" | grep -Eq '^[0-9]{1,4}$' && [ "$_vid" -ge 1 ] && [ "$_vid" -le 4094 ]; then
            _target_dev="${_dev}.${_vid}"
            uci set network.eazy_wan_vlan='device'
            uci set "network.eazy_wan_vlan.name=${_target_dev}"
            uci set network.eazy_wan_vlan.type='8021q'
            uci set "network.eazy_wan_vlan.ifname=${_dev}"
            uci set "network.eazy_wan_vlan.vid=${_vid}"
        else
            uci -q delete network.eazy_wan_vlan || true
        fi

        uci set network.wan='interface'
        uci set "network.wan.device=${_target_dev}"
        uci set "network.wan.proto=${_proto}"
        if printf '%s' "$_mtu" | grep -Eq '^[0-9]{3,4}$' && [ "$_mtu" -ge 576 ] && [ "$_mtu" -le 9000 ]; then
            uci set "network.wan.mtu=${_mtu}"
        fi
        if [ "$_proto" = "pppoe" ]; then
            uci set "network.wan.username=${_user}"
            [ -n "$_pass" ] && uci set "network.wan.password=${_pass}"
            uci -q delete network.wan.ipaddr || true
            uci -q delete network.wan.netmask || true
            uci -q delete network.wan.gateway || true
        elif [ "$_proto" = "static" ]; then
            printf '%s' "$_ip"   | grep -Eq '^[0-9.]{7,15}$' && uci set "network.wan.ipaddr=${_ip}"
            printf '%s' "$_mask" | grep -Eq '^[0-9.]{7,15}$' && uci set "network.wan.netmask=${_mask}"
            printf '%s' "$_gw"   | grep -Eq '^[0-9.]{7,15}$' && uci set "network.wan.gateway=${_gw}"
        else
            uci -q delete network.wan.username || true
            uci -q delete network.wan.password || true
            uci -q delete network.wan.ipaddr || true
            uci -q delete network.wan.netmask || true
            uci -q delete network.wan.gateway || true
        fi

        if [ -n "$_mac" ] && printf '%s' "$_mac" | grep -Eq '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$'; then
            uci set "network.wan.macaddr=${_mac}"
        else
            uci -q delete network.wan.macaddr || true
        fi

        uci set "network.wan.peerdns=${_peer:-0}"
        uci -q delete network.wan.dns || true
        if [ -n "$_dns" ]; then
            _old_ifs="$IFS"; IFS=','
            for _ns in $_dns; do
                printf '%s' "$_ns" | grep -Eq '^[0-9a-fA-F.:]{4,45}$' && uci add_list "network.wan.dns=${_ns}"
            done
            IFS="$_old_ifs"
        fi

        if [ "$_ipv6" = "0" ]; then
            uci -q set network.wan6.disabled='1' || true
        else
            uci -q delete network.wan6.disabled || true
        fi

        case "$_off" in
            sw)  uci set firewall.@defaults[0].flow_offloading='1'; uci set firewall.@defaults[0].flow_offloading_hw='0' ;;
            hw)  uci set firewall.@defaults[0].flow_offloading='1'; uci set firewall.@defaults[0].flow_offloading_hw='1' ;;
            off) uci set firewall.@defaults[0].flow_offloading='0'; uci set firewall.@defaults[0].flow_offloading_hw='0' ;;
        esac
        uci set "firewall.@defaults[0].synflood_protect=${_syn:-1}"
        # Apply mtu_fix on wan zone
        _wzone="$(uci show firewall 2>/dev/null | awk '/=zone$/ {s=$0;sub(/=.*$/,"",s);z[s]=1} /\.name='\''wan'\''$/ {s=$0;sub(/\.name=.*$/,"",s);if(z[s]){print s;exit}}')"
        [ -n "$_wzone" ] && uci set "${_wzone}.mtu_fix=${_mfix:-1}"

        uci commit network 2>/dev/null || true
        uci commit firewall 2>/dev/null || true
        reload_net_fw
        echo "[OK] WAN saved: proto=${_proto}, dev=${_target_dev}, mtu=${_mtu}, offload=${_off}, peerdns=${_peer}"
        exit 0
        ;;

    apply|dry-run) ;;
    *) echo "[ERR] Invalid action"; exit 0 ;;
esac

if [ ! -x "$CLI" ]; then
    echo "[ERR] ${CLI} not installed."
    exit 0
fi

PRESET="$(get_param preset)"
VLAN="$(get_param vlan)"
SUBNET="$(get_param subnet)"
PORT="$(get_param audio_port)"
DNS="$(get_param dns)"
A2L="$(get_param allow_audio_to_lan)"
LEDS="$(get_param leds)"
DSCP="$(get_param dscp)"
F100="$(get_param force_100m)"
NOUSB="$(get_param disable_usb)"
NOUNUSED="$(get_param disable_unused)"
NOWIFI="$(get_param disable_wifi)"

set --
[ "$ACTION" = "dry-run" ] && set -- "$@" --dry-run
case "$PRESET" in
    balanced|purist|extreme) set -- "$@" --preset "$PRESET" ;;
esac
case "$VLAN" in
    0) set -- "$@" --no-vlan ;;
    ''|*[!0-9]*) ;;
    *) [ "$VLAN" -ge 2 ] && [ "$VLAN" -le 4094 ] && set -- "$@" --vlan "$VLAN" ;;
esac
if printf '%s' "$SUBNET" | grep -Eq '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$'; then
    set -- "$@" --subnet "$SUBNET"
fi
if [ -n "$PORT" ] && printf '%s' "$PORT" | grep -Eq '^[a-zA-Z0-9._-]{1,24}$'; then
    set -- "$@" --audio-port "$PORT"
fi
if [ -n "$DNS" ] && printf '%s' "$DNS" | grep -Eq '^[0-9.,:a-fA-F]{4,64}$'; then
    set -- "$@" --dns "$DNS"
fi
[ "$A2L" = "1" ] && set -- "$@" --allow-audio-to-lan
[ "$LEDS" = "0" ] && set -- "$@" --keep-leds
[ "$DSCP" = "0" ] && set -- "$@" --purist-no-qos
[ "$F100" = "1" ] && set -- "$@" --force-100m
[ "$NOUSB" = "1" ] && set -- "$@" --disable-usb
[ "$NOUNUSED" = "1" ] && set -- "$@" --disable-unused-ports
[ "$NOWIFI" = "1" ] && set -- "$@" --no-wifi

"$CLI" "$@" 2>&1 || true
CGIEOF
    chmod +x "$CGI_FILE"

    # Use LuCI's existing menu permissions and verify root separately in CGI.
    cat <<'EOF' > "$LUCI_MENU"
{
  "admin/network/snakeoilwrt": {
    "title": "SnakeoilWRT",
    "order": 99,
    "action": {
      "type": "view",
      "path": "snakeoilwrt/main"
    },
    "depends": {
      "acl": [ "luci-mod-network-config" ]
    }
  },
  "admin/status/snakeoilwrt": {
    "title": "SnakeoilWRT",
    "order": 99,
    "action": {
      "type": "view",
      "path": "snakeoilwrt/main"
    },
    "depends": {
      "acl": [ "luci-mod-status-index" ]
    }
  }
}
EOF

    cat <<'EOF' > "${LUCI_VIEW_DIR}/main.js"
'use strict';
'require view';

return view.extend({
	render: function() {
		var status = L.env.requestpath[1] === 'status';
		return E('div', { 'style': 'margin:0;padding:0;' }, [
			E('iframe', {
				'src': '/snakeoil/index.html' + (status ? '?tab=status&statusOnly=1' : ''),
				'style': 'width:100%;height:1480px;border:none;border-radius:10px;background:#fcf8eb;',
				'title': 'SnakeoilWRT'
			})
		]);
	},
	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
EOF

    rm -f "${ROOT}"/tmp/luci-indexcache* 2>/dev/null || true
    ok "LuCI Web UI installed (Network -> SnakeoilWRT & http://<router-ip>/snakeoil/)"
}

# BEGIN EMBEDDED WEBUI
EMBEDDED_WEBUI_B64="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"
# END EMBEDDED WEBUI

# Save state metadata for --status
save_state_metadata() {
    if dry "Save SnakeoilWRT state metadata to ${META_FILE}"; then
        return 0
    fi
    mkdir -p "$STATE_DIR"
    cat <<EOF > "$META_FILE"
SNAKEOIL_VERSION="${VERSION}"
SNAKEOIL_PRESET="${PRESET}"
SNAKEOIL_APPLIED_AT="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo unknown)"
SNAKEOIL_TOPOLOGY="${TOPOLOGY}"
SNAKEOIL_VLAN="${AUDIO_VLAN}"
SNAKEOIL_SUBNET="${AUDIO_SUBNET}"
SNAKEOIL_AUDIO_PORT="${CHOSEN_AUDIO_PORT}"
SNAKEOIL_AUDIO_DEV="${AUDIO_IFACE_DEV}"
SNAKEOIL_FORCE_100M="${FORCE_100M}"
SNAKEOIL_DISABLE_LEDS="${DISABLE_LEDS}"
SNAKEOIL_DISABLE_USB="${DISABLE_USB}"
SNAKEOIL_DISABLE_UNUSED_PORTS="${DISABLE_UNUSED_PORTS}"
SNAKEOIL_DISABLE_WIFI="${DISABLE_WIFI}"
SNAKEOIL_ENABLE_DSCP="${ENABLE_DSCP}"
EOF
}

commit_and_reload() {
    step "9. Committing Configuration & Applying Live"
    if dry "uci commit && reload network/firewall/dnsmasq/system + run ${INIT_FILE}"; then
        return 0
    fi

    uci commit network 2>/dev/null || true
    uci commit firewall 2>/dev/null || true
    uci commit dhcp 2>/dev/null || true
    uci commit system 2>/dev/null || true
    [ -f "${ROOT}/etc/config/wireless" ] && uci commit wireless 2>/dev/null || true

    # Validate nftables snippet before firewall reload so we NEVER break fw4
    if [ -f "$NFT_FILE" ] && has_cmd fw4; then
        if ! fw4 check >/dev/null 2>&1; then
            warn "fw4 check flagged ${NFT_FILE} (kernel may lack pkttype/limit module); removing .nft drop-in safely."
            rm -f "$NFT_FILE"
        fi
    fi

    # Refresh LuCI menu cache if present
    rm -f "${ROOT}"/tmp/luci-indexcache* 2>/dev/null || true

    if [ "$SKIP_RELOAD" -eq 0 ] && [ -z "$ROOT" ]; then
        /etc/init.d/system reload 2>/dev/null || true
        /etc/init.d/dnsmasq restart 2>/dev/null || true
        /etc/init.d/firewall restart 2>/dev/null || true
        /etc/init.d/network restart 2>/dev/null || true
        "$INIT_FILE" start 2>/dev/null || true
    else
        if [ -n "$ROOT" ] && [ -x "$INIT_FILE" ]; then
            sh -c ". '${INIT_FILE}'; start" 2>/dev/null || true
        fi
    fi
    ok "All changes committed and activated."
}

# ------------------------------------------------------------------------------
# Audiophile Certification & Status Report
# ------------------------------------------------------------------------------
print_certification_report() {
    printf "\n"
    printf "%b\n" "${C_GRN}${C_BOLD}+--------------------------------------------------------------------+${C_RST}"
    printf "%b\n" "${C_GRN}${C_BOLD}|                  SNAKEOILWRT SUMMARY REPORT                        |${C_RST}"
    printf "%b\n" "${C_GRN}${C_BOLD}+--------------------------------------------------------------------+${C_RST}"
    printf "  Device        : %s (OpenWrt %s)\n" "$(get_openwrt_model)" "$(get_openwrt_version)"
    printf "  Preset        : %s (%s)\n" "$PRESET" "$( [ "$DRY_RUN" -eq 1 ] && echo 'DRY-RUN — no changes made' || echo 'ACTIVE' )"
    printf "  Topology      : %s\n" "$TOPOLOGY"
    if [ "$ENABLE_VLAN" -eq 1 ]; then
        printf "  Audio VLAN    : VLAN %s | Subnet %s.0/24 | Gateway %s.1\n" "$AUDIO_VLAN" "$AUDIO_SUBNET" "$AUDIO_SUBNET"
        printf "  Audio Port    : %s (device: %s)\n" "${CHOSEN_AUDIO_PORT:-tagged-802.1q}" "${AUDIO_IFACE_DEV:-n/a}"
    fi
    printf "  Broadcast/IGMP: IGMP Snooping ON | Storm Limit 30 pkt/s | 7-day DHCP\n"
    printf "  EEE / LEDs    : EEE OFF | LED Silence %s\n" "$( [ "$DISABLE_LEDS" -eq 1 ] && echo 'ON' || echo 'OFF (--keep-leds)' )"
    printf "  Extras        : 100Mbps=%s | USB-Off=%s | Unused-Ports-Off=%s | WiFi-Off=%s\n" \
        "$( [ "$FORCE_100M" -eq 1 ] && echo ON || echo OFF )" \
        "$( [ "$DISABLE_USB" -eq 1 ] && echo ON || echo OFF )" \
        "$( [ "$DISABLE_UNUSED_PORTS" -eq 1 ] && echo ON || echo OFF )" \
        "$( [ "$DISABLE_WIFI" -eq 1 ] && echo ON || echo OFF )"
    [ "$INSTALL_WEBUI" -eq 1 ] && printf "  LuCI Web UI   : Network -> SnakeoilWRT (http://<router-ip>/snakeoil/)\n"
    printf "%b\n" "${C_GRN}${C_BOLD}+--------------------------------------------------------------------+${C_RST}"
    printf "%b\n" "${C_DIM}  Note: TCP/IP and TLS verify every byte, and asynchronous DACs re-clock${C_RST}"
    printf "%b\n" "${C_DIM}  locally. Audio bits are unchanged; VLAN/IGMP/fq_codel improve network hygiene.${C_RST}"
    if [ "$DRY_RUN" -eq 0 ]; then
        printf "%b\n" "  Revert anytime: ${C_BOLD}snakeoilwrt-revert${C_RST}"
    fi
    printf "\n"
}

do_status() {
    banner
    if [ ! -f "$META_FILE" ]; then
        warn "SnakeoilWRT is NOT currently installed on this router."
        exit 0
    fi
    # shellcheck disable=SC1090
    . "$META_FILE"
    printf "  Installed Version : %s\n" "${SNAKEOIL_VERSION:-unknown}"
    printf "  Active Preset     : %s\n" "${SNAKEOIL_PRESET:-unknown}"
    printf "  Applied At        : %s\n" "${SNAKEOIL_APPLIED_AT:-unknown}"
    printf "  Topology          : %s\n" "${SNAKEOIL_TOPOLOGY:-unknown}"
    printf "  Audio VLAN        : VLAN %s (%s.0/24)\n" "${SNAKEOIL_VLAN:-n/a}" "${SNAKEOIL_SUBNET:-n/a}"
    printf "  Audio Port / Dev  : %s / %s\n" "${SNAKEOIL_AUDIO_PORT:-tagged}" "${SNAKEOIL_AUDIO_DEV:-n/a}"
    printf "  100Mbps Lock      : %s\n" "${SNAKEOIL_FORCE_100M:-0}"
    printf "  LED Silence Mode  : %s\n" "${SNAKEOIL_DISABLE_LEDS:-0}"
    printf "  USB Silence Mode  : %s\n" "${SNAKEOIL_DISABLE_USB:-0}"
    printf "  Unused Ports Off  : %s\n" "${SNAKEOIL_DISABLE_UNUSED_PORTS:-0}"
    printf "  Wi-Fi Disabled    : %s\n" "${SNAKEOIL_DISABLE_WIFI:-0}"
    printf "  DSCP CS4 Marking  : %s\n" "${SNAKEOIL_ENABLE_DSCP:-0}"
    printf "  Backup Directory  : %s\n" "$BACKUP_DIR"
    printf "  Revert Command    : %s\n" "$REVERT_BIN"
}

# ------------------------------------------------------------------------------
# Main
# ------------------------------------------------------------------------------
main() {
    parse_args "$@"
    check_openwrt

    case "$ACTION" in
        status) do_status; exit 0 ;;
        revert) do_revert; exit 0 ;;
        apply) ;;
    esac

    banner
    info "Detected device : $(get_openwrt_model) (OpenWrt $(get_openwrt_version))"
    info "Selected preset : ${PRESET}$( [ "$DRY_RUN" -eq 1 ] && echo ' [DRY-RUN]' || true )"

    detect_ssh_port
    detect_topology
    info "Switch topology : ${TOPOLOGY}"

    create_backup
    maybe_install_tools
    configure_audio_vlan
    configure_broadcast_control
    configure_leds
    configure_sysctl
    configure_dns_and_daemons
    configure_wifi_silence
    install_boot_tuner
    install_webui
    install_revert_helper
    save_state_metadata
    commit_and_reload
    print_certification_report
}

main "$@"
