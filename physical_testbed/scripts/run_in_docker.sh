#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTBED_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${TESTBED_ROOT}/.." && pwd)"

DO_BUILD=0
REBUILD_IN_CONTAINER=0
IMAGE="sdn-wifi-multicast-fec:24.04"
NO_HOST_OVS=0
DRY_RUN=0
NTP_CONTAINER_NAME="sdn-fec-ntp"
DO_START_NTP=0
DO_STOP_NTP=0
DO_NTP_STATUS=0
NO_NTP=0
CMD_ARGS=()

usage() {
    cat <<'EOF'
Usage: run_in_docker.sh [options] [command...]

Launch the SDN/AL-FEC testbed container with host networking, /dev/shm, and OVS/Mininet support.
Default command when none is given: self-test

Options:
  --build              Build Docker image before running
  --rebuild            Force clean CMake rebuild inside container (SDN_DOCKER_REBUILD=1)
  --image <tag>        Docker image tag (default: sdn-wifi-multicast-fec:24.04)
  --no-host-ovs        Do not mount host /var/run/openvswitch (force container-managed OVS)
  --start-ntp-daemon   Start background UDP :123 NTP server container (sdn-fec-ntp)
  --stop-ntp-daemon    Stop and remove background NTP server container (sdn-fec-ntp)
  --ntp-status         Show UDP :123 listener and chronyd tracking/clients from sdn-fec-ntp
  --no-ntp             Disable container-managed chronyd inside one-shot testbed run
  --dry-run            Print docker commands without executing
  -h, --help           Show this help message and exit
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --build)
            DO_BUILD=1
            shift
            ;;
        --rebuild)
            REBUILD_IN_CONTAINER=1
            shift
            ;;
        --image)
            IMAGE="${2:-}"
            shift 2
            ;;
        --no-host-ovs)
            NO_HOST_OVS=1
            shift
            ;;
        --start-ntp-daemon)
            DO_START_NTP=1
            shift
            ;;
        --stop-ntp-daemon)
            DO_STOP_NTP=1
            shift
            ;;
        --ntp-status)
            DO_NTP_STATUS=1
            shift
            ;;
        --no-ntp)
            NO_NTP=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --)
            shift
            CMD_ARGS+=("$@")
            break
            ;;
        *)
            CMD_ARGS+=("$@")
            break
            ;;
    esac
done

if [[ ${#CMD_ARGS[@]} -eq 0 ]]; then
    CMD_ARGS=("self-test")
fi

CALLER_USER="${SUDO_USER:-$(id -un)}"
CALLER_HOME="$(getent passwd "${CALLER_USER}" | cut -d: -f6 || echo "${HOME}")"

run_or_echo() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[DRY-RUN]'
        printf ' %q' "$@"
        printf '\n'
    else
        "$@"
    fi
}

DOCKER_CMD=(docker)

if [[ "${DRY_RUN}" -eq 0 ]]; then
    if ! command -v docker >/dev/null 2>&1; then
        echo "ERROR: 'docker' binary not found in PATH" >&2
        exit 1
    fi
    if ! docker info >/dev/null 2>&1; then
        if sudo -n docker info >/dev/null 2>&1; then
            DOCKER_CMD=(sudo -n docker)
        else
            echo "ERROR: Cannot access Docker daemon as $(id -un)." >&2
            echo "Run with sudo (e.g. 'sudo $0 ...') or add user to docker group: 'sudo usermod -aG docker ${CALLER_USER}'" >&2
            exit 1
        fi
    fi

    for bdir in "${TESTBED_ROOT}/build-x86_64" "${TESTBED_ROOT}/build-aarch64"; do
        if [[ ! -d "${bdir}" ]]; then
            mkdir -p "${bdir}"
            if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
                chown "${CALLER_USER}:$(id -gn "${CALLER_USER}")" "${bdir}"
            fi
        fi
    done
fi

if [[ "${DO_BUILD}" -eq 1 ]]; then
    run_or_echo "${DOCKER_CMD[@]}" build \
        -t "${IMAGE}" \
        -f "${TESTBED_ROOT}/docker/Dockerfile" \
        "${REPO_ROOT}"
fi

if [[ "${DO_START_NTP}" -eq 1 ]]; then
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        run_or_echo "${DOCKER_CMD[@]}" rm -f "${NTP_CONTAINER_NAME}"
        run_or_echo "${DOCKER_CMD[@]}" run -d --restart unless-stopped --name "${NTP_CONTAINER_NAME}" --network=host --cap-add=NET_BIND_SERVICE "${IMAGE}" ntp-server
        exit 0
    fi
    if [[ "$("${DOCKER_CMD[@]}" inspect -f '{{.State.Running}}' "${NTP_CONTAINER_NAME}" 2>/dev/null || true)" == "true" ]]; then
        echo "NTP container '${NTP_CONTAINER_NAME}' is already running."
        "${DOCKER_CMD[@]}" exec "${NTP_CONTAINER_NAME}" chronyc -h /run/chrony-sdn/chronyd.sock tracking || true
        exit 0
    fi
    if ss -H -uln 'sport = :123' 2>/dev/null | grep -q .; then
        echo "Host UDP :123 NTP listener is already active; leaving existing host NTP untouched."
        exit 0
    fi
    "${DOCKER_CMD[@]}" rm -f "${NTP_CONTAINER_NAME}" >/dev/null 2>&1 || true
    "${DOCKER_CMD[@]}" run -d --restart unless-stopped --name "${NTP_CONTAINER_NAME}" --network=host --cap-add=NET_BIND_SERVICE "${IMAGE}" ntp-server >/dev/null
    bound=0
    for _ in $(seq 1 30); do
        if ss -H -uln 'sport = :123' 2>/dev/null | grep -q .; then
            bound=1
            break
        fi
        sleep 0.1
    done
    if [[ "${bound}" -ne 1 ]]; then
        echo "ERROR: '${NTP_CONTAINER_NAME}' failed to bind UDP :123 within 3.0s" >&2
        "${DOCKER_CMD[@]}" logs "${NTP_CONTAINER_NAME}" >&2 || true
        exit 1
    fi
    "${DOCKER_CMD[@]}" exec "${NTP_CONTAINER_NAME}" chronyc -h /run/chrony-sdn/chronyd.sock tracking
    exit 0
fi

if [[ "${DO_STOP_NTP}" -eq 1 ]]; then
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        run_or_echo "${DOCKER_CMD[@]}" rm -f "${NTP_CONTAINER_NAME}"
        exit 0
    fi
    if "${DOCKER_CMD[@]}" rm -f "${NTP_CONTAINER_NAME}" >/dev/null 2>&1; then
        echo "Stopped and removed NTP container '${NTP_CONTAINER_NAME}'."
    else
        echo "NTP container '${NTP_CONTAINER_NAME}' not running."
    fi
    exit 0
fi

if [[ "${DO_NTP_STATUS}" -eq 1 ]]; then
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        run_or_echo "${DOCKER_CMD[@]}" exec "${NTP_CONTAINER_NAME}" chronyc -h /run/chrony-sdn/chronyd.sock tracking
        run_or_echo "${DOCKER_CMD[@]}" exec "${NTP_CONTAINER_NAME}" chronyc -h /run/chrony-sdn/chronyd.sock clients
        exit 0
    fi
    echo "=== UDP :123 Listener ==="
    ss_out="$(ss -H -uln 'sport = :123' 2>/dev/null || true)"
    echo "${ss_out:-NONE}"
    if [[ "$("${DOCKER_CMD[@]}" inspect -f '{{.State.Running}}' "${NTP_CONTAINER_NAME}" 2>/dev/null || true)" == "true" ]]; then
        echo "=== chronyc tracking (${NTP_CONTAINER_NAME}) ==="
        "${DOCKER_CMD[@]}" exec "${NTP_CONTAINER_NAME}" chronyc -h /run/chrony-sdn/chronyd.sock tracking
        echo "=== chronyc clients (${NTP_CONTAINER_NAME}) ==="
        "${DOCKER_CMD[@]}" exec "${NTP_CONTAINER_NAME}" chronyc -h /run/chrony-sdn/chronyd.sock clients
        exit 0
    fi
    if [[ -n "${ss_out}" ]]; then
        exit 0
    fi
    echo "ERROR: No active UDP :123 NTP listener found." >&2
    exit 1
fi

DOCKER_ARGS=(
    run --rm -i
)
if [[ -t 0 ]]; then
    DOCKER_ARGS+=(-t)
fi

DOCKER_ARGS+=(
    --network=host
    --privileged
    --ipc=host
    -v "${REPO_ROOT}:/workspace"
    -v "sdn_fec_build_x86_64:/workspace/physical_testbed/build-x86_64"
    -v "sdn_fec_build_aarch64:/workspace/physical_testbed/build-aarch64"
    -v "/dev/shm:/dev/shm"
    -v "/lib/modules:/lib/modules:ro"
    -w /workspace
)

if [[ -d "${CALLER_HOME}/.ssh" ]]; then
    DOCKER_ARGS+=(-v "${CALLER_HOME}/.ssh:/tmp/host_ssh:ro")
fi

if [[ "${NO_HOST_OVS}" -eq 0 && -S /var/run/openvswitch/db.sock ]]; then
    DOCKER_ARGS+=(-v "/var/run/openvswitch:/var/run/openvswitch")
fi

if [[ "${REBUILD_IN_CONTAINER}" -eq 1 ]]; then
    DOCKER_ARGS+=(-e "SDN_DOCKER_REBUILD=1")
fi

if [[ "${NO_NTP}" -eq 1 ]]; then
    DOCKER_ARGS+=(-e "SDN_DOCKER_NO_NTP=1")
fi

DOCKER_ARGS+=("${IMAGE}" "${CMD_ARGS[@]}")

run_or_echo "${DOCKER_CMD[@]}" "${DOCKER_ARGS[@]}"
