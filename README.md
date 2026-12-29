# SnakeoilWRT

> **Free, reversible one-liner and LuCI Web UI that applies common "audiophile network optimizations" on any OpenWrt router.**

---

## Why Does This Exist?

Across audiophile communities, rebadged off-the-shelf routers and paid "network tuning" packages sell basic Linux/OpenWrt networking tweaks for **10x–100x** the hardware cost — promising a "blacker background," "wider soundstage," and "reduced digital noise."

In reality, **TCP/IP is checksummed, TLS is authenticated, IEEE 802.3 Ethernet already includes 1.5 kV isolation magnetics, and asynchronous DACs buffer and re-clock locally** — none of these software tweaks alter your audio bits.

Still:
1. Nobody should pay thousands for 40 lines of `uci`, `sysctl`, and `ethtool`.
2. Several of these tweaks are genuinely nice home-network hygiene (isolated VLAN, IGMP snooping, `fq_codel` bufferbloat control, larger DNS cache, and dark status LEDs in a listening room).

**SnakeoilWRT** gives you the entire checklist for **฿0**, protects you from SSH lockout, and reverts cleanly with one command.

> See [RESEARCH.md](./RESEARCH.md) for the full claim-by-claim breakdown of "audiophile benefits" vs. actual OSI Layer 1–4 behavior.

---

## Quick Start (One-Liners)

Run over SSH on any OpenWrt router (19.07 through 24.10+ / 25.x — DSA, legacy `swconfig`, or single-port routers).

### 1. Hosted One-Liner (uses stock OpenWrt `wget` / `uclient-fetch`)

**Balanced Mode (safe default on any router + installs the LuCI Crayon Web UI):**
```sh
wget -qO /usr/bin/snakeoilwrt https://raw.githubusercontent.com/ChokunPlayZ/SnakeoilWRT/main/snakeoilwrt.sh && chmod +x /usr/bin/snakeoilwrt && /usr/bin/snakeoilwrt
```

**Purist Mode (full boutique "dedicated audio router" software profile):**
*(Adds 100 Mbps Fixed Link, USB Port Disabled, Unused LAN Ports Disabled, Zero-QoS bypass)*
```sh
wget -qO /usr/bin/snakeoilwrt https://raw.githubusercontent.com/ChokunPlayZ/SnakeoilWRT/main/snakeoilwrt.sh && chmod +x /usr/bin/snakeoilwrt && /usr/bin/snakeoilwrt --preset purist
```

**Dry-Run Preview (changes nothing):**
```sh
wget -qO- https://raw.githubusercontent.com/ChokunPlayZ/SnakeoilWRT/main/snakeoilwrt.sh | sh -s -- --dry-run
```

### LuCI EazyUI (EN / ไทย)

Sign in to **LuCI → Network → SnakeoilWRT** as root to use the router controls. The standalone page at `http://<router-ip>/snakeoil/index.html` links to LuCI. All fonts are embedded for offline use.

- **1. Audio Tuning:** Presets (`Balanced`, `Purist`, `Extreme`), granular toggles, DNS/DHCP/inter-VLAN options, one-click Apply / Dry-Run / Revert
- **2. Port Manager:** Per-RJ45 port role (`LAN`, `Audio VLAN`, `Disabled`), link speed (`Auto / 100M / 10M`), EEE toggle, admin up/down
- **3. VLAN Mappings:** Interactive 802.1Q / `bridge-vlan` port tagging matrix (`—`, `U*`, `T`), custom subnets, DHCP pools, and firewall zones
- **4. Wireless Manager:** Per-radio channel, width (`HT20..HE160`), TX power, country code, and multi-SSID editor (security, VLAN mapping, client isolation, multicast-to-unicast, hidden SSID)
- **5. WAN Manager:** DHCP, PPPoE (Bridge Mode), Static IP, ISP VLAN ID, MTU, MAC clone, DNS, IPv6, TCP MSS clamping, and Software/Hardware Flow Offloading
- **Status:** Router uptime, firmware, load, memory, storage, known clients, and IPv4/IPv6 DHCP leases. Also available under **LuCI → Status → SnakeoilWRT**.
- Full **English / Thai (`EN / ไทย`)** toggle; skip Web UI installation anytime with `--no-webui`

---

## Screenshots

### Audio Tuning (English & ไทย)

| English | ภาษาไทย |
|---|---|
| ![SnakeoilWRT EazyUI — Audio Tuning (EN)](./docs/screenshots/eazyui-audio-en.png) | ![SnakeoilWRT EazyUI — Audio Tuning (TH)](./docs/screenshots/eazyui-audio-th.png) |

### Router Management Tabs

| Port Manager | VLAN Mappings |
|---|---|
| ![SnakeoilWRT EazyUI — Port Manager](./docs/screenshots/eazyui-ports.png) | ![SnakeoilWRT EazyUI — VLAN Mappings](./docs/screenshots/eazyui-vlans.png) |

| Wireless Manager | WAN Manager |
|---|---|
| ![SnakeoilWRT EazyUI — Wireless Manager](./docs/screenshots/eazyui-wireless.png) | ![SnakeoilWRT EazyUI — WAN Manager](./docs/screenshots/eazyui-wan.png) |

### 2. Offline Zero-Dependency Copy-Paste One-Liner

Works even **without internet access** and **without BusyBox `base64`** installed on the router:
- `dist/oneliner.txt` — Balanced preset
- `dist/oneliner-purist.txt` — Purist preset

Rebuild after any edits:
```sh
./tools/build-oneliner.sh
```

### 3. Undo Everything Instantly

SnakeoilWRT snapshots your original `/etc/config/{network,firewall,dhcp,system,wireless}` before modifying anything and installs a standalone revert tool:
```sh
snakeoilwrt-revert
```

---

## Included Tweaks & Their Claimed "Benefits"

| Optimization | Claimed "Audiophile Benefit" | Real Engineering Effect | `balanced` (default) | `purist` | `extreme` |
|---|---|---|:---:|:---:|:---:|
| **Dedicated Audio VLAN 88** (`192.168.88.0/24`) | "Blacker background" by isolating audio from household/IoT traffic | Clean Layer 2 broadcast domain separation | Yes | Yes | Yes |
| **IGMP Snooping + Multicast Querier + Wi-Fi M2U** | Stops "digital junk" from hitting the streamer | Prevents switch & Wi-Fi multicast flooding | Yes | Yes | Yes |
| **Broadcast/Multicast Storm Control** (30 pkt/s cap + drop NetBIOS/SSDP) | Lowers "network noise floor" | Throttles misbehaving broadcast floods | Yes | Yes | Yes |
| **7-Day DHCP Lease (`168h`) & Extended ARP Cache** | Eliminates periodic renewal chatter | Fewer routine ARP/DHCP broadcasts | Yes | Yes | Yes |
| **Disable EEE** (Energy Efficient Ethernet / 802.3az) | Stops PHY sleep/wake voltage jitter | Can fix real link-flap bugs on finicky PHYs | Yes | Yes | Yes |
| **LED Silence Mode** (UCI + `/sys/class/leds`) | Removes PCB ground-plane switching noise | Pitch-dark router for a dim listening room | Yes | Yes | Yes |
| **Kernel `sysctl` (`fq_codel`, `bbr`, RAM-safe buffers)** | "Deterministic packet pacing" | Legitimately reduces bufferbloat under load | Yes | Yes | Yes |
| **CPU `performance` Governor** | Eliminates DVFS power-rail ripple | Slightly steadier forwarding latency | Yes | Yes | Yes |
| **DNS Cache Boost (2048) + Quiet Logs + No UPnP** | Faster streaming handshakes & fewer CPU interrupts | Faster local DNS lookups & cleaner logs | Yes | Yes | Yes |
| **DSCP CS4 Marking** *(or Zero-QoS bypass)* | Prioritizes audio packets *(or avoids CPU inspection)* | Helps under WAN saturation *(or bypassed)* | DSCP ON | Zero-QoS | Zero-QoS |
| **100 Mbps Fixed Link Profile** | 2-pair MLT-3 supposedly emits less EMI than Gigabit | Caps Audio port at 100 Mbps Full Duplex | Opt-in | **Yes** | **Yes** |
| **USB Port Silence Mode** | Removes internal USB controller noise | De-authorizes USB host ports (protects extroot) | Opt-in | **Yes** | **Yes** |
| **Unused LAN Port Shutdown** | Eliminates internal port crosstalk | Brings unplugged spare LAN ports `down` | Opt-in | **Yes** | **Yes** |
| **Zero-RF Mode (Wi-Fi Off)** | Removes 2.4/5/6 GHz RF from listening room | Disables Wi-Fi radios (protects Wi-Fi SSH) | Opt-in | Opt-in | **Yes** |

---

## Safety Mechanisms

- **SSH Port Protection:** Detects your active SSH port (`$SSH_CONNECTION` + ARP/neighbor + `bridge fdb`) and never steals it — and refuses to disable Wi-Fi if your SSH session is over Wi-Fi unless `--yes` is passed.
- **Non-Invasive DSA Isolation:** Moves only the spare Audio port into an isolated `br-audio` bridge (`VLAN 88`), leaving `br-lan`, Wi-Fi APs, and your management subnet untouched. Also supports already VLAN-filtered DSA bridges, legacy `swconfig`, and single-port routers (tagged 802.1Q VLAN).
- **USB Extroot Protection:** Checks `/proc/mounts` before touching USB controllers so routers running from USB storage never lose their root filesystem.
- **`fw4 check` Validation:** Validates the nftables drop-in before reloading the firewall and removes it safely if a minimal kernel lacks required modules.
- **RAM-Aware `sysctl`:** Scales socket buffers to available `/proc/meminfo` (safe even on 64 MB RAM routers).
- **Idempotent & Reversible:** Re-running never duplicates UCI sections, original backups are preserved intact, and `snakeoilwrt-revert` restores everything cleanly.

---

## CLI Options

```text
--apply                  Apply optimizations (default)
--dry-run                Preview every action without modifying anything
--status                 Show current SnakeoilWRT state and active tweaks
--revert                 Restore original pre-SnakeoilWRT config cleanly
--preset <name>          balanced | purist | extreme
--vlan <2-4094>          Audio VLAN ID (default: 88)
--subnet <A.B.C>         Audio /24 subnet prefix (default: 192.168.88)
--audio-port <port>      Explicit LAN port for Audio VLAN (e.g. lan4)
--no-vlan                Skip VLAN creation (apply all other tweaks)
--force-100m             Lock Audio port to 100Mbps Full Duplex
--disable-usb            Disable USB host controllers (protects USB extroot)
--disable-unused-ports   Shut down unplugged spare LAN ports
--no-wifi                Disable all Wi-Fi radios
--keep-leds              Keep router LEDs on
--purist-no-qos          Skip DSCP CS4 marking
--allow-audio-to-lan     Allow Audio VLAN -> Main LAN (e.g. NAS on LAN)
--dns <ip1[,ip2]>        Set custom upstream DNS (e.g. 1.1.1.1,9.9.9.9)
--install-tools          Attempt opkg/apk install of ethtool if missing
--no-webui               Skip installing the LuCI Crayon Web UI
-y, --yes                Non-interactive override for risky flags
```

---

## สรุปสั้นๆ ภาษาไทย

ช่วงนี้ในวงการเครื่องเสียงมีการพูดถึงการ **"จูนเราเตอร์ / แยก VLAN เครื่องเสียง / ลด Broadcast"** ไปจนถึงเราเตอร์แต่งราคาแพงที่นำเราเตอร์ทั่วไปมาปรับซอฟต์แวร์ (แยกวง Audio LAN, ล็อกพอร์ต 100Mbps, ปิดพอร์ตที่ไม่ได้ใช้, ปิด USB, ปิดไฟ LED, จูน Kernel)

ความจริงทางวิศวกรรมคือการสตรีมเพลงผ่าน TCP/IP มี Checksum + TLS และ DAC/Streamer มี Buffer และ Clock แยกในตัวอยู่แล้ว **แพ็กเก็ตบิตเพลงไม่เคยเพี้ยนเพราะเราเตอร์** — แต่ถ้าอยากได้ฟีเจอร์แยกวง VLAN, เปิด IGMP Snooping, ลด Broadcast, ปิด EEE, ปิดไฟ LED, ล็อก 100Mbps, ปิด USB ก็สามารถรัน **SnakeoilWRT** บนเราเตอร์ OpenWrt ตัวไหนก็ได้ **ฟรี 0 บาท** และยกเลิกกลับคืนค่าเดิมได้ทุกเมื่อด้วยคำสั่ง `snakeoilwrt-revert`

---

## Development & Testing

```sh
./tools/build-oneliner.sh
./tests/test_snakeoilwrt.sh
```
