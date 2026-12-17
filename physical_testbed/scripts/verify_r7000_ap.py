#!/usr/bin/env python3
"""Zero-dependency Telnet preflight verifier/enforcer for Netgear R7000 APs."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import re
import socket
import sys
import time
from typing import Optional


# Telnet RFC 854 protocol bytes
_IAC = 255
_DONT = 254
_DO = 253
_WONT = 252
_WILL = 251
_SB = 250
_SE = 240

_END_MARKER = "__R7000_VERIFY_END__"


@dataclass(frozen=True)
class CheckResult:
    """Single verification invariant outcome."""

    name: str
    passed: bool
    detail: str


class RawTelnetClient:
    """Minimal pure-stdlib TCP Telnet client (Python 3.13+ safe, no telnetlib)."""

    def __init__(self, host: str, port: int = 23, timeout_sec: float = 8.0) -> None:
        self.host = host
        self.port = int(port)
        self.timeout_sec = float(timeout_sec)
        self._sock: Optional[socket.socket] = None

    def __enter__(self) -> "RawTelnetClient":
        self.connect()
        return self

    def __exit__(self, exc_type: object, exc_val: object, exc_tb: object) -> None:
        self.close()

    def connect(self) -> None:
        self._sock = socket.create_connection((self.host, self.port), timeout=self.timeout_sec)
        self._sock.settimeout(self.timeout_sec)
        # Drain initial BusyBox banner/IAC negotiations cleanly
        self._read_until_idle(idle_sec=0.35, max_wait_sec=2.0)

    def close(self) -> None:
        if self._sock is not None:
            try:
                self._sock.close()
            except OSError:
                pass
            self._sock = None

    def _strip_and_reply_iac(self, raw: bytes) -> bytes:
        """Strip Telnet IAC sequences and reject DO/WILL requests."""
        assert self._sock is not None
        clean = bytearray()
        reply = bytearray()
        i = 0
        n = len(raw)
        while i < n:
            b = raw[i]
            if b != _IAC:
                clean.append(b)
                i += 1
                continue
            if i + 1 >= n:
                break
            cmd = raw[i + 1]
            if cmd == _IAC:
                clean.append(_IAC)
                i += 2
            elif cmd in (_DO, _DONT, _WILL, _WONT):
                if i + 2 >= n:
                    break
                opt = raw[i + 2]
                if cmd == _DO:
                    reply.extend((_IAC, _WONT, opt))
                elif cmd == _WILL:
                    reply.extend((_IAC, _DONT, opt))
                i += 3
            elif cmd == _SB:
                end_idx = raw.find(bytes((_IAC, _SE)), i + 2)
                i = (end_idx + 2) if end_idx != -1 else n
            else:
                i += 2

        if reply:
            self._sock.sendall(bytes(reply))
        return bytes(clean)

    def _read_until_idle(self, idle_sec: float = 0.25, max_wait_sec: float = 2.0) -> str:
        assert self._sock is not None
        buf = bytearray()
        t_start = time.monotonic()
        orig_timeout = self._sock.gettimeout()
        try:
            while (time.monotonic() - t_start) < max_wait_sec:
                self._sock.settimeout(idle_sec)
                try:
                    chunk = self._sock.recv(4096)
                except socket.timeout:
                    break
                if not chunk:
                    break
                buf.extend(self._strip_and_reply_iac(chunk))
        finally:
            self._sock.settimeout(orig_timeout)
        return buf.decode("utf-8", errors="replace")

    def run(self, script: str, timeout_sec: Optional[float] = None) -> str:
        """Execute shell script block on AP and wait deterministically for sentinel."""
        assert self._sock is not None
        payload = f"{script.rstrip()}\necho {_END_MARKER}\n".encode("utf-8")
        self._sock.sendall(payload)

        buf = bytearray()
        deadline = time.monotonic() + (timeout_sec or self.timeout_sec)
        marker_bytes = _END_MARKER.encode("ascii")
        while time.monotonic() < deadline:
            remaining = max(0.1, deadline - time.monotonic())
            self._sock.settimeout(remaining)
            chunk = self._sock.recv(4096)
            if not chunk:
                break
            buf.extend(self._strip_and_reply_iac(chunk))
            # Match sentinel on its own output line (ignore echoed command text)
            text = buf.decode("utf-8", errors="replace").replace("\r\n", "\n")
            if re.search(rf"(?m)^{re.escape(_END_MARKER)}\s*$", text):
                return text
        if marker_bytes in bytes(buf):
            return buf.decode("utf-8", errors="replace").replace("\r\n", "\n")
        raise TimeoutError(f"Timed out waiting for Telnet sentinel from {self.host}:{self.port}")


def build_probe_script(iface: str) -> str:
    """Build single round-trip shell script collecting all AP invariants."""
    return "\n".join(
        [
            "echo '===BR0_IP==='",
            "ifconfig br0 2>/dev/null || true",
            "echo '===SNOOP==='",
            "cat /sys/class/net/br0/bridge/multicast_snooping 2>/dev/null || echo MISSING",
            "echo '===PS==='",
            "ps",
            "echo '===STATUS==='",
            f"wl -i {iface} status 2>/dev/null || true",
            "echo '===WPA==='",
            f"wl -i {iface} wpa_auth 2>/dev/null || true",
            "echo '===WSEC==='",
            f"wl -i {iface} wsec 2>/dev/null || true",
            "echo '===BI==='",
            f"wl -i {iface} bi 2>/dev/null || true",
            "echo '===DTIM==='",
            f"wl -i {iface} dtim 2>/dev/null || true",
            "echo '===WMF==='",
            f"wl -i {iface} wmf_bss_enable 2>/dev/null || true",
            "echo '===5G_RATE==='",
            f"wl -i {iface} 5g_rate 2>/dev/null || true",
            "echo '===MRATE==='",
            f"wl -i {iface} mrate 2>/dev/null || true",
            "echo '===WME_STA==='",
            f"wl -i {iface} wme_ac sta 2>/dev/null || true",
            "echo '===DONE==='",
        ]
    )


def build_enforce_commands(
    iface: str,
    bi: int = 100,
    dtim: int = 1,
    reapply_radio: bool = True,
    reapply_wme_sta: bool = True,
) -> list[str]:
    """Return runtime enforcement commands for non-persisted R7000 state."""
    cmds = [
        "echo 0 > /sys/class/net/br0/bridge/multicast_snooping",
        "killall acsd 2>/dev/null || true",
        "killall hspotap 2>/dev/null || true",
    ]
    if reapply_radio:
        cmds.extend(
            [
                f"wl -i {iface} bi {int(bi)}",
                f"wl -i {iface} dtim {int(dtim)}",
                f"wl -i {iface} wmf_bss_enable 0",
                f"wl -i {iface} 5g_rate auto",
                f"wl -i {iface} 5g_mrate -h 2 -x 0 -b 20",
            ]
        )
    if reapply_wme_sta:
        sta_targets = {
            "be": (3, 4, 10, 0),
            "bk": (7, 4, 10, 0),
            "vi": (2, 3, 4, 94),
            "vo": (2, 2, 3, 47),
        }
        for ac, (aifsn, ecwmin, ecwmax, txop) in sta_targets.items():
            cmds.extend(
                [
                    f"wl -i {iface} wme_ac sta {ac} aifsn {aifsn}",
                    f"wl -i {iface} wme_ac sta {ac} ecwmin {ecwmin}",
                    f"wl -i {iface} wme_ac sta {ac} ecwmax {ecwmax}",
                    f"wl -i {iface} wme_ac sta {ac} txop {txop}",
                ]
            )
    return cmds


def _extract_sections(raw_output: str) -> dict[str, str]:
    """Split probe output into named sections using standalone ===NAME=== lines."""
    sections: dict[str, list[str]] = {}
    cur: Optional[str] = None
    cleaned_lines = raw_output.replace("\r\n", "\n").replace("\r", "\n").splitlines()
    for line in cleaned_lines:
        s = line.strip()
        # Drop blank lines, BusyBox prompt/echo lines (`# ...`), and sentinel/marker echoes
        if not s or s == "#" or s.startswith("# ") or "echo '===" in s or _END_MARKER in s:
            continue
        m = re.fullmatch(r"===([A-Z0-9_]+)===", s)
        if m:
            tag = m.group(1)
            cur = None if tag == "DONE" else tag
            if cur is not None:
                sections[cur] = []
            continue
        if cur is not None:
            sections[cur].append(line)
    return {k: "\n".join(v).strip() for k, v in sections.items()}


def _has_running_process(ps_text: str, proc_name: str) -> bool:
    for line in ps_text.splitlines():
        s = line.strip()
        if not s or "PID" in s and "Command" in s:
            continue
        # Match standalone daemon cmd like `/usr/sbin/acsd` or `acsd`
        if re.search(rf"(?:^|\s|/){re.escape(proc_name)}(?:\s|$)", s):
            if "killall" not in s and "grep" not in s:
                return True
    return False


def _parse_wme_sta_ac_blocks(wme_text: str) -> dict[str, dict[str, str]]:
    """Parse `wl wme_ac sta` AC_BE/BK/VI/VO blocks into {AC_XX: {aifsn, ecwmin, ecwmax, txop}}."""
    blocks: dict[str, str] = {}
    cur_ac: Optional[str] = None
    for line in wme_text.splitlines():
        m = re.match(r"^\s*(AC_(?:BE|BK|VI|VO)):", line)
        if m:
            cur_ac = m.group(1)
            blocks[cur_ac] = line
        elif cur_ac is not None:
            blocks[cur_ac] += "\n" + line

    parsed: dict[str, dict[str, str]] = {}
    for ac, blk in blocks.items():
        vals: dict[str, str] = {}
        for key in ("aifsn", "ecwmin", "ecwmax", "txop"):
            km = re.search(rf"\b{key}\s+(0x[0-9a-fA-F]+|\d+)", blk)
            if km:
                vals[key] = km.group(1).lower()
        parsed[ac] = vals
    return parsed


def evaluate_probe_sections(
    sections: dict[str, str], args: argparse.Namespace
) -> tuple[list[CheckResult], bool, bool]:
    """Evaluate all 8 AP invariants and return (results, radio_drifted, wme_drifted)."""
    results: list[CheckResult] = []

    # 1. br0 IP == --ap-ip
    br0_txt = sections.get("BR0_IP", "")
    ip_m = re.search(r"inet addr:(\d+\.\d+\.\d+\.\d+)", br0_txt)
    obs_ip = ip_m.group(1) if ip_m else "MISSING"
    results.append(
        CheckResult(
            name="br0_ip",
            passed=(obs_ip == args.ap_ip),
            detail=f"br0={obs_ip} (expected {args.ap_ip})",
        )
    )

    # 2. /sys/class/net/br0/bridge/multicast_snooping == 0
    snoop = sections.get("SNOOP", "MISSING").strip()
    results.append(
        CheckResult(
            name="br0_mcast_snooping",
            passed=(snoop == "0"),
            detail=f"multicast_snooping={snoop} (expected 0)",
        )
    )

    # 3. acsd NOT running
    ps_txt = sections.get("PS", "")
    acsd_up = _has_running_process(ps_txt, "acsd")
    hspot_up = _has_running_process(ps_txt, "hspotap")
    acsd_detail = "acsd=stopped" if not acsd_up else "acsd=RUNNING"
    if hspot_up:
        acsd_detail += ", hspotap=RUNNING"
    results.append(
        CheckResult(
            name="acsd_stopped",
            passed=(not acsd_up),
            detail=acsd_detail,
        )
    )

    # 4. wl status: SSID + Channel (20 MHz)
    status_txt = sections.get("STATUS", "")
    ssid_ok = f'SSID: "{args.ssid}"' in status_txt
    chan_ok = bool(
        re.search(rf"\bChannel:\s*{re.escape(str(args.channel))}\b", status_txt)
        or re.search(rf"channel\s+{re.escape(str(args.channel))}\s+20MHz", status_txt)
    )
    bw20_ok = "20MHz" in status_txt
    results.append(
        CheckResult(
            name="ssid_and_channel",
            passed=(ssid_ok and chan_ok and bw20_ok),
            detail=f'ssid_ok={ssid_ok}, ch={args.channel}_ok={chan_ok}, bw20_ok={bw20_ok}',
        )
    )

    # 5. wpa_auth contains WPA2-PSK and wsec has AES bit (0x4)
    wpa_txt = sections.get("WPA", "").strip()
    wsec_txt = sections.get("WSEC", "").strip()
    wpa_ok = "WPA2-PSK" in wpa_txt
    wsec_ok = False
    wsec_tok = wsec_txt.split()[0] if wsec_txt else ""
    try:
        wsec_val = int(wsec_tok, 0)
        wsec_ok = (wsec_val & 0x4) != 0
    except ValueError:
        wsec_ok = "AES" in wsec_txt.upper()
    results.append(
        CheckResult(
            name="wpa2_aes",
            passed=(wpa_ok and wsec_ok),
            detail=f"wpa_auth='{wpa_txt}', wsec='{wsec_txt}'",
        )
    )

    # 6. bi == 100, dtim == 1, wmf_bss_enable == 0
    bi_txt = sections.get("BI", "").strip()
    dtim_txt = sections.get("DTIM", "").strip()
    wmf_txt = sections.get("WMF", "").strip()
    bi_ok = bi_txt == str(args.bi)
    dtim_ok = dtim_txt == str(args.dtim)
    wmf_ok = wmf_txt == "0"
    results.append(
        CheckResult(
            name="bi_dtim_wmf",
            passed=(bi_ok and dtim_ok and wmf_ok),
            detail=f"bi={bi_txt} (exp {args.bi}), dtim={dtim_txt} (exp {args.dtim}), wmf={wmf_txt} (exp 0)",
        )
    )

    # 7. 5g_rate == auto and mrate == --mrate-text
    rate_txt = sections.get("5G_RATE", "").strip()
    mrate_txt = sections.get("MRATE", "").strip()
    rate_ok = rate_txt == "auto"
    mrate_ok = mrate_txt == args.mrate_text
    results.append(
        CheckResult(
            name="rate_and_mrate",
            passed=(rate_ok and mrate_ok),
            detail=f"5g_rate='{rate_txt}' (exp auto), mrate='{mrate_txt}' (exp '{args.mrate_text}')",
        )
    )
    radio_drifted = not (bi_ok and dtim_ok and wmf_ok and rate_ok and mrate_ok)

    # 8. wme_ac sta standard IEEE 802.11 values
    wme_blocks = _parse_wme_sta_ac_blocks(sections.get("WME_STA", ""))
    expected_sta = {
        "AC_BE": {"aifsn": "3", "ecwmin": "4", "ecwmax": "10"},
        "AC_BK": {"aifsn": "7", "ecwmin": "4", "ecwmax": "10"},
        "AC_VI": {"aifsn": "2", "ecwmin": "3", "ecwmax": "4", "txop": "0x5e"},
        "AC_VO": {"aifsn": "2", "ecwmin": "2", "ecwmax": "3", "txop": "0x2f"},
    }
    wme_bad: list[str] = []
    for ac, exp in expected_sta.items():
        obs = wme_blocks.get(ac, {})
        for k, v in exp.items():
            if obs.get(k) != v:
                wme_bad.append(f"{ac}.{k}={obs.get(k, 'MISSING')}!={v}")
    wme_ok = len(wme_bad) == 0
    results.append(
        CheckResult(
            name="wme_ac_sta",
            passed=wme_ok,
            detail="standard IEEE WMM STA EDCA" if wme_ok else "; ".join(wme_bad),
        )
    )
    return results, radio_drifted, (not wme_ok)


def _format_table(results: list[CheckResult]) -> str:
    name_w = max(len("Check"), max(len(r.name) for r in results))
    lines = [
        f"{'Check':<{name_w}} | Status | Detail",
        f"{'-' * name_w}-+--------+-------",
    ]
    for r in results:
        st = "PASS  " if r.passed else "FAIL  "
        lines.append(f"{r.name:<{name_w}} | {st} | {r.detail}")
    return "\n".join(lines)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Telnet preflight verifier/enforcer for Netgear R7000 APs."
    )
    parser.add_argument("--ap-ip", default="10.0.0.10", help="AP management br0 IPv4 (default: 10.0.0.10)")
    parser.add_argument("--port", type=int, default=23, help="Telnet port (default: 23)")
    parser.add_argument("--iface", default="eth2", help="5 GHz wl interface (default: eth2)")
    parser.add_argument("--ssid", default="SP2015A-WiFi-Testbed", help="Expected SSID (default: SP2015A-WiFi-Testbed)")
    parser.add_argument("--channel", default="48", help="Expected 20MHz 5GHz channel (default: 48)")
    parser.add_argument("--bi", type=int, default=100, help="Expected beacon interval TU (default: 100)")
    parser.add_argument("--dtim", type=int, default=1, help="Expected DTIM period (default: 1)")
    parser.add_argument("--mrate-text", default="19.5 Mbps", help="Expected wl mrate output (default: '19.5 Mbps')")
    parser.add_argument(
        "--enforce",
        action="store_true",
        help="Fix non-persisted runtime state (br0 snooping, acsd/hspotap, drifted radio/WMM), then re-verify",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print planned Telnet commands without opening a socket and exit 0",
    )
    return parser


def main(argv: Optional[list[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    probe_script = build_probe_script(args.iface)
    if args.dry_run:
        print(f"[DRY-RUN] target={args.ap_ip}:{args.port} iface={args.iface} enforce={args.enforce}")
        if args.enforce:
            print("=== PLANNED ENFORCE COMMANDS ===")
            for cmd in build_enforce_commands(
                args.iface, bi=args.bi, dtim=args.dtim, reapply_radio=True, reapply_wme_sta=True
            ):
                print(f"  {cmd}")
        print("=== PLANNED VERIFY PROBES ===")
        for line in probe_script.splitlines():
            print(f"  {line}")
        return 0

    with RawTelnetClient(args.ap_ip, args.port) as cli:
        raw = cli.run(probe_script)
        sections = _extract_sections(raw)
        results, radio_drifted, wme_drifted = evaluate_probe_sections(sections, args)

        if args.enforce:
            enforce_cmds = build_enforce_commands(
                args.iface,
                bi=args.bi,
                dtim=args.dtim,
                reapply_radio=radio_drifted,
                reapply_wme_sta=wme_drifted,
            )
            cli.run("\n".join(enforce_cmds))
            raw2 = cli.run(probe_script)
            sections2 = _extract_sections(raw2)
            results, _, _ = evaluate_probe_sections(sections2, args)

    print(_format_table(results))
    all_ok = all(r.passed for r in results)
    passed_cnt = sum(1 for r in results if r.passed)
    print(f"Summary: {passed_cnt}/{len(results)} checks passed on {args.ap_ip} ({args.iface})")
    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
