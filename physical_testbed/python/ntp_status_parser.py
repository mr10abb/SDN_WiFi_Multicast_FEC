#!/usr/bin/env python3
"""Parse timedatectl/chronyc outputs and coordinate parallel Pi NTP sync/verification."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import sys
from typing import Any, Optional, Tuple


_UNIT_TO_MS = {
    "ns": 1e-6,
    "us": 1e-3,
    "µs": 1e-3,
    "μs": 1e-3,
    "ms": 1.0,
    "s": 1000.0,
    "sec": 1000.0,
    "second": 1000.0,
    "seconds": 1000.0,
    "min": 60_000.0,
    "h": 3_600_000.0,
}

_TOKEN_RE = re.compile(
    r"([+-]?\d+(?:\.\d+)?)\s*(ns|us|µs|μs|ms|seconds|second|sec|min|s|h)\b",
    re.IGNORECASE,
)


def parse_time_duration_to_ms(value_str: str) -> Optional[float]:
    """Parse duration strings (timedatectl units or chronyc fast/slow seconds) into signed ms."""
    s = (value_str or "").strip()
    if not s or s.lower() in ("n/a", "none", "unknown"):
        return None

    low = s.lower()
    chrony_sign = 1.0
    if "slow of ntp time" in low:
        chrony_sign = -1.0
    elif "fast of ntp time" in low:
        chrony_sign = 1.0

    matches = _TOKEN_RE.findall(s)
    if not matches:
        return None

    total_ms = 0.0
    overall_sign = -1.0 if s.lstrip().startswith("-") else 1.0
    for idx, (num_s, unit_s) in enumerate(matches):
        val = float(num_s)
        scale = _UNIT_TO_MS.get(unit_s.lower())
        if scale is None:
            return None
        if idx > 0 and val >= 0.0 and overall_sign < 0.0:
            total_ms += -val * scale
        else:
            total_ms += val * scale

    if "slow of ntp time" in low or "fast of ntp time" in low:
        return chrony_sign * abs(total_ms)
    return total_ms


def parse_timesync_output(text: str) -> dict[str, Any]:
    """Parse `NTPSynchronized=...` + `timedatectl timesync-status` OR `chronyc tracking` output."""
    parsed: dict[str, Any] = {
        "synchronized": False,
        "server": "",
        "stratum": None,
        "offset_ms": None,
        "delay_ms": None,
        "packet_count": None,
    }
    saw_ntp_sync_flag = False
    is_chrony = False

    for raw_line in (text or "").splitlines():
        line = raw_line.strip()
        if not line:
            continue

        if line.startswith("NTPSynchronized="):
            val = line.split("=", 1)[1].strip().lower()
            parsed["synchronized"] = val == "yes"
            saw_ntp_sync_flag = True
            continue

        if line.startswith("NTP service:"):
            # Fallback if timedatectl status was printed instead of timesync-status
            continue

        if line.startswith("System clock synchronized:"):
            if not saw_ntp_sync_flag:
                parsed["synchronized"] = line.split(":", 1)[1].strip().lower() == "yes"
            continue

        if line.startswith("Server:"):
            srv_val = line.split(":", 1)[1].strip()
            if srv_val and srv_val.lower() not in ("(null)", "none", "n/a"):
                parsed["server"] = srv_val.split()[0].strip()
            continue

        if line.startswith("Reference ID"):
            is_chrony = True
            rhs = line.split(":", 1)[1].strip()
            m_paren = re.search(r"\(([^)]+)\)", rhs)
            if m_paren:
                parsed["server"] = m_paren.group(1).strip()
            elif rhs:
                parsed["server"] = rhs.split()[0].strip()
            continue

        if line.startswith("Stratum"):
            rhs = line.split(":", 1)[1].strip()
            m_int = re.search(r"(\d+)", rhs)
            if m_int:
                parsed["stratum"] = int(m_int.group(1))
            continue

        if line.startswith("Offset:"):
            parsed["offset_ms"] = parse_time_duration_to_ms(line.split(":", 1)[1])
            continue

        if line.startswith("System time") and ":" in line:
            is_chrony = True
            parsed["offset_ms"] = parse_time_duration_to_ms(line.split(":", 1)[1])
            continue

        if line.startswith("Delay:") or line.startswith("Root delay"):
            rhs = line.split(":", 1)[1]
            parsed["delay_ms"] = parse_time_duration_to_ms(rhs)
            continue

        if line.startswith("Packet count:"):
            m_int = re.search(r"(\d+)", line.split(":", 1)[1])
            if m_int:
                parsed["packet_count"] = int(m_int.group(1))
            continue

        if line.startswith("Leap status"):
            is_chrony = True
            leap = line.split(":", 1)[1].strip().lower()
            parsed["synchronized"] = leap == "normal"
            continue

    if not saw_ntp_sync_flag and not is_chrony:
        pkt_cnt = parsed["packet_count"]
        if (
            pkt_cnt is not None
            and pkt_cnt >= 1
            and parsed["server"]
            and parsed["offset_ms"] is not None
        ):
            parsed["synchronized"] = True

    return parsed


def evaluate_host_ntp(
    parsed: dict[str, Any],
    expected_server: str = "",
    max_offset_ms: float = 5.0,
) -> Tuple[bool, str]:
    """Return (passed, reason) validating server match, packet count, sync flag, and offset bound."""
    srv = str(parsed.get("server") or "")
    if expected_server and srv != expected_server:
        return False, f"server mismatch: got '{srv or 'NONE'}', expected '{expected_server}'"

    pkt_cnt = parsed.get("packet_count")
    if pkt_cnt is not None and int(pkt_cnt) == 0:
        return False, "packet_count=0 (no NTP response yet)"

    if not parsed.get("synchronized", False):
        return False, "not synchronized"

    offset_ms = parsed.get("offset_ms")
    if offset_ms is None:
        return False, "missing clock offset"

    if abs(float(offset_ms)) > float(max_offset_ms):
        return False, f"|offset|={abs(float(offset_ms)):.3f}ms > {max_offset_ms:.3f}ms"

    return True, "OK"


@dataclass(frozen=True)
class HostCheckOutcome:
    host: str
    passed: bool
    parsed: dict[str, Any]
    status_msg: str


def _ssh_base_opts(connect_timeout: int) -> list[str]:
    return [
        "-o",
        "BatchMode=yes",
        "-o",
        f"ConnectTimeout={int(connect_timeout)}",
        "-o",
        "StrictHostKeyChecking=accept-new",
    ]


def _check_one_host(
    host: str,
    user: str,
    expected_server: str,
    max_offset_ms: float,
    connect_timeout: int,
    timeout_sec: int,
) -> HostCheckOutcome:
    remote_cmd = (
        "timedatectl show -p NTPSynchronized --value 2>/dev/null | sed 's/^/NTPSynchronized=/'; "
        "if systemctl is-active --quiet chrony 2>/dev/null; then chronyc -n tracking; "
        "else timedatectl timesync-status 2>/dev/null || timedatectl status; fi"
    )
    cmd = ["ssh", *_ssh_base_opts(connect_timeout), f"{user}@{host}", remote_cmd]
    try:
        proc = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout_sec, check=False
        )
    except subprocess.TimeoutExpired:
        return HostCheckOutcome(host=host, passed=False, parsed={}, status_msg="SSH timeout")

    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout).strip().splitlines()
        msg = err[-1] if err else f"ssh rc={proc.returncode}"
        return HostCheckOutcome(host=host, passed=False, parsed={}, status_msg=msg)

    parsed = parse_timesync_output(proc.stdout)
    ok, reason = evaluate_host_ntp(
        parsed, expected_server=expected_server, max_offset_ms=max_offset_ms
    )
    return HostCheckOutcome(host=host, passed=ok, parsed=parsed, status_msg=reason)


def _sync_one_host(
    host: str,
    user: str,
    ntp_server: str,
    script_path: str,
    connect_timeout: int,
    timeout_sec: int,
) -> Tuple[str, bool, str]:
    opts = _ssh_base_opts(connect_timeout)
    try:
        cp = subprocess.run(
            ["scp", *opts, script_path, f"{user}@{host}:setup_ntp.sh"],
            capture_output=True,
            text=True,
            timeout=timeout_sec,
            check=False,
        )
        if cp.returncode != 0:
            err = (cp.stderr or cp.stdout).strip() or f"scp rc={cp.returncode}"
            return host, False, err
        ex = subprocess.run(
            [
                "ssh",
                *opts,
                f"{user}@{host}",
                f"chmod 755 ~/setup_ntp.sh && ~/setup_ntp.sh --server '{ntp_server}'",
            ],
            capture_output=True,
            text=True,
            timeout=timeout_sec,
            check=False,
        )
        if ex.returncode != 0:
            err = (ex.stderr or ex.stdout).strip() or f"ssh rc={ex.returncode}"
            return host, False, err
        summary = " | ".join(
            ln.strip() for ln in ex.stdout.splitlines() if "Server:" in ln or "Offset:" in ln or "Packet count:" in ln or "System time" in ln
        )
        return host, True, summary or "OK"
    except subprocess.TimeoutExpired:
        return host, False, "SSH/SCP timeout"


def _format_ntp_table(outcomes: list[HostCheckOutcome]) -> str:
    headers = ["Host", "Sync", "Server", "Stratum", "Offset_ms", "Delay_ms", "Pkts", "Status"]
    rows: list[list[str]] = []
    for o in outcomes:
        p = o.parsed
        sync_s = "yes" if p.get("synchronized") else "no"
        srv_s = str(p.get("server") or "-")
        strat_s = str(p.get("stratum")) if p.get("stratum") is not None else "-"
        off_s = f"{p['offset_ms']:+.3f}" if p.get("offset_ms") is not None else "-"
        del_s = f"{p['delay_ms']:.3f}" if p.get("delay_ms") is not None else "-"
        pkt_s = str(p.get("packet_count")) if p.get("packet_count") is not None else "-"
        rows.append([o.host, sync_s, srv_s, strat_s, off_s, del_s, pkt_s, o.status_msg])

    widths = [len(h) for h in headers]
    for r in rows:
        for i, val in enumerate(r):
            widths[i] = max(widths[i], len(val))

    def _fmt(cols: list[str]) -> str:
        return " | ".join(
            val.ljust(widths[i]) if i in (0, 1, 2, 7) else val.rjust(widths[i])
            for i, val in enumerate(cols)
        )

    sep = "-+-".join("-" * w for w in widths)
    return "\n".join([_fmt(headers), sep] + [_fmt(r) for r in rows])


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Parallel Pi NTP sync & status evaluator.")
    parser.add_argument("--mode", choices=["check-ntp", "sync-ntp"], default="check-ntp")
    parser.add_argument("--user", default="pi")
    parser.add_argument("--ntp-server", default="")
    parser.add_argument("--max-offset-ms", type=float, default=5.0)
    parser.add_argument("--script-path", default="")
    parser.add_argument("--connect-timeout", type=int, default=5)
    parser.add_argument("--timeout", type=int, default=30)
    parser.add_argument("--jobs", type=int, default=25)
    parser.add_argument("hosts", nargs="+")
    args = parser.parse_args(argv)

    workers = max(1, min(int(args.jobs), len(args.hosts)))

    if args.mode == "sync-ntp":
        if not args.ntp_server:
            print("ERROR: --ntp-server is required for sync-ntp", file=sys.stderr)
            return 2
        with ThreadPoolExecutor(max_workers=workers) as pool:
            res = list(
                pool.map(
                    lambda h: _sync_one_host(
                        h,
                        args.user,
                        args.ntp_server,
                        args.script_path,
                        args.connect_timeout,
                        args.timeout,
                    ),
                    args.hosts,
                )
            )
        ok_cnt = 0
        for host, ok, msg in res:
            tag = "[OK]  " if ok else "[FAIL]"
            print(f"{tag} {host}: {msg}")
            if ok:
                ok_cnt += 1
        print(f"=== sync-ntp: {ok_cnt}/{len(res)} hosts synced to {args.ntp_server} ===")
        return 0 if ok_cnt == len(res) else 1

    with ThreadPoolExecutor(max_workers=workers) as pool:
        outcomes = list(
            pool.map(
                lambda h: _check_one_host(
                    h,
                    args.user,
                    args.ntp_server,
                    args.max_offset_ms,
                    args.connect_timeout,
                    args.timeout,
                ),
                args.hosts,
            )
        )

    print(_format_ntp_table(outcomes))
    ok_cnt = sum(1 for o in outcomes if o.passed)
    print(f"=== check-ntp: {ok_cnt}/{len(outcomes)} hosts within <= {args.max_offset_ms:.3f}ms ===")
    return 0 if ok_cnt == len(outcomes) else 1


if __name__ == "__main__":
    raise SystemExit(main())
