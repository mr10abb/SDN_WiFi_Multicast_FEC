# SDN Wi-Fi Multicast AL-FEC Physical Testbed

Complete benchtop and hybrid hardware testbed implementing:
- **Phase 1 (`N0`, `N4`):** Configurable Mininet + Open vSwitch L2 fabric, two-stage virtual AP bottleneck (`edge_switch <-> ap<j>_br <-> {ue*, uc*}`), exact Gilbert–Elliott `tc netem gemodel` burst loss, `udp_tx_app`, and `udp_rx_app`.
- **Phase 2 (`N1`):** Native SIMD (`AVX2` + `ARM64 NEON`) IETF FECFRAME (`RFC 6363/6681/6865/6330`) `RS_256` + partial-capable `RaptorQ`, `fec_tx_labeller`, `fec_rx_decoder`, dual VNF placement (`colocated_tx` vs `dedicated_vnf_host` `h_vnf`), and Wireshark 4.2.2 dissectors.
- **Phase 3 (`N2+`, `SDN Mode 0 / Mode 1`):** Shared `libsdn_v3_control_core.so` control math core, in-band `h_ctrl` (`10.1.0.254`) telemetry collector (`logging_server.py`), `nonsdn_n2plus_adapter.py`, pure OpenStack `os-ken` OpenFlow 1.3 controller (`sdn_fec_controller.py`), and hardware experiments `Exp H1–H3`.

---

## 1. Build (`x86_64` Host + 64-bit `aarch64` Raspberry Pi 3B+)

### Host `x86_64` (AVX2 + `libsdn_v3_control_core.so`)
```bash
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed
cmake -B build-x86_64 -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build-x86_64
ctest --test-dir build-x86_64 --output-on-failure
```

### Cross-Compile 64-bit `aarch64` (Raspberry Pi 3B+ Cortex-A53 NEON)
```bash
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed
cmake -B build-aarch64 -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_TOOLCHAIN_FILE=toolchain-aarch64.cmake
cmake --build build-aarch64
file build-aarch64/{udp_tx_app,udp_rx_app,fec_tx_labeller,fec_rx_decoder}
```
> **Note:** Target Raspberry Pi 3B+ nodes MUST run 64-bit `aarch64` Linux as `root` with NTP/Chrony sync and all live logs stored strictly under `/dev/shm/sdn_fec_testbed/`.

---

## 2. Wireshark 4.2.2 Dissectors

Install both Lua dissectors (`sdn_rtp_probe.lua` and `sdn_al_fec.lua`) into `~/.local/lib/wireshark/plugins/4.2/`:
```bash
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/wireshark/install_wireshark_plugin.sh
```
Useful Wireshark display filters:
- RTP probe packets & CRC check: `sdn_rtp.crc_status == "OK"`
- AL-FEC Source+Trailer & Repair headers: `sdn_al_fec.sbn || sdn_al_fec.scheme`
- RFC 3611 RTCP XR VoIP Metrics (`:9100`): `rtcp.xr.bt == 7`
- Compact ET-UDP Telemetry (`:9100`): `sdn_et_fb.ue_id == 1`
- Northbound Repair Cap (`:9102`): `sdn_nb_cap.magic == 0x4e42`

---

## 3. Mininet Benchtop Commands

### Unprivileged Unit & Pre-Flight Verification
```bash
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed
.venv/bin/pytest -v python/tests
```

### Phase 1 Baseline (`N0` Non-SDN, Non-FEC)
```bash
sudo /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/.venv/bin/python \
  /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/run_phase1_baseline.py \
  --preset tree_3sw --with-iperf3 --pcap --duration-sec 10
```

### Phase 2 Static AL-FEC (`N1` Colocated or Dedicated VNF `h_vnf`)
```bash
sudo /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/.venv/bin/python \
  /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/run_phase2_static_fec.py \
  --mode n1 --vnf-placement dedicated_vnf_host --preset tree_3sw \
  --codec auto --static-fec-pct 40.0 --with-iperf3 --pcap --duration-sec 10
```

### Phase 3 Adaptive Non-SDN (`N2+`) & OpenFlow 1.3 SDN (`sdn_mode0`, `sdn_mode1`)
```bash
sudo /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/.venv/bin/python \
  /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/run_exp_h1_h2_h3.py \
  --exp h2 --arch all --preset tree_3sw --ap-qdisc wmm_dscp --with-iperf3 --duration-sec 15
```

---

## 4. Portable Ubuntu 24.04 Docker Container & Local Stratum-8 NTP Server

All C++17 builds (`x86_64` AVX2 + `aarch64` NEON), OpenFlow 1.3 (`os-ken 5.0.0`), Mininet, Open vSwitch, `ffmpeg` QoE scoring, and `pytest` suites run cleanly inside a reproducible Ubuntu 24.04 container (`physical_testbed/docker/`):

```bash
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed

# Build sdn-wifi-multicast-fec:24.04 and run full container self-test:
#   6/6 CTest suites (incl. ffmpeg MPEG-TS & b210_awgn_suite), 4/4 aarch64 ELFs, 30/30 pytest
./scripts/run_in_docker.sh --build self-test
```
- `docker/entrypoint.sh` automatically detects `OVS_MODE=host-shared` vs. `container-managed` (`ovsdb-server` + `ovs-vswitchd` with `EXIT` cleanup) and seeds named Docker build volumes (`sdn_fec_build_x86_64`, `sdn_fec_build_aarch64`) for fast incremental Ninja rebuilds.
- **Persistent Local Stratum-8 NTP Server (`chronyd -x` on UDP `0.0.0.0:123`):** Serves all Pi clients without modifying the host kernel clock:
  ```bash
  ./scripts/run_in_docker.sh --start-ntp-daemon   # or: docker compose -f docker/docker-compose.yml up -d sdn-ntp
  ./scripts/run_in_docker.sh --ntp-status
  ./scripts/run_in_docker.sh --stop-ntp-daemon
  ```

---

## 5. Physical Netgear R7000 AP (`eth2` 5 GHz) & Isolated Testbed Addressing

### Dual-Plane Lab Addressing
| Plane / Interface | Subnet | Host / Node Assignments |
| :--- | :--- | :--- |
| **Out-of-Band Wired Mgmt (`eth0`)** | `11.0.0.0/24` | SDN host `11.0.0.162` (`sdn-fec-ntp:123`), Pis `p1..p50 = 11.0.0.41..90` (SSH/SCP/NTP) |
| **In-Band SDN + Wi-Fi Data (`enx000acd333e0d` <-> R7000 `br0` <-> `wlan0`)** | `10.0.0.0/24` | `h_tx=10.0.0.2`, `h_uc=10.0.0.3`, `h_vnf=10.0.0.4`, `ap1=10.0.0.10`, `p1..p50=10.0.0.41..90`, `h_ctrl=10.0.0.254` |

### Verified Netgear R7000 Configuration & Preflight Gate
See [06_r7000_ap_audit_and_config_plan.md](file:///home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/specs/06_r7000_ap_audit_and_config_plan.md) for the full NVRAM & cold-boot audit:
- **Radio (`eth2`, 5 GHz):** Non-DFS **Channel `48`** (`20 MHz`, `0xd030`), `SSID="SP2015A-WiFi-Testbed"`, `WPA2-PSK AES-CCMP`, `bi=100`, `dtim=1`, `wmf_bss_enable=0` (`M2U OFF`), `5g_rate=auto`, fixed multicast **`mrate=19.5 Mbps`** (`HT-MCS 2`), `br0 multicast_snooping=0`, `acsd`/`hspotap` stopped, and IEEE standard WMM STA EDCA mapping **`DSCP 32 -> AC_VI`**.
- **Automated Telnet Preflight / Runtime Enforcement (run before live campaigns):**
  ```bash
  python3 /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/verify_r7000_ap.py \
    --ap-ip 10.0.0.10 --enforce
  ```
- **Host Ethernet NICs attached to OVS edge switches:** `HybridMininetFabric` automatically snapshots IPv4 CIDRs, flushes the host interface, sets `promisc on`, disables `gro/gso/tso/lro`, attaches to OVS, and restores all IPv4 addresses on teardown (`stop()` / `SIGINT` / exception). Manual reference commands:
  ```bash
  sudo ip link set dev enx000acd333e0d up promisc on
  sudo ethtool -K enx000acd333e0d gro off gso off tso off lro off
  ```
- **Baseline Multicast-to-Unicast Reference (`N4` Comparison):**
  ```sh
  wl -i eth2 wmf_bss_enable 1
  wl -i eth2 emf_enable 1
  ```

---

## 6. Raspberry Pi 3B+ (`64-bit aarch64`, `p1`–`p50`) Cluster Tooling

```bash
# 1. Parallel SSH cluster commands (`scripts/run_on_pis.py`)
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/run_on_pis.py -H p1-p25 "uptime"
# Supports `--sudo`, `--reboot`, `--shutdown`, and custom host ranges (`1-3,10-12`)

# 2. Wi-Fi STA provisioning (`scripts/pi_setup_wifi.sh` -> `/home/pi/setup_wifi.sh` on Pis)
# Derives 10.0.0.(N+40)/24 from hostname p<N>, sets power off & 224.0.0.0/4 route, disables rp_filter & forces IGMPv2:
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/run_on_pis.py -H p1-p25 "/home/pi/setup_wifi.sh"

# 3. Sub-25 us `chrony` NTP synchronization to local container (`11.0.0.162`) & verification
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  sync-ntp --hosts p1-p25 --ntp-server 11.0.0.162
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  check-ntp --hosts p1-p25 --ntp-server 11.0.0.162 --max-offset-ms 2.0

# 4. Deploy 64-bit aarch64 binaries (`/opt/sdn_fec/{udp_rx_app,fec_rx_decoder}`)
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  deploy --hosts p1-p25

# 5. Standalone Pi receiver lifecycle & MPEG-TS QoE scoring (all live logs under `/dev/shm/sdn_fec_testbed/`)
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  start-rx --hosts p1-p25 --ctrl-ip 10.0.0.254 \
  --wifi-iface wlan0 --feedback-mode compact_et_udp --ap-id 1
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  stop-rx --hosts p1-p25
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  collect --hosts p1-p25 --out-dir /dev/shm/sdn_fec_testbed/pi_run1
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  score-qoe --out-dir /dev/shm/sdn_fec_testbed/pi_run1 --ref-ts /dev/shm/sdn_fec_testbed/ref.ts
```

---

## 7. End-to-End Containerized Physical Hardware Runner (`scripts/run_hardware_exp.py`)

Runs inside the Ubuntu 24.04 Docker container (`--network=host --privileged`), automatically performs R7000 Telnet `--enforce` + 25-Pi NTP clock checks before detaching `enx000acd333e0d`, runs selected architectures over the real wired+wireless fabric (`10.0.0.0/24`) with `--clock realtime` OWD measurement, restores `enx000acd333e0d` IPv4 addressing safely on exit/`SIGINT`/exception, writes live `/dev/shm` traces, and optionally archives lightweight summary CSV/JSON + controller epoch CSVs:

```bash
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed

# 1. Baseline check (`n0`, `n1`) over 25 Pis + co-hosted iperf3 -R competition
./scripts/run_in_docker.sh python3 /workspace/physical_testbed/scripts/run_hardware_exp.py \
  --arch baseline --pi-hosts p1-p25 --with-iperf3 --duration-sec 15

# 2. Full 6-architecture sweep (`n0,n1,n2plus,n4,sdn_mode0,sdn_mode1`) with Compact ET-UDP + archival
./scripts/run_in_docker.sh python3 /workspace/physical_testbed/scripts/run_hardware_exp.py \
  --arch all --pi-hosts p1-p25 --ap1-channel 48 --feedback-mode compact_et_udp \
  --with-iperf3 --pcap --duration-sec 18 \
  --archive-dir /workspace/physical_testbed/hardware_logs

# 3. RFC 3611 RTCP XR (BT=7) feedback overhead comparison (`sdn_mode1`)
./scripts/run_in_docker.sh python3 /workspace/physical_testbed/scripts/run_hardware_exp.py \
  --arch sdn_mode1 --pi-hosts p1-p25 --ap1-channel 48 --feedback-mode rfc3611_rtcp_xr \
  --with-iperf3 --duration-sec 18 \
  --archive-dir /workspace/physical_testbed/hardware_logs
```

---

## 8. Host RF USRP B210 AWGN Generator (`b210_awgn_generator` & `python/b210_awgn_client.py`)

Controls programmable IEEE 802.11 band-limited AWGN and bursty CTMC co-channel interference for `Exp H1–H3` ([07_b210_awgn_generator_spec.md](file:///home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/specs/07_b210_awgn_generator_spec.md)):
- **Native Host Build vs. Docker Mock Fallback:** On the Ubuntu 24.04 host (`libuhd-dev 4.6`, `SDN_TESTBED_HAS_UHD=1`), `b210_awgn_generator` drives the Ettus USRP B210 directly over USB 3.0 (`192 MB/s` `sc16`, `mlockall()` + `SCHED_FIFO` priority `60`). Inside UHD-less Docker containers (`SDN_TESTBED_HAS_UHD=0`), the same CMake build compiles `b210_awgn_generator` (`--sink mock` / `--mock-uhd`) and `test_b210_awgn` (`8/8` offline `b210_awgn_suite` CTest checks).
- **RF, DSP & IEEE 802.11-2020 `AC_VI` CTMC Defaults:** Channel `48` (`5240 MHz`), `+12 MHz` out-of-band LO offset (`46.2 MHz` auto-widened AD9361 analog TX LPF), `48 MS/s` complex rate, `18 MHz` 129-tap Kaiser-windowed sinc FIR (`-10.5 dBFS`, `AVX2` + portable scalar), timed `SOB`/`EOB` hardware bursts (`ATR_IDLE` during `OFF`, zero `IQ=[0,0]` samples transmitted during `OFF` gaps, `2.0 us` Hann edge ramp), and `10 ms`-free IEEE 802.11-2020 `WMM AC_VI` TXOP CTMC (`mean_on_ms = 3.008`, auto `mean_off_ms` derived from `duty_pct` with stationary startup coin flip).

```bash
cd /home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed

# Launch host RF daemon on Channel 48 with 5 s dead-man lease watchdog (UDP :9105)
./build-x86_64/b210_awgn_generator --channel 48 --ctrl-ip 127.0.0.1 --ctrl-port 9105 --watchdog-ms 5000

# Live UDP :9105 control from host or --network=host Docker container
python3 python/b210_awgn_client.py status
python3 python/b210_awgn_client.py set --mode ctmc --duty-pct 25 --gain-db 45
python3 python/b210_awgn_client.py mute
python3 python/b210_awgn_client.py stop
```
