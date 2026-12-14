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

## 4. Physical Netgear R7000 (Broadcom Reference OS) & Hybrid NIC Setup

1. **Host Ethernet NICs attached to OVS edge switches:**
   Disable hardware segmentation/receive offloads before attaching to OVS (handled automatically by `HybridMininetFabric` for `ApZoneSpec(mode="physical")`):
   ```bash
   sudo ip link set dev enp3s0 up promisc on
   sudo ethtool -K enp3s0 gro off gso off tso off lro off
   ```
2. **Netgear R7000 Wireless Configuration (via SSH/Telnet on AP):**
   - **Default Unmodified AP (`N0`, `N1`, `N2+`, `SDN Mode 0/1`) — Native Multicast Broadcast (`M2U OFF`):**
     ```sh
     wl -i eth1 wmf_bss_enable 0
     wl -i eth2 wmf_bss_enable 0
     wl -i eth1 emf_enable 0
     wl -i eth2 emf_enable 0
     wl -i eth1 wme 1
     wl -i eth1 dtim 1
     wl -i eth1 mrate 24
     ```
   - **`N4` Proprietary AP Multicast-to-Unicast (`M2U ON`, Baseline Comparison Only):**
     ```sh
     wl -i eth1 wmf_bss_enable 1
     wl -i eth1 emf_enable 1
     ```

---

## 5. Raspberry Pi 3B+ (`64-bit aarch64`) Orchestration

```bash
# 1. Deploy 64-bit aarch64 binaries and check NTP sync
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  deploy --hosts 10.1.1.11,10.1.1.12
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  check-ntp --hosts 10.1.1.11,10.1.1.12

# 2. Launch receivers (writes strictly to /dev/shm/sdn_fec_testbed/)
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  start-rx --hosts 10.1.1.11,10.1.1.12 --ctrl-ip 10.1.0.254 \
  --wifi-iface wlan0 --feedback-mode compact_et_udp --ap-id 1

# 3. Stop receivers, collect /dev/shm logs, and score MPEG-TS QoE (if --save-ts used)
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  stop-rx --hosts 10.1.1.11,10.1.1.12
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  collect --hosts 10.1.1.11,10.1.1.12 --out-dir /dev/shm/sdn_fec_testbed/pi_run1
/home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/deploy_and_collect_pis.sh \
  score-qoe --out-dir /dev/shm/sdn_fec_testbed/pi_run1 --ref-ts /dev/shm/sdn_fec_testbed/ref.ts
```
