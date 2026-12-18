#!/usr/bin/env python3
"""UDP :9105 JSON control client and CLI for the host USRP B210 AWGN generator."""

from __future__ import annotations

import argparse
import json
import socket
import sys
from typing import Any


class B210AwgnError(RuntimeError):
    """Raised when UDP communication fails or the B210 server returns ok=false."""


class B210AwgnClient:
    """Thread-safe-per-instance UDP JSON client for ``b210_awgn_generator``."""

    def __init__(
        self,
        host: str = "127.0.0.1",
        port: int = 9105,
        timeout_sec: float = 1.5,
    ) -> None:
        if port <= 0 or port > 65535:
            raise ValueError(f"port must be in [1, 65535], got {port}")
        if timeout_sec <= 0.0:
            raise ValueError(f"timeout_sec must be > 0, got {timeout_sec}")
        self.host = host
        self.port = int(port)
        self.timeout_sec = float(timeout_sec)
        self._sock: socket.socket | None = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self._sock.settimeout(self.timeout_sec)

    def __enter__(self) -> B210AwgnClient:
        return self

    def __exit__(self, exc_type: Any, exc_val: Any, exc_tb: Any) -> None:
        self.close()

    def close(self) -> None:
        """Close the underlying UDP socket cleanly."""
        if self._sock is not None:
            try:
                self._sock.close()
            finally:
                self._sock = None

    def request(self, payload: dict[str, Any]) -> dict[str, Any]:
        """Send one JSON command object over UDP and validate the JSON response."""
        if self._sock is None:
            raise B210AwgnError("B210AwgnClient socket is already closed")
        encoded = json.dumps(payload, separators=(",", ":")).encode("utf-8")
        try:
            self._sock.sendto(encoded, (self.host, self.port))
            raw, _ = self._sock.recvfrom(8192)
        except TimeoutError as exc:
            raise B210AwgnError(
                f"UDP request timed out after {self.timeout_sec:.2f}s to {self.host}:{self.port}"
            ) from exc
        except OSError as exc:
            raise B210AwgnError(
                f"UDP transport error talking to {self.host}:{self.port}: {exc}"
            ) from exc

        try:
            resp = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise B210AwgnError(f"Malformed JSON reply from B210 server: {exc}") from exc

        if not isinstance(resp, dict):
            raise B210AwgnError(f"Expected JSON object reply, got {type(resp).__name__}")
        if resp.get("ok") is not True:
            err = resp.get("error") or f"command {payload.get('cmd', '?')!r} failed"
            raise B210AwgnError(str(err))
        return resp

    def set_params(
        self,
        *,
        mode: str | None = None,
        channel: int | None = None,
        wifi_channel: int | None = None,
        freq_hz: float | None = None,
        gain_db: float | None = None,
        tx_gain_db: float | None = None,
        rms_dbfs: float | None = None,
        duty_pct: float | None = None,
        period_ms: float | None = None,
        mean_on_ms: float | None = None,
        mean_off_ms: float | None = None,
        muted: bool | None = None,
        lease_ms: int | None = None,
        seed: int | None = None,
    ) -> dict[str, Any]:
        """Send a partial or full ``set`` configuration update."""
        payload: dict[str, Any] = {"cmd": "set"}
        optional_fields: dict[str, Any] = {
            "mode": mode,
            "channel": channel,
            "wifi_channel": wifi_channel,
            "freq_hz": freq_hz,
            "gain_db": gain_db,
            "tx_gain_db": tx_gain_db,
            "rms_dbfs": rms_dbfs,
            "duty_pct": duty_pct,
            "period_ms": period_ms,
            "mean_on_ms": mean_on_ms,
            "mean_off_ms": mean_off_ms,
            "muted": muted,
            "lease_ms": lease_ms,
            "seed": seed,
        }
        for key, val in optional_fields.items():
            if val is not None:
                payload[key] = val
        return self.request(payload)

    def mute(self) -> dict[str, Any]:
        """Immediately mute TX output (0 dB gain, zero samples emitted)."""
        return self.request({"cmd": "mute"})

    def unmute(self, *, lease_ms: int | None = None) -> dict[str, Any]:
        """Clear mute latch and optionally refresh dead-man lease_ms."""
        payload: dict[str, Any] = {"cmd": "unmute"}
        if lease_ms is not None:
            payload["lease_ms"] = int(lease_ms)
        return self.request(payload)

    def status(self) -> dict[str, Any]:
        """Query current generator parameters and UHD/burst telemetry counters."""
        return self.request({"cmd": "status"})

    def reset_stats(self) -> dict[str, Any]:
        """Reset runtime burst/sample/async telemetry counters."""
        return self.request({"cmd": "reset_stats"})

    def stop(self) -> dict[str, Any]:
        """Gracefully hard-mute and terminate the remote B210 AWGN daemon."""
        return self.request({"cmd": "stop"})


def build_arg_parser() -> argparse.ArgumentParser:
    """Create the CLI argument parser for ``b210_awgn_client``."""
    parser = argparse.ArgumentParser(
        description="UDP :9105 JSON control client for b210_awgn_generator."
    )
    parser.add_argument("--host", default="127.0.0.1", help="Generator control IP (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=9105, help="Generator control UDP port (default: 9105)")
    parser.add_argument("--timeout", type=float, default=1.5, help="UDP socket timeout in sec (default: 1.5)")

    sub = parser.add_subparsers(dest="subcmd", required=True)
    sub.add_parser("status", help="Query current B210 AWGN generator status")
    sub.add_parser("mute", help="Mute RF output immediately")

    p_unmute = sub.add_parser("unmute", help="Resume active waveform output")
    p_unmute.add_argument("--lease-ms", type=int, default=None, help="Optional watchdog lease refresh in ms")

    sub.add_parser("reset-stats", help="Reset telemetry counters")
    sub.add_parser("stop", help="Hard-mute and stop the B210 AWGN generator")

    p_set = sub.add_parser("set", help="Update waveform/RF parameters")
    p_set.add_argument("--mode", choices=["off", "ctmc", "periodic", "continuous"], default=None)
    p_set.add_argument("--channel", type=int, default=None)
    p_set.add_argument("--freq-hz", type=float, default=None)
    p_set.add_argument("--gain-db", type=float, default=None)
    p_set.add_argument("--rms-dbfs", type=float, default=None)
    p_set.add_argument("--duty-pct", type=float, default=None)
    p_set.add_argument("--period-ms", type=float, default=None)
    p_set.add_argument("--mean-on-ms", type=float, default=None)
    p_set.add_argument("--mean-off-ms", type=float, default=None)
    p_set.add_argument("--lease-ms", type=int, default=None)
    p_set.add_argument("--seed", type=int, default=None)
    muted_grp = p_set.add_mutually_exclusive_group()
    muted_grp.add_argument("--muted", action="store_true", default=None)
    muted_grp.add_argument("--unmuted", action="store_false", dest="muted", default=None)
    return parser


def main(argv: list[str] | None = None) -> int:
    """CLI entrypoint printing pretty JSON replies and returning 0 on success."""
    args = build_arg_parser().parse_args(argv)
    try:
        with B210AwgnClient(host=args.host, port=args.port, timeout_sec=args.timeout) as cli:
            if args.subcmd == "status":
                resp = cli.status()
            elif args.subcmd == "mute":
                resp = cli.mute()
            elif args.subcmd == "unmute":
                resp = cli.unmute(lease_ms=args.lease_ms)
            elif args.subcmd == "reset-stats":
                resp = cli.reset_stats()
            elif args.subcmd == "stop":
                resp = cli.stop()
            elif args.subcmd == "set":
                resp = cli.set_params(
                    mode=args.mode,
                    channel=args.channel,
                    freq_hz=args.freq_hz,
                    gain_db=args.gain_db,
                    rms_dbfs=args.rms_dbfs,
                    duty_pct=args.duty_pct,
                    period_ms=args.period_ms,
                    mean_on_ms=args.mean_on_ms,
                    mean_off_ms=args.mean_off_ms,
                    muted=args.muted,
                    lease_ms=args.lease_ms,
                    seed=args.seed,
                )
            else:
                raise B210AwgnError(f"Unsupported subcommand: {args.subcmd}")
    except B210AwgnError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    print(json.dumps(resp, indent=2, sort_keys=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
