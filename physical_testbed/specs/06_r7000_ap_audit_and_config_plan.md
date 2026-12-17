# Netgear R7000 AP1 Read-Only Baseline Audit & Pre-Run Configuration Plan

**Capture Timestamp:** `2026-12-16T15:56Z UTC`  
**Raw Archive:** [r7000_ap1_baseline_readonly_dump.txt](file:///home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/hardware_logs/r7000_ap1_baseline_readonly_dump.txt)  
**Scope:** Strictly read-only diagnostic capture (`wl`, `nvram show`, `ifconfig`, `brctl`, `ip`, `iptables`, `sysfs`). **Zero state was modified on the R7000 during this audit.**

---

## 1. Hardware, Kernel & Firmware Identity

| Component | Observed Value (Baseline Dump) |
| :--- | :--- |
| **Platform / Board** | Netgear R7000 (`Hardware : Northstar Prototype`, `boardrev=0x1301`, `boardtype=0x0665`, `boardnum=702`, `pmon_ver=CFE 6.37.15.9 (r456593)`) |
| **CPU** | Dual-Core ARMv7 `BCM4709A0` (`ARMv7 Processor rev 0 (v7l)`, `CPU part : 0xc09`, `2x 1998.84 BogoMIPS`, `clkfreq=1000,800`) |
| **Memory & NAND** | `MemTotal: 255040 kB` (`MemFree: 194768 kB`); MTD `boot`/`nvram`/`linux`/`rootfs` (`8.1M` `100% /`) + `brcmnand` (`95.3M` at `/tmp/media/nand`) |
| **Radios** | 2x Broadcom `BCM4360` 3x3 (`txchain=7`, `rxchain=7`): `eth1` (`wl0`, 2.4 GHz, `deviceid 0x43a1`) & `eth2` (`wl1`, 5 GHz, `deviceid 0x43a2`) |
| **Firmware / Kernel** | Custom Global Invacom `Bx-WiFi` Broadcom SDK (`Linux 2.6.36.4brcmarm #1 SMP PREEMPT Fri Aug 4 18:52:39 BST 2017`, gcc 4.5.3 Buildroot 2012.02) |
| **Wi-Fi Driver & Shell** | `wl 7.14.164.306 (r670480)` (`7.14 RC164.306`), `BusyBox v1.7.2 (2017-08-04 19:25:32 BST)` |
| **Management Services** | Open root Telnet on port `23` (`telnet_enable=1`, `utelnetd -d -i br0` & `utelnetd -d -i br1`), `httpd` (`http_lanport=80`, `http_passwd=admin` — inaccessible on `br0` without a `br0` IP) |
| **Other Running Daemons** | `udhcpc -i br0`, `/bin/eapd`, `nas`, `/bin/wps_monitor`, `ses`, `ses_cl`, `/bin/hspotap`, `lld2d br0`, `/usr/sbin/acsd`, `vis-dcon`, `vis-datacollector` |

---

## 2. Switching, Bridging & IP State (`Why 10.5.0.14 did not ping`)

1. **L2 Bridge & Switch Ports (`br0`):**
   - `br0` (`MAC 00:90:4C:11:22:BF`, `br0_ifnames=vlan1 eth1 eth2`, `landevs=vlan1 wl0 wl1`) bridges wired LAN switch `vlan1` (`vlan1ports=1 2 3 4 5*` on `et0`/`eth0`), 2.4 GHz radio `eth1` (`10:DA:43:B3:4E:58`), and 5 GHz radio `eth2` (`10:DA:43:B3:4E:57`).
   - `router_disable=1`, `ip_forward=0`, `icmp_echo_ignore_all=0`, `iptables` (`filter`, `nat`, `mangle`) all empty with `ACCEPT` policies, `emf_enable=0`, `igmp_enable=0`, `stp_state=0`, and `forward_delay=0`.
   - **Snooping Gap Found:** Linux bridge sysfs shows `/sys/class/net/br0/bridge/multicast_snooping=1` (`multicast_membership_interval=26000` -> `260 s`) with no local IGMP querier configured on `br0`.
2. **Root Cause of `10.5.0.14` Ping Failure:**
   - NVRAM stores `lan_ipaddr=10.5.0.14 `, `lan_netmask=255.255.0.0 `, and `lan_gateway=10.5.0.1 `, **but also sets `lan_dhcp=1` (`lan_proto=dhcp`)**.
   - At boot, `udhcpc -i br0 -p /var/run/udhcpc-br0.pid -s /tmp/ldhc` runs; with no DHCP server on the bench LAN, **`br0` comes up with zero IPv4 addresses** (`ip addr` shows no `inet` entry on `br0`), so `10.5.0.14` is unassigned and cannot reply to ICMP or `httpd` TCP/80.
3. **Guest Bridge `br1` Asymmetric Behavior:**
   - Guest bridge `br1` (`MAC 76:96:80:D3:99:19`, `lan1_ifnames=wl0.1 wl0.2 wl0.3 wl1.1 wl1.2 wl1.3`, 0 active bridged interfaces in `brctl show`) holds static `192.168.2.1/24` (`lan1_dhcp=0`, route `192.168.2.0/24 dev br1`).
   - `utelnetd -d -i br0` and `utelnetd -d -i br1` accepted Telnet management sessions, whereas traffic addressed to `192.168.2.1` hit Linux weak-host routing out empty `br1`, dropping ICMP echo return paths.

---

## 3. Wireless Radio State

| Parameter | `eth1` (`wl0`, 2.4 GHz) | `eth2` (`wl1`, 5 GHz — Active Bench Radio) |
| :--- | :--- | :--- |
| **Radio / BSS Status** | **OFF** (`wl0_radio=0`, `BSSID 00:00:00:00:00:00`, `0` RX/TX bytes) | **UP** (`wl1_radio=1`, `wl1_bss_enabled=1`, `BSSID 10:DA:43:B3:4E:57`, `ESS`) |
| **SSID & Channel** | `SSID="Bx-WiFi"`, Ch `1` (`20 MHz`, `0x1001`) | `SSID="Bx-WiFi"`, **Ch `56` (`20 MHz`, `0xd038`, DFS)** |
| **Country & Channels** | `EU/66` (`DE`) | `DE (EU/66) GERMANY` — allowed: `36 40 44 48 52 56 60 64 100 104 108 112 116 132 136 140` |
| **Chains & Power** | `txchain=7`, `rxchain=7` (3x3), `measpower=0x7f` | `txchain=7`, `rxchain=7` (3x3), `127 qdbm` (`31.75 dBm`, `1496 mW`, override Off) |
| **Unicast Rate / PHY** | `216.5 Mbps` (`mcs 23 stf 3 auto`) | `5g_rate=auto`, **`vht mcs 9 Nss 3 = 288.5 Mbps`**, `ampdu=1`, `frameburst=1`, `txbf=1` |
| **Multicast Rate** | `19.5 Mbps` | **`5g_mrate = ht mcs 2 Tx Exp 0 BW 20` (`19.5 Mbps`)** |
| **M2U / L2 Multicast** | `wmf_bss_enable=0`, `mcast_regen_bss_enable=1` | **`wmf_bss_enable=0` (M2U OFF, true L2 multicast)**, `emf_enable=0`, `mcast_regen_bss_enable=1` (4-addr) |
| **Beacon & DTIM** | `dtim=0`, `bi=30` | `dtim=1`, **`bi=200 TU`** (`204.8 ms`) |
| **Auth / Hotspot 2.0** | `auth=0`, `auth_mode=none`, `hs2cap=1` | Open (`auth=0`, `wpa_auth=0x0` Disabled, `auth_mode=none`), `wsec=64`, `wl1_hs2cap=1`, `hspotap` running |
| **QoS Map IE** | `35021606+8,15;0,7;255,255;16,31;32,39;...` | `wl1_qosmapie`: **maps DSCP `32..39` -> UP `4` (`AC_VI`)** |
| **WMM AP (`wme_ac ap`)** | `AC_BE` `15/63/3`, `AC_BK` `15/1023/7`, `AC_VI` `7/15/1/3008us`, `AC_VO` `3/7/1/1504us` | `AC_BE` `15/63/3`, `AC_BK` `15/1023/7`, **`AC_VI` `7/15/1/3008us`**, `AC_VO` `3/7/1/1504us` |
| **WMM STA (`wme_ac sta`)** | NVRAM `wl0_wme_sta_*=63 2047 15 0 0 off off` | **`AC_BE/BK/VI/VO`: `aifsn 15 ecwmin 6 ecwmax 11 -> CWmin 63 CWmax 2047 txop 0x0`** |

---

## 4. Five Critical Items to Align Before Live Journal 1 Hardware Runs

1. **`wl1_wme_sta_*` Heavy Uplink Throttling (`CRITICAL`):**
   - *Observed:* All four STA WMM categories (`wl1_wme_sta_{be,bk,vi,vo}` and `wl -i eth2 wme_ac sta`) are locked to `63 2047 15 0 0` (`AIFSN=15, CWmin=63, CWmax=2047, TXOP=0`), severely starving Pi UE TCP ACKs (`iperf3 -R`) and `:9100` telemetry feedback uplinks.
   - *Target Alignment:* Reset STA EDCA parameters in NVRAM and live `wl` to standard IEEE 802.11 WMM STA defaults:
     - `BE`: `15 1023 3 0 0`
     - `BK`: `15 1023 7 0 0`
     - `VI`: `7 15 2 6016 3008`
     - `VO`: `3 7 2 3264 1504`
2. **`acsd` Auto-Channel Daemon & DFS Channel `56`:**
   - *Observed:* `/usr/sbin/acsd` runs (`acs_ifnames=eth1 eth2`, `wl1_acs_cs_scan_timer=900` s), which can trigger mid-experiment off-channel background scans or channel switches, and Channel `56` is a DFS channel subject to radar CAC/hops.
   - *Target Alignment:* Pin clean non-DFS 5 GHz 20 MHz channels (**Channel `36`** on AP1, **Channel `44` or `48`** on AP2) and kill/disable `acsd` before tests.
3. **Beacon Interval `bi = 200` -> Standard `100 TU` (`102.4 ms`, `dtim = 1`):**
   - *Observed:* `eth2` uses `bi=200` (`wl1_bcn=200`) with `dtim=1`.
   - *Target Alignment:* Set `bi=100` (`wl1_bcn=100`, `dtim=1`) so DTIM wakeup/multicast buffering cadence matches IEEE enterprise AP defaults as well as our Journal 1 v3 analytical model and NS-3 configuration (`Item 5`).
4. **`br0` Linux Bridge `multicast_snooping = 1` -> `0`:**
   - *Observed:* `/sys/class/net/br0/bridge/multicast_snooping=1` (`multicast_membership_interval=26000`) runs inside the AP bridge with no IGMP querier (`igmp_enable=0`), risking silent 260 s multicast group aging/drops inside the AP.
   - *Target Alignment:* Set `echo 0 > /sys/class/net/br0/bridge/multicast_snooping` at AP init so the R7000 acts purely as a transparent L2 wired-to-wireless bridge while the upstream OpenFlow 1.3 SDN fabric enforces deterministic multicast layer pruning.
5. **Static `br0` Management IP (`lan_dhcp=0`) + Clean Open/WPA2 Association (`hspotap`/`wsec=64` check):**
   - *Observed:* `lan_dhcp=1` (`lan_proto=dhcp`) runs `udhcpc -i br0` leaving `br0` unaddressed (`10.5.0.14` stored in NVRAM only), while `hspotap` + `wl1_hs2cap=1` (`wsec=64`) Hotspot 2.0/OSEN flags are active.
   - *Target Alignment:* Configure `lan_dhcp=0` (`lan_proto=static`) with a deterministic static management IP on `br0` (or dedicated management VLAN/port outside the multicast data path), verify normal `nmcli`/`wpa_supplicant` association from `p1`'s `wlan0`, and disable `hspotap` / set `wl1_hs2cap=0` and `wsec=0` if Passpoint/OSEN IEs interfere with standard association.

---

## 5. Persisted Production Configuration & Cold-Boot Verification (`2026-12-17`)

The production NVRAM configuration below was committed and verified across a full cold `reboot` on AP1 (`eth2`, 5 GHz):

1. **Persisted NVRAM Settings (`nvram commit`):**
   - **Management IP (`br0`):** `lan_dhcp=0`, `lan_proto=static`, `lan_ipaddr=10.0.0.10`, `lan_netmask=255.255.255.0`, `lan_gateway=10.0.0.1`.
   - **Radio & SSID (`wl1` / `eth2`):** `acs_ifnames=""`, `wl1_hs2cap=0`, `wl1_hsflag=0`, `wl1_ssid="SP2015A-WiFi-Testbed"`, `wl1_akm=psk2`, `wl1_crypto=aes`, `wl1_wpa_psk="FEC_DEMO"`, `wl1_wpa_gtk_rekey=0`, `wl1_mfp=0`, `wl1_chanspec="48"`, `wl1_bw_cap=1`, `wl1_bcn=100`, `wl1_dtim=1`, `wl1_wmf_bss_enable=0`.
   - **Standard IEEE WMM STA EDCA (`wl1_wme_sta_{be,bk,vi,vo}`):** Reset from throttled `63 2047 15 0 0` to standard IEEE 802.11 WMM STA defaults (`AC_BE`: `aifsn 3 ecwmin 4 ecwmax 10`, `AC_BK`: `aifsn 7 ecwmin 4 ecwmax 10`, `AC_VI`: `aifsn 2 ecwmin 3 ecwmax 4 txop 0x5e`, `AC_VO`: `aifsn 2 ecwmin 2 ecwmax 3 txop 0x2f`).
2. **Cold-Boot Reboot Findings & Automated Pre-Run Enforcement:**
   - **Persisted Cleanly Across Reboot:** `br0` static `10.0.0.10/24`, `SSID="SP2015A-WiFi-Testbed"` on Channel `48` (`20 MHz`), `WPA2-PSK` (`wsec=68` / `0x80 WPA2-PSK` with AES), `bi=100`, `dtim=1`, `wmf_bss_enable=0`, `19.5 Mbps` `5g_mrate` (`ht mcs 2 Tx Exp 0 BW 20`), and standard `wme_ac sta` values all survived cold reboot intact.
   - **Kernel / Init Non-Persisted State:** Linux re-initializes `/sys/class/net/br0/bridge/multicast_snooping=1` at boot, and `/sbin/rc` still spawns `/usr/sbin/acsd` and `/bin/hspotap` on startup.
   - **Preflight Gate:** Run [verify_r7000_ap.py](file:///home/mr14aco/SDN_WiFi_Multicast_FEC/physical_testbed/scripts/verify_r7000_ap.py) with `--enforce` before any hardware campaign (`--ap-ip 10.0.0.10 --enforce`) to idempotently disable `br0` bridge snooping (`echo 0`), terminate `acsd`/`hspotap`, repair any drifted runtime radio/WMM values, and verify all 8 invariants pass.
