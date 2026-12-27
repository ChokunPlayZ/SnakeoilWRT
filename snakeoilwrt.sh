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

    mkdir -p "$WEBUI_DIR" "$(dirname "$CGI_FILE")" "$(dirname "$LUCI_MENU")" "$(dirname "$LUCI_ACL")" "$LUCI_VIEW_DIR"

    # Prefer local webui/index.html when run from repo; else unpack embedded gzip+base64 payload
    _script_dir=""
    if [ -r "$0" ]; then
        _script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd || true)"
    fi
    if [ -n "$_script_dir" ] && [ -f "${_script_dir}/webui/index.html" ]; then
        cp "${_script_dir}/webui/index.html" "${WEBUI_DIR}/index.html"
    elif [ -n "${EMBEDDED_WEBUI_B64:-}" ]; then
        printf '%s' "$EMBEDDED_WEBUI_B64" | (
            command -v base64 >/dev/null 2>&1 && base64 -d || \
            LC_ALL=C awk 'BEGIN{b="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";for(i=0;i<64;i++)m[substr(b,i+1,1)]=i}{gsub(/[^A-Za-z0-9+\/=]/,"");for(i=1;i<=length($0);i+=4){c1=m[substr($0,i,1)];c2=m[substr($0,i+1,1)];s3=substr($0,i+2,1);s4=substr($0,i+3,1);printf "%c",c1*4+int(c2/16);if(s3!="="){c3=m[s3];printf "%c",(c2%16)*16+int(c3/4)}if(s4!="="){c4=m[s4];printf "%c",(c3%4)*64+c4}}}'
        ) | gzip -d > "${WEBUI_DIR}/index.html"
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

    # Register LuCI menu entry under Network -> SnakeoilWRT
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
      "acl": [ "luci-app-snakeoilwrt" ]
    }
  }
}
EOF

    cat <<'EOF' > "$LUCI_ACL"
{
  "luci-app-snakeoilwrt": {
    "description": "Grant access to SnakeoilWRT LuCI view",
    "read": { "uci": [ "network", "firewall", "dhcp", "system", "wireless" ] },
    "write": { "uci": [ "network", "firewall", "dhcp", "system", "wireless" ] }
  }
}
EOF

    cat <<'EOF' > "${LUCI_VIEW_DIR}/main.js"
'use strict';
'require view';

return view.extend({
	render: function() {
		return E('div', { 'style': 'margin:0;padding:0;' }, [
			E('iframe', {
				'src': '/snakeoil/index.html',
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
