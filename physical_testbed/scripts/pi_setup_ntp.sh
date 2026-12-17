#!/usr/bin/env bash
set -euo pipefail

SERVER_IP=""
MODE=""
DRY_RUN=0

usage() {
    cat <<'EOF'
Usage: pi_setup_ntp.sh [--server <IPv4> | --status | --reset-default] [--dry-run]

Configure Raspberry Pi clock synchronization (chrony or systemd-timesyncd) against the local SDN testbed NTP server.

Options:
  --server <IPv4>    Configure local NTP server IPv4 and force immediate initial sync
  --status           Print active NTP client status (chronyc tracking or timedatectl timesync-status)
  --reset-default    Remove 99-sdn-fec-ntp.conf overrides and restart active NTP daemon
  --dry-run          Print planned commands and config files without executing
  -h, --help         Show this help message and exit
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --server)
            SERVER_IP="${2:-}"
            MODE="server"
            shift 2
            ;;
        --status)
            MODE="status"
            shift
            ;;
        --reset-default)
            MODE="reset"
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

if [[ -z "${MODE}" ]]; then
    echo "ERROR: Specify --server <IPv4>, --status, or --reset-default" >&2
    usage >&2
    exit 2
fi

if [[ "${MODE}" == "server" && -z "${SERVER_IP}" ]]; then
    echo "ERROR: --server requires a non-empty IPv4 address" >&2
    exit 2
fi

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
        echo "[DRY-RUN] if systemctl is-active --quiet chrony; then chronyc -n tracking; else timedatectl timesync-status; fi"
        exit 0
    fi
    if systemctl is-active --quiet chrony 2>/dev/null; then
        chronyc -n tracking
    else
        timedatectl timesync-status 2>/dev/null || timedatectl status
    fi
    exit 0
fi

if [[ "${MODE}" == "reset" ]]; then
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        run_priv rm -f /etc/systemd/timesyncd.conf.d/99-sdn-fec-ntp.conf /etc/chrony/conf.d/99-sdn-fec-ntp.conf
        echo "[DRY-RUN] restore /etc/chrony/chrony.conf.orig if present and restart active NTP service"
        exit 0
    fi
    if [[ -f /etc/chrony/chrony.conf.orig ]]; then
        "${SUDO[@]}" mv -f /etc/chrony/chrony.conf.orig /etc/chrony/chrony.conf
    fi
    "${SUDO[@]}" rm -f /etc/systemd/timesyncd.conf.d/99-sdn-fec-ntp.conf /etc/chrony/conf.d/99-sdn-fec-ntp.conf
    if systemctl is-active --quiet chrony 2>/dev/null; then
        "${SUDO[@]}" systemctl restart chrony
        chronyc -n tracking || true
    elif systemctl list-unit-files systemd-timesyncd.service >/dev/null 2>&1; then
        "${SUDO[@]}" systemctl restart systemd-timesyncd
        timedatectl timesync-status 2>/dev/null || timedatectl status
    fi
    exit 0
fi

# MODE == "server"
TIMESYNCD_CONF="[Time]
NTP=${SERVER_IP}
FallbackNTP=0.debian.pool.ntp.org 1.debian.pool.ntp.org
PollIntervalMinSec=16
PollIntervalMaxSec=16
RootDistanceMaxSec=5"

CHRONY_CONF="driftfile /var/lib/chrony/chrony.drift
keyfile /etc/chrony/chrony.keys
leapsectz right/UTC
logdir /var/log/chrony
maxupdateskew 100.0
rtcsync
makestep 0.001 3
server ${SERVER_IP} iburst prefer minpoll 2 maxpoll 4"

if [[ "${DRY_RUN}" -eq 1 ]]; then
    write_priv_file "/etc/systemd/timesyncd.conf.d/99-sdn-fec-ntp.conf" "644" "${TIMESYNCD_CONF}"
    run_priv timedatectl set-ntp true
    run_priv systemctl restart systemd-timesyncd
    echo "[DRY-RUN] (or if chronyd installed) write /etc/chrony/chrony.conf: server ${SERVER_IP} iburst prefer minpoll 2 maxpoll 4"
    exit 0
fi

if command -v chronyd >/dev/null 2>&1 || [[ -x /usr/sbin/chronyd ]] || command -v chronyc >/dev/null 2>&1; then
    "${SUDO[@]}" systemctl disable --now systemd-timesyncd >/dev/null 2>&1 || true
    if [[ -f /etc/chrony/chrony.conf && ! -f /etc/chrony/chrony.conf.orig ]]; then
        "${SUDO[@]}" cp -a /etc/chrony/chrony.conf /etc/chrony/chrony.conf.orig
    fi
    "${SUDO[@]}" rm -f /etc/chrony/conf.d/99-sdn-fec-ntp.conf
    "${SUDO[@]}" mkdir -p /etc/chrony
    write_priv_file "/etc/chrony/chrony.conf" "644" "${CHRONY_CONF}"
    "${SUDO[@]}" systemctl enable --now chrony >/dev/null 2>&1 || true
    "${SUDO[@]}" systemctl restart chrony

    synced=0
    for _ in $(seq 1 32); do
        trk="$(chronyc -n tracking 2>/dev/null || true)"
        if echo "${trk}" | grep -Eq "Leap status[[:space:]]*:[[:space:]]*Normal" \
            && echo "${trk}" | grep -Fq "(${SERVER_IP})"; then
            synced=1
            break
        fi
        sleep 0.25
    done
    "${SUDO[@]}" chronyc makestep >/dev/null 2>&1 || true
    sleep 0.2
    chronyc -n tracking || true
    if [[ "${synced}" -ne 1 ]]; then
        echo "ERROR: chronyd did not synchronize to ${SERVER_IP} within 8s" >&2
        exit 1
    fi
else
    "${SUDO[@]}" systemctl stop systemd-timesyncd >/dev/null 2>&1 || true
    "${SUDO[@]}" python3 - "${SERVER_IP}" <<'PY'
import socket, struct, sys, time
server = sys.argv[1]
NTP_EPOCH = 2208988800
best = None
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.settimeout(1.0)
try:
    for _ in range(5):
        t1 = time.clock_gettime(time.CLOCK_REALTIME)
        sock.sendto(b"\x23" + b"\x00" * 47, (server, 123))
        data, _ = sock.recvfrom(128)
        t4 = time.clock_gettime(time.CLOCK_REALTIME)
        if len(data) >= 48:
            rs, rf, ts, tf = struct.unpack("!IIII", data[32:48])
            t2 = (rs - NTP_EPOCH) + rf / 4294967296.0
            t3 = (ts - NTP_EPOCH) + tf / 4294967296.0
            rtt = (t4 - t1) - (t3 - t2)
            off = ((t2 - t1) + (t3 - t4)) / 2.0
            if best is None or rtt < best[0]:
                best = (rtt, off)
        time.sleep(0.05)
finally:
    sock.close()
if best is not None and abs(best[1]) > 0.0002:
    time.clock_settime(time.CLOCK_REALTIME, time.clock_gettime(time.CLOCK_REALTIME) + best[1])
PY
    "${SUDO[@]}" mkdir -p /etc/systemd/timesyncd.conf.d
    write_priv_file "/etc/systemd/timesyncd.conf.d/99-sdn-fec-ntp.conf" "644" "${TIMESYNCD_CONF}"
    "${SUDO[@]}" timedatectl set-ntp true || true
    "${SUDO[@]}" systemctl restart systemd-timesyncd

    # Poll timedatectl timesync-status every 0.25s up to 6s until Server matches and Packet count >= 1
    synced=0
    for _ in $(seq 1 24); do
        st_out="$(timedatectl timesync-status 2>/dev/null || true)"
        if echo "${st_out}" | grep -Eq "Server:[[:space:]]*${SERVER_IP}([[:space:]]|$)" \
            && echo "${st_out}" | grep -Eq "Packet count:[[:space:]]*[1-9][0-9]*"; then
            synced=1
            break
        fi
        sleep 0.25
    done
    timedatectl timesync-status 2>/dev/null || timedatectl status
    if [[ "${synced}" -ne 1 ]]; then
        echo "WARNING: systemd-timesyncd did not confirm Packet count >= 1 from ${SERVER_IP} within 6s" >&2
        exit 1
    fi
fi
