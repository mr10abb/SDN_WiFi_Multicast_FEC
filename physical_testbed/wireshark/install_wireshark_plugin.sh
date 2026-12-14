#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="${HOME}/.local/lib/wireshark/plugins/4.2"

mkdir -p "${PLUGIN_DIR}"

for plugin in sdn_rtp_probe.lua sdn_al_fec.lua; do
    src="${SCRIPT_DIR}/${plugin}"
    dst="${PLUGIN_DIR}/${plugin}"
    if [[ ! -f "${src}" ]]; then
        echo "ERROR: Dissector not found: ${src}" >&2
        exit 1
    fi
    ln -sf "${src}" "${dst}"
    ls -la "${dst}"
done

echo "Installed Wireshark 4.2 plugins into ${PLUGIN_DIR}"
