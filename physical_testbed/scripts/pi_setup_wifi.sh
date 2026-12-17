#!/usr/bin/env bash
set -euo pipefail

HOST="$(hostname -s)"
SSID="SP2015A-WiFi-Testbed"
PSK="FEC_DEMO"
CON_NAME="SP2015A-WiFi-Testbed"
IFACE="wlan0"
COUNTRY="GB"
WIFI_IP=""
DRY_RUN=0
MODE="setup"

usage() {
    cat <<'EOF'
Usage: pi_setup_wifi.sh [options]

Configure Raspberry Pi 5 GHz Wi-Fi STA interface for the SDN/AL-FEC Testbed.
When run with no arguments on host p<N>, defaults to IP 10.0.0.(N+40)/24.

Options:
  --ssid <ssid>         Target SSID (default: SP2015A-WiFi-Testbed)
  --psk <password>      WPA2-PSK passphrase (default: FEC_DEMO)
  --ip <cidr>           Static IPv4 CIDR (default: auto 10.0.0.(N+40)/24 for p<N>)
  --iface <name>        Wireless interface (default: wlan0)
  --country <CC>        Regulatory country code (default: GB)
  --status              Print current wlan link, IP, multicast route, and iwconfig
  --disconnect          Bring down the configured NetworkManager Wi-Fi connection
  --dry-run             Print planned privileged commands without executing
  -h, --help            Show this help message and exit
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --ssid)
            SSID="${2:-}"
            CON_NAME="${SSID}"
            shift 2
            ;;
        --psk)
            PSK="${2:-}"
            shift 2
            ;;
        --ip)
            WIFI_IP="${2:-}"
            shift 2
            ;;
        --iface)
            IFACE="${2:-}"
            shift 2
            ;;
        --country)
            COUNTRY="${2:-}"
            shift 2
            ;;
        --status)
            MODE="status"
            shift
            ;;
        --disconnect)
            MODE="disconnect"
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        *)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

SUDO=()
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    SUDO=(sudo -n)
fi

run_priv() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[DRY-RUN]'
        if [[ ${#SUDO[@]} -gt 0 ]]; then
            printf ' %q' "${SUDO[@]}"
        fi
        printf ' %q' "$@"
        printf '\n'
    else
        "${SUDO[@]}" "$@"
    fi
}

write_priv_file() {
    local dest="$1"
    local mode="$2"
    local content="$3"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        echo "[DRY-RUN] write ${dest} (mode=${mode}):"
        while IFS= read -r line; do
            echo "  ${line}"
        done <<< "${content}"
    else
        printf '%s\n' "${content}" | "${SUDO[@]}" tee "${dest}" >/dev/null
        "${SUDO[@]}" chown root:root "${dest}"
        "${SUDO[@]}" chmod "${mode}" "${dest}"
    fi
}

if [[ "${MODE}" == "status" ]]; then
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[DRY-RUN] ip -brief addr show dev %q\n' "${IFACE}"
        printf '[DRY-RUN] ip route show 224.0.0.0/4\n'
        printf '[DRY-RUN] /sbin/iwconfig %q\n' "${IFACE}"
        exit 0
    fi
    ip -brief addr show dev "${IFACE}" || true
    ip route show 224.0.0.0/4 || true
    if [[ -x /sbin/iwconfig ]]; then
        /sbin/iwconfig "${IFACE}" || true
    elif command -v iwconfig >/dev/null 2>&1; then
        iwconfig "${IFACE}" || true
    fi
    exit 0
fi

if [[ "${MODE}" == "disconnect" ]]; then
    run_priv nmcli connection down "${CON_NAME}" || true
    exit 0
fi

if [[ -z "${WIFI_IP}" ]]; then
    if [[ "${HOST}" =~ ^p([0-9]+)$ ]]; then
        pi_num=$((10#${BASH_REMATCH[1]}))
        WIFI_IP="10.0.0.$((pi_num + 40))/24"
    else
        echo "ERROR: Hostname '${HOST}' does not match p<N>; please specify --ip <cidr>" >&2
        exit 2
    fi
fi

# 1. Country, rfkill, and radio enable
run_priv raspi-config nonint do_wifi_country "${COUNTRY}"
run_priv /usr/sbin/rfkill unblock wifi
run_priv nmcli radio wifi on

# 2. Replace legacy/existing NetworkManager profiles cleanly
if [[ "${DRY_RUN}" -eq 1 ]]; then
    run_priv nmcli connection delete "Bx-WiFi"
    if [[ "${CON_NAME}" != "Bx-WiFi" ]]; then
        run_priv nmcli connection delete "${CON_NAME}"
    fi
else
    "${SUDO[@]}" nmcli connection delete "Bx-WiFi" >/dev/null 2>&1 || true
    if [[ "${CON_NAME}" != "Bx-WiFi" ]]; then
        "${SUDO[@]}" nmcli connection delete "${CON_NAME}" >/dev/null 2>&1 || true
    fi
fi

run_priv nmcli connection add \
    type wifi \
    ifname "${IFACE}" \
    con-name "${CON_NAME}" \
    ssid "${SSID}" \
    wifi.band a \
    wifi.powersave 2 \
    connection.autoconnect yes \
    wifi-sec.key-mgmt wpa-psk \
    wifi-sec.proto rsn \
    wifi-sec.pairwise ccmp \
    wifi-sec.group ccmp \
    wifi-sec.psk "${PSK}" \
    ipv4.method manual \
    ipv4.addresses "${WIFI_IP}" \
    ipv4.never-default yes

# 3. Multicast IGMPv2 + rp_filter=0 sysctl persistence
SYSCTL_CONTENT="net.ipv4.conf.all.rp_filter=0
net.ipv4.conf.default.rp_filter=0
net.ipv4.conf.${IFACE}.rp_filter=0
net.ipv4.conf.${IFACE}.force_igmp_version=2"
write_priv_file "/etc/sysctl.d/99-sdn-fec-multicast.conf" "644" "${SYSCTL_CONTENT}"
if [[ "${DRY_RUN}" -eq 1 ]]; then
    run_priv sysctl -p /etc/sysctl.d/99-sdn-fec-multicast.conf
else
    "${SUDO[@]}" sysctl -p /etc/sysctl.d/99-sdn-fec-multicast.conf >/dev/null
fi

# 4. NetworkManager dispatcher hook for 224.0.0.0/4 route & power_save off
DISPATCH_CONTENT="#!/usr/bin/env bash
if [[ \"\${1:-}\" == \"${IFACE}\" && \"\${2:-}\" == \"up\" ]]; then
    ip route replace 224.0.0.0/4 dev \"${IFACE}\" || true
    /sbin/iwconfig \"${IFACE}\" power off 2>/dev/null || true
fi"
write_priv_file "/etc/NetworkManager/dispatcher.d/99-sdn-fec-wlan0" "755" "${DISPATCH_CONTENT}"

# 5. Scan, associate (with single cold-cache retry), disable power mgmt, add mcast route
if [[ "${DRY_RUN}" -eq 1 ]]; then
    run_priv nmcli dev wifi rescan
    run_priv nmcli connection up "${CON_NAME}"
    run_priv /sbin/iwconfig "${IFACE}" power off
    run_priv ip route replace 224.0.0.0/4 dev "${IFACE}"
    echo "${HOST} | ${WIFI_IP} | ESSID:\"${SSID}\" Power Management:off [DRY-RUN]"
    exit 0
fi

"${SUDO[@]}" nmcli dev wifi rescan >/dev/null 2>&1 || true
if ! "${SUDO[@]}" nmcli connection up "${CON_NAME}"; then
    sleep 2
    "${SUDO[@]}" nmcli dev wifi rescan >/dev/null 2>&1 || true
    sleep 2
    "${SUDO[@]}" nmcli connection up "${CON_NAME}"
fi
"${SUDO[@]}" /sbin/iwconfig "${IFACE}" power off || true
"${SUDO[@]}" ip route replace 224.0.0.0/4 dev "${IFACE}"

# 6. Concise 1-line summary
iw_raw="$(/sbin/iwconfig "${IFACE}" 2>/dev/null || iwconfig "${IFACE}" 2>/dev/null || true)"
iw_summary="$(
    printf '%s\n' "${iw_raw}" | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g' \
        | grep -oE 'ESSID:"[^"]+"|Frequency:[0-9.]+ GHz|Signal level=[^ ]+ dBm|Bit Rate[:=][0-9.]+ Mb/s|Power Management:(on|off)' \
        | paste -sd ' ' - || true
)"
echo "${HOST} | ${WIFI_IP} | ${iw_summary}"
