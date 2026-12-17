#!/usr/bin/env bash
set -euo pipefail

write_sdn_chrony_conf() {
    mkdir -p /run/chrony-sdn
    chmod 700 /run/chrony-sdn
    cat > /run/chrony-sdn/chrony.conf <<'EOF'
pidfile /run/chrony-sdn/chronyd.pid
cmdport 0
bindcmdaddress /run/chrony-sdn/chronyd.sock
port 123
bindaddress 0.0.0.0
local stratum 8
allow 10.0.0.0/8
allow 11.0.0.0/8
allow 172.16.0.0/12
allow 192.168.0.0/16
allow 127.0.0.0/8
EOF
}

if [[ "${1:-}" == "ntp-server" ]]; then
    write_sdn_chrony_conf
    rm -f /run/chrony-sdn/chronyd.pid /run/chrony-sdn/chronyd.sock
    exec chronyd -d -x -u root -f /run/chrony-sdn/chrony.conf
fi

# 1. Stage read-only host ~/.ssh keys/config into /root/.ssh with strict permissions
if [[ -d /tmp/host_ssh ]]; then
    mkdir -p /root/.ssh
    chmod 700 /root/.ssh
    for f in /tmp/host_ssh/*; do
        [[ -f "${f}" ]] || continue
        cp -a "${f}" "/root/.ssh/$(basename "${f}")"
    done
    chown -R 0:0 /root/.ssh
    chmod 600 /root/.ssh/* 2>/dev/null || true
    if [[ -f /root/.ssh/config ]]; then
        sed -i -E 's#/home/[^/]+/\.ssh/#/root/.ssh/#g' /root/.ssh/config
        chmod 600 /root/.ssh/config
    fi
fi

# 2. Install Wireshark Lua dissectors under /root/.local/lib/wireshark/plugins/4.2/
bash /workspace/physical_testbed/wireshark/install_wireshark_plugin.sh >/dev/null 2>&1 || true

# 3. Ensure x86_64 and aarch64 builds exist and match container /workspace source path
ensure_cmake_build() {
    local build_dir="$1"
    local sentinel_bin="$2"
    shift 2
    local cache_file="${build_dir}/CMakeCache.txt"
    local prebuilt_dir="/opt/sdn_fec_prebuilt/$(basename "${build_dir}")"
    local needs_clean=0

    mkdir -p "${build_dir}"

    if [[ "${SDN_DOCKER_REBUILD:-0}" == "1" ]]; then
        needs_clean=1
    elif [[ -f "${cache_file}" ]] && ! grep -qx "CMAKE_HOME_DIRECTORY:INTERNAL=/workspace/physical_testbed" "${cache_file}"; then
        needs_clean=1
    fi

    if [[ "${needs_clean}" -eq 1 ]]; then
        find "${build_dir}" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    elif [[ ! -f "${cache_file}" && -f "${prebuilt_dir}/CMakeCache.txt" ]]; then
        cp -a "${prebuilt_dir}/." "${build_dir}/"
    fi

    if [[ ! -f "${cache_file}" || ! -x "${sentinel_bin}" ]]; then
        cmake -S /workspace/physical_testbed -B "${build_dir}" -G Ninja "$@"
    fi
    cmake --build "${build_dir}"
}

ensure_cmake_build \
    /workspace/physical_testbed/build-x86_64 \
    /workspace/physical_testbed/build-x86_64/fec_tx_labeller \
    "-DTESTBED_X86_ARCH=${TESTBED_X86_ARCH:-x86-64-v3}"

ensure_cmake_build \
    /workspace/physical_testbed/build-aarch64 \
    /workspace/physical_testbed/build-aarch64/fec_rx_decoder \
    -DCMAKE_TOOLCHAIN_FILE=/workspace/physical_testbed/toolchain-aarch64.cmake

# 4. Auto-detect host-shared OVS/NTP or manage daemons inside the container
OVS_MODE="unknown"
OVSDB_PID=""
OVS_VSWITCHD_PID=""
NTP_MODE="disabled"
CHRONYD_PID=""

cleanup_daemons() {
    if [[ "${NTP_MODE}" == "container-managed" && -n "${CHRONYD_PID}" ]]; then
        kill "${CHRONYD_PID}" 2>/dev/null || true
    fi
    if [[ "${OVS_MODE}" == "container-managed" ]]; then
        if [[ -n "${OVS_VSWITCHD_PID}" ]]; then
            kill "${OVS_VSWITCHD_PID}" 2>/dev/null || true
        fi
        if [[ -n "${OVSDB_PID}" ]]; then
            kill "${OVSDB_PID}" 2>/dev/null || true
        fi
    fi
}
trap cleanup_daemons EXIT

if [[ -S /var/run/openvswitch/db.sock ]] && ovs-vsctl --timeout=2 show >/dev/null 2>&1; then
    OVS_MODE="host-shared"
else
    OVS_MODE="container-managed"
    modprobe openvswitch 2>/dev/null || true
    mkdir -p /var/run/openvswitch /etc/openvswitch
    if [[ ! -f /etc/openvswitch/conf.db ]]; then
        ovsdb-tool create /etc/openvswitch/conf.db /usr/share/openvswitch/vswitch.ovsschema
    fi
    ovsdb-server \
        --remote=punix:/var/run/openvswitch/db.sock \
        --remote=db:Open_vSwitch,Open_vSwitch,manager_options \
        --pidfile=/var/run/openvswitch/ovsdb-server.pid \
        --detach \
        --log-file=/dev/shm/ovsdb-server.log
    OVSDB_PID="$(cat /var/run/openvswitch/ovsdb-server.pid 2>/dev/null || true)"
    ovs-vsctl --no-wait init
    ovs-vswitchd \
        --pidfile=/var/run/openvswitch/ovs-vswitchd.pid \
        --detach \
        --log-file=/dev/shm/ovs-vswitchd.log
    OVS_VSWITCHD_PID="$(cat /var/run/openvswitch/ovs-vswitchd.pid 2>/dev/null || true)"
    ovs-vsctl --timeout=5 show >/dev/null
fi
export OVS_MODE

if [[ "${SDN_DOCKER_NO_NTP:-0}" != "1" ]]; then
    if ss -H -uln 'sport = :123' 2>/dev/null | grep -q .; then
        NTP_MODE="host-shared"
    else
        NTP_MODE="container-managed"
        write_sdn_chrony_conf
        rm -f /run/chrony-sdn/chronyd.pid /run/chrony-sdn/chronyd.sock
        chronyd -x -u root -f /run/chrony-sdn/chrony.conf
        CHRONYD_PID="$(cat /run/chrony-sdn/chronyd.pid 2>/dev/null || true)"
    fi
fi
export NTP_MODE

# 5. Dispatch subcommands
subcmd="${1:-self-test}"
case "${subcmd}" in
    self-test)
        echo "OVS_MODE=${OVS_MODE}"
        echo "NTP_MODE=${NTP_MODE}"
        ovs-vsctl -V | head -n 1
        ctest --test-dir /workspace/physical_testbed/build-x86_64 --output-on-failure
        for bin in udp_tx_app udp_rx_app fec_tx_labeller fec_rx_decoder; do
            finfo="$(file -b "/workspace/physical_testbed/build-aarch64/${bin}")"
            echo "aarch64/${bin}: ${finfo}"
            if [[ "${finfo}" != *"ARM aarch64"* ]]; then
                echo "ERROR: Expected ARM aarch64 ELF for ${bin}" >&2
                exit 1
            fi
        done
        /opt/sdn_fec_venv/bin/pytest -o cache_dir=/tmp/pytest_cache -v /workspace/physical_testbed/python/tests
        ;;
    shell|bash)
        /bin/bash
        ;;
    *)
        "$@"
        ;;
esac
