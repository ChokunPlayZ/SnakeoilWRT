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
