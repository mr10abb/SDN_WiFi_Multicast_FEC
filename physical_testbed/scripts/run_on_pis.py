#!/usr/bin/env python3
"""Parallel SSH cluster command runner for Raspberry Pi testbed nodes (p1..p50)."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import re
import shlex
import subprocess
import sys
import time
from typing import Optional


_PREFIXED_RANGE_RE = re.compile(r"^p(\d+)-p(\d+)$")
_BARE_RANGE_RE = re.compile(r"^(\d+)-(\d+)$")
_BARE_INT_RE = re.compile(r"^(\d+)$")
_MALFORMED_RANGE_RE = re.compile(r"^p?\d+-p?\d*$|^p?-\d+$")
_HARD_NET_ERRS = ("connection timed out", "no route to host", "connection refused")


@dataclass(frozen=True)
class HostExecResult:
    """Result of executing a remote SSH command on a single host."""

    host: str
    rc: int
    elapsed_sec: float
    stdout: str
    stderr: str
    note: str = ""


def parse_host_spec(spec: str) -> list[str]:
    """Parse comma-separated Pi host specs and inclusive ranges in order.

    Examples:
      - ``"p1-p25"`` -> ``["p1", ..., "p25"]``
      - ``"1-3,10-12"`` -> ``["p1", "p2", "p3", "p10", "p11", "p12"]``
      - ``"p1,p3,11.0.0.45"`` -> ``["p1", "p3", "11.0.0.45"]``
    """
    raw = spec.strip()
    if not raw:
        raise ValueError("Host specification cannot be empty")

    out: list[str] = []
    seen: set[str] = set()

    def _add(host: str) -> None:
        if host not in seen:
            seen.add(host)
            out.append(host)

    for part in raw.split(","):
        tok = part.strip()
        if not tok:
            raise ValueError(f"Empty host entry in specification: {spec!r}")
        if any(ch.isspace() for ch in tok):
            raise ValueError(f"Invalid whitespace in host token: {tok!r}")

        m_pref = _PREFIXED_RANGE_RE.fullmatch(tok)
        if m_pref:
            start, end = int(m_pref.group(1)), int(m_pref.group(2))
            if start <= 0 or end < start:
                raise ValueError(f"Invalid host range {tok!r}: start must be >= 1 and <= end")
            for idx in range(start, end + 1):
                _add(f"p{idx}")
            continue

        m_bare_rng = _BARE_RANGE_RE.fullmatch(tok)
        if m_bare_rng:
            start, end = int(m_bare_rng.group(1)), int(m_bare_rng.group(2))
            if start < 1 or end > 99 or end < start:
                raise ValueError(
                    f"Invalid numeric Pi range {tok!r}: expected 1 <= start <= end <= 99"
                )
            for idx in range(start, end + 1):
                _add(f"p{idx}")
            continue

        m_bare_int = _BARE_INT_RE.fullmatch(tok)
        if m_bare_int:
            val = int(m_bare_int.group(1))
            if val < 1 or val > 99:
                raise ValueError(f"Invalid bare Pi index {tok!r}: expected 1..99")
            _add(f"p{val}")
            continue

        if _MALFORMED_RANGE_RE.fullmatch(tok):
            raise ValueError(f"Malformed host range token: {tok!r}")

        _add(tok)

    if not out:
        raise ValueError("No hosts resolved from specification")
    return out


def build_ssh_command(
    host: str,
    user: str,
    connect_timeout: int,
    remote_cmd: str,
) -> list[str]:
    """Build exact SSH command list preserving ~/.ssh/config Host aliases."""
    return [
        "ssh",
        "-l",
        user,
        "-o",
        "BatchMode=yes",
        "-o",
        "StrictHostKeyChecking=accept-new",
        "-o",
        f"ConnectTimeout={int(connect_timeout)}",
        host,
        remote_cmd,
    ]


def _resolve_remote_command(args: argparse.Namespace, parser: argparse.ArgumentParser) -> str:
    has_cmd = len(args.command) > 0
    if (args.reboot or args.shutdown) and has_cmd:
        parser.error("Cannot specify both positional command and --reboot/--shutdown")
    if not (args.reboot or args.shutdown) and not has_cmd:
        parser.error("Must provide either a positional command or --reboot/--shutdown")

    if args.reboot:
        return (
            "nohup sudo -n sh -c 'sleep 0.3; systemctl reboot' "
            ">/dev/null 2>&1 </dev/null & echo \"REBOOT_SCHEDULED\""
        )
    if args.shutdown:
        return (
            "nohup sudo -n sh -c 'sleep 0.3; systemctl poweroff' "
            ">/dev/null 2>&1 </dev/null & echo \"POWEROFF_SCHEDULED\""
        )
    raw_cmd = " ".join(args.command)
    return f"sudo -n {raw_cmd}" if args.sudo else raw_cmd


def _run_one_host(
    host: str,
    user: str,
    connect_timeout: int,
    timeout_sec: int,
    remote_cmd: str,
) -> HostExecResult:
    cmd = build_ssh_command(host, user, connect_timeout, remote_cmd)
    is_power_cmd = any(
        tok in remote_cmd.lower() for tok in ("reboot", "shutdown", "poweroff")
    )
    t0 = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout_sec,
            check=False,
        )
        elapsed = time.monotonic() - t0
        rc = proc.returncode
        stdout = proc.stdout.strip()
        stderr = proc.stderr.strip()
        note = ""
        stderr_low = stderr.lower()
        if (
            rc == 255
            and is_power_cmd
            and "closed by remote host" in stderr_low
            and not any(err in stderr_low for err in _HARD_NET_ERRS)
        ):
            rc = 0
            note = "(connection closed by remote host on reboot/shutdown)"
            stderr = ""
        return HostExecResult(
            host=host,
            rc=rc,
            elapsed_sec=elapsed,
            stdout=stdout,
            stderr=stderr,
            note=note,
        )
    except subprocess.TimeoutExpired:
        elapsed = time.monotonic() - t0
        return HostExecResult(
            host=host,
            rc=124,
            elapsed_sec=elapsed,
            stdout="",
            stderr=f"command timed out after {timeout_sec}s",
        )


def _format_host_result(res: HostExecResult, host_width: int) -> str:
    tag = "[OK]  " if res.rc == 0 else f"[FAIL rc={res.rc}]"
    header = f"{tag} {res.host:<{host_width}} ({res.elapsed_sec:.2f}s):"
    if res.rc == 0:
        parts = [p for p in (res.stdout, res.note) if p]
        body = "\n".join(parts)
    else:
        parts = [p for p in (res.stderr, res.stdout) if p]
        body = "\n".join(parts)

    lines = body.splitlines() if body else []
    if not lines:
        return f"{header} (no output)"
    if len(lines) == 1:
        return f"{header} {lines[0]}"
    return "\n".join([header] + [f"  {line}" for line in lines])


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Run commands over SSH across Raspberry Pi testbed hosts in parallel."
    )
    parser.add_argument(
        "command",
        nargs="*",
        help="Remote shell command to execute (not allowed with --reboot/--shutdown)",
    )
    parser.add_argument(
        "-H",
        "--hosts",
        default="p1-p25",
        help="Comma-separated hosts/ranges, e.g. p1-p25, 1-3,10-12, p1,11.0.0.45 (default: p1-p25)",
    )
    parser.add_argument(
        "-u",
        "--user",
        default="pi",
        help="SSH login user (default: pi)",
    )
    parser.add_argument(
        "-s",
        "--sudo",
        action="store_true",
        help="Prepend 'sudo -n ' to remote command",
    )
    pwr_group = parser.add_mutually_exclusive_group()
    pwr_group.add_argument(
        "--reboot",
        action="store_true",
        help="Schedule clean detached reboot via 'systemctl reboot'",
    )
    pwr_group.add_argument(
        "--shutdown",
        "--poweroff",
        dest="shutdown",
        action="store_true",
        help="Schedule clean detached poweroff via 'systemctl poweroff'",
    )
    parser.add_argument(
        "-j",
        "--jobs",
        type=int,
        default=25,
        help="Maximum parallel SSH worker threads (default: 25)",
    )
    parser.add_argument(
        "--serial",
        action="store_true",
        help="Run sequentially (equivalent to --jobs 1)",
    )
    parser.add_argument(
        "--connect-timeout",
        type=int,
        default=4,
        help="SSH ConnectTimeout in seconds (default: 4)",
    )
    parser.add_argument(
        "--timeout",
        type=int,
        default=60,
        help="Per-host SSH command timeout in seconds (default: 60)",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print exact SSH commands in host order without executing",
    )
    return parser


def main(argv: Optional[list[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        hosts = parse_host_spec(args.hosts)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    remote_cmd = _resolve_remote_command(args, parser)

    if args.dry_run:
        for host in hosts:
            cmd = build_ssh_command(host, args.user, args.connect_timeout, remote_cmd)
            print(" ".join(shlex.quote(tok) for tok in cmd))
        return 0

    workers = 1 if args.serial else max(1, min(int(args.jobs), len(hosts)))
    t_all = time.monotonic()
    with ThreadPoolExecutor(max_workers=workers) as pool:
        results = list(
            pool.map(
                lambda h: _run_one_host(
                    h, args.user, args.connect_timeout, int(args.timeout), remote_cmd
                ),
                hosts,
            )
        )
    total_elapsed = time.monotonic() - t_all

    host_w = max(4, max(len(h) for h in hosts))
    ok_cnt = 0
    for res in results:
        if res.rc == 0:
            ok_cnt += 1
        print(_format_host_result(res, host_w))

    total = len(results)
    fail_cnt = total - ok_cnt
    print(f"=== Summary: {ok_cnt}/{total} succeeded, {fail_cnt}/{total} failed in {total_elapsed:.2f}s ===")
    return 0 if fail_cnt == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
