#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTBED_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
AARCH64_DIR="${TESTBED_ROOT}/build-aarch64"

DRY_RUN=0
SUBCMD=""
HOSTS_CSV=""
SSH_USER="root"
REMOTE_DIR="/opt/sdn_fec"
OUT_DIR="/dev/shm/sdn_fec_testbed/pi_collect"
CTRL_IP="10.1.0.254"
WIFI_IFACE="wlan0"
FEEDBACK_MODE="compact_et_udp"
LISTEN_PORT="5001"
SYS_GROUP="239.192.1.1"
REP_GROUP="239.192.1.2"
AP_ID="1"
DURATION_SEC="0"
SAVE_TS=0
REF_TS=""

usage() {
    cat <<'EOF'
Usage: deploy_and_collect_pis.sh [options] <subcommand> [options]

64-bit aarch64 Raspberry Pi 3B+ SSH/SCP Testbed Orchestrator
All live logs, CSVs, JSONs, and TS captures on Pis write strictly under /dev/shm/.

Subcommands:
  deploy       Verify aarch64 ELF binaries and copy udp_rx_app + fec_rx_decoder to Pis
  check-ntp    Verify chrony/NTP time synchronization across all Pi hosts
  start-rx     Disable Wi-Fi power_save and launch udp_rx_app + fec_rx_decoder on Pis
  stop-rx      Gracefully stop fec_rx_decoder and udp_rx_app on Pis (SIGTERM)
  collect      Retrieve /dev/shm/sdn_fec_testbed/* artifacts from all Pis into --out-dir
  score-qoe    Compute ffmpeg PSNR & SSIM for any collected .ts captures against --ref-ts

Options:
  --hosts <ip1,ip2,...>        Comma-separated Pi hostnames or IPv4 addresses
  --user <name>                SSH user (default: root)
  --remote-dir <path>          Remote install dir on Pis (default: /opt/sdn_fec)
  --out-dir <path>             Local /dev/shm collection dir (default: /dev/shm/sdn_fec_testbed/pi_collect)
  --ctrl-ip <IPv4>             In-band telemetry collector h_ctrl IP (default: 10.1.0.254)
  --wifi-iface <name>          Pi wireless interface (default: wlan0)
  --feedback-mode <mode>       off | compact_et_udp | rfc3611_rtcp_xr (default: compact_et_udp)
  --listen-port <port>         Multicast UDP listen port (default: 5001)
  --sys-group <IPv4>           Systematic multicast group (default: 239.192.1.1)
  --rep-group <IPv4>           Repair multicast group (default: 239.192.1.2)
  --ap-id <id>                 AP ID tag for telemetry (default: 1)
  --duration-sec <sec>         Optional run duration limit, 0=until stop-rx (default: 0)
  --save-ts                    Save stripped MPEG-TS under /dev/shm/sdn_fec_testbed/ on Pi
  --ref-ts <path>              Reference MPEG-TS file for score-qoe PSNR/SSIM
  --dry-run                    Print exact SSH/SCP/ffmpeg commands without executing
  -h, --help                   Show this help message and exit
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --hosts)
            HOSTS_CSV="${2:-}"
            shift 2
            ;;
        --user)
            SSH_USER="${2:-}"
            shift 2
            ;;
        --remote-dir)
            REMOTE_DIR="${2:-}"
            shift 2
            ;;
        --out-dir)
            OUT_DIR="${2:-}"
            shift 2
            ;;
        --ctrl-ip)
            CTRL_IP="${2:-}"
            shift 2
            ;;
        --wifi-iface)
            WIFI_IFACE="${2:-}"
            shift 2
            ;;
        --feedback-mode)
            FEEDBACK_MODE="${2:-}"
            shift 2
            ;;
        --listen-port)
            LISTEN_PORT="${2:-}"
            shift 2
            ;;
        --sys-group)
            SYS_GROUP="${2:-}"
            shift 2
            ;;
        --rep-group)
            REP_GROUP="${2:-}"
            shift 2
            ;;
        --ap-id)
            AP_ID="${2:-}"
            shift 2
            ;;
        --duration-sec)
            DURATION_SEC="${2:-}"
            shift 2
            ;;
        --save-ts)
            SAVE_TS=1
            shift
            ;;
        --ref-ts)
            REF_TS="${2:-}"
            shift 2
            ;;
        deploy|check-ntp|start-rx|stop-rx|collect|score-qoe)
            if [[ -n "${SUBCMD}" ]]; then
                echo "ERROR: Multiple subcommands specified (${SUBCMD} and $1)" >&2
                exit 2
            fi
            SUBCMD="$1"
            shift
            ;;
        *)
            echo "ERROR: Unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -z "${SUBCMD}" ]]; then
    echo "ERROR: Missing subcommand (deploy|check-ntp|start-rx|stop-rx|collect|score-qoe)" >&2
    usage >&2
    exit 2
fi

run_or_echo() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[DRY-RUN]'
        printf ' %q' "$@"
        printf '\n'
    else
        "$@"
    fi
}

parse_hosts() {
    if [[ -z "${HOSTS_CSV}" ]]; then
        echo "ERROR: --hosts <ip1,ip2,...> is required for subcommand '${SUBCMD}'" >&2
        exit 2
    fi
    IFS=',' read -r -a HOST_ARR <<< "${HOSTS_CSV}"
}

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)

case "${SUBCMD}" in
    deploy)
        parse_hosts
        for bin in udp_rx_app fec_rx_decoder; do
            bin_path="${AARCH64_DIR}/${bin}"
            if [[ ! -x "${bin_path}" ]]; then
                echo "ERROR: Missing 64-bit aarch64 binary: ${bin_path}" >&2
                exit 1
            fi
            file_info="$(file -b "${bin_path}")"
            if [[ "${file_info}" != *"ARM aarch64"* ]]; then
                echo "ERROR: Refusing non-aarch64 binary ${bin_path}: ${file_info}" >&2
                exit 1
            fi
        done
        for host in "${HOST_ARR[@]}"; do
            run_or_echo ssh "${SSH_OPTS[@]}" "${SSH_USER}@${host}" \
                "uname -m | grep -qx 'aarch64' && mkdir -p '${REMOTE_DIR}' /dev/shm/sdn_fec_testbed"
            run_or_echo scp "${SSH_OPTS[@]}" \
                "${AARCH64_DIR}/udp_rx_app" "${AARCH64_DIR}/fec_rx_decoder" \
                "${SSH_USER}@${host}:${REMOTE_DIR}/"
            run_or_echo ssh "${SSH_OPTS[@]}" "${SSH_USER}@${host}" \
                "chmod 755 '${REMOTE_DIR}/udp_rx_app' '${REMOTE_DIR}/fec_rx_decoder'"
        done
        ;;

    check-ntp)
        parse_hosts
        for host in "${HOST_ARR[@]}"; do
            run_or_echo ssh "${SSH_OPTS[@]}" "${SSH_USER}@${host}" \
                "if command -v chronyc >/dev/null 2>&1; then chronyc tracking; else timedatectl status; fi"
        done
        ;;

    start-rx)
        parse_hosts
        ue_idx=1
        for host in "${HOST_ARR[@]}"; do
            ts_flag=""
            if [[ "${SAVE_TS}" -eq 1 ]]; then
                ts_flag="--save-ts /dev/shm/sdn_fec_testbed/rx_ue${ue_idx}.ts"
            fi
            remote_cmd=$(
                cat <<EOF
mkdir -p /dev/shm/sdn_fec_testbed
iw dev ${WIFI_IFACE} set power_save off || true
ip route replace 224.0.0.0/4 dev ${WIFI_IFACE} || true
sysctl -qw net.ipv4.conf.all.rp_filter=0
sysctl -qw net.ipv4.conf.${WIFI_IFACE}.rp_filter=0
sysctl -qw net.ipv4.conf.${WIFI_IFACE}.force_igmp_version=2
nohup ${REMOTE_DIR}/udp_rx_app \
  --listen-ip 127.0.0.1 --listen-port 5002 \
  --ue-id ${ue_idx} --flow-id 1 --rt-prio 45 \
  --duration-sec ${DURATION_SEC} --idle-exit-ms 3000 --max-wait-sec 120 \
  ${ts_flag} \
  --stats-csv /dev/shm/sdn_fec_testbed/rx_ue${ue_idx}.csv \
  --summary-json /dev/shm/sdn_fec_testbed/rx_ue${ue_idx}_summary.json \
  --quiet >/dev/shm/sdn_fec_testbed/udp_rx_ue${ue_idx}.log 2>&1 &
sleep 0.2
nohup ${REMOTE_DIR}/fec_rx_decoder \
  --listen-port ${LISTEN_PORT} \
  --sys-group ${SYS_GROUP} --rep-group ${REP_GROUP} \
  --iface ${WIFI_IFACE} --wifi-iface ${WIFI_IFACE} --disable-wifi-ps \
  --ue-id ${ue_idx} --ap-id ${AP_ID} --flow-id 1 \
  --app-ip 127.0.0.1 --app-port 5002 \
  --feedback-mode ${FEEDBACK_MODE} --fb-ip ${CTRL_IP} --fb-port 9100 \
  --rt-prio 50 --duration-sec ${DURATION_SEC} --idle-exit-ms 2500 --max-wait-sec 120 \
  --stats-csv /dev/shm/sdn_fec_testbed/fec_rx_ue${ue_idx}.csv \
  --summary-json /dev/shm/sdn_fec_testbed/fec_rx_ue${ue_idx}_summary.json \
  --quiet >/dev/shm/sdn_fec_testbed/fec_rx_ue${ue_idx}.log 2>&1 &
EOF
            )
            run_or_echo ssh "${SSH_OPTS[@]}" "${SSH_USER}@${host}" "${remote_cmd}"
            ue_idx=$((ue_idx + 1))
        done
        ;;

    stop-rx)
        parse_hosts
        for host in "${HOST_ARR[@]}"; do
            run_or_echo ssh "${SSH_OPTS[@]}" "${SSH_USER}@${host}" \
                "pkill -TERM -f '${REMOTE_DIR}/fec_rx_decoder' || true; pkill -TERM -f '${REMOTE_DIR}/udp_rx_app' || true"
        done
        ;;

    collect)
        parse_hosts
        run_or_echo mkdir -p "${OUT_DIR}"
        for host in "${HOST_ARR[@]}"; do
            host_dir="${OUT_DIR}/pi_${host}"
            run_or_echo mkdir -p "${host_dir}"
            run_or_echo scp "${SSH_OPTS[@]}" -r "${SSH_USER}@${host}:/dev/shm/sdn_fec_testbed/*" "${host_dir}/"
        done
        ;;

    score-qoe)
        if ! command -v ffmpeg >/dev/null 2>&1; then
            echo "ERROR: ffmpeg not found in PATH" >&2
            exit 1
        fi
        if [[ -z "${REF_TS}" ]]; then
            echo "ERROR: --ref-ts <reference.ts> is required for score-qoe" >&2
            exit 2
        fi
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            run_or_echo ffmpeg -i "<recovered.ts>" -i "${REF_TS}" -lavfi "[0:v][1:v]ssim;[0:v][1:v]psnr" -f null -
            exit 0
        fi
        if [[ ! -f "${REF_TS}" ]]; then
            echo "ERROR: Reference TS not found: ${REF_TS}" >&2
            exit 1
        fi
        shopt -s nullglob
        ts_files=("${OUT_DIR}"/pi_*/*.ts "${OUT_DIR}"/*.ts)
        if [[ ${#ts_files[@]} -eq 0 ]]; then
            echo "No .ts captures found under ${OUT_DIR}; skipping QoE scoring."
            exit 0
        fi
        for ts_file in "${ts_files[@]}"; do
            echo "=== QoE Score: ${ts_file} vs ${REF_TS} ==="
            ffmpeg -hide_banner -nostats -i "${ts_file}" -i "${REF_TS}" \
                -lavfi "[0:v][1:v]ssim;[0:v][1:v]psnr" -f null - 2>&1 | grep -E "SSIM|PSNR" || true
        done
        ;;
esac
