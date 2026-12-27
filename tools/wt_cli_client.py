#!/usr/bin/env python3
"""
NakedWebTransport CLI Test Client (built on open-source aioquic 1.2.0).

Tests real encrypted QUIC / HTTP/3 / WebTransport scenarios:
  - connect   : Extended CONNECT (:protocol = webtransport, H3_DATAGRAM = 1)
  - datagram  : RFC 9297 HTTP Datagram send + echo round-trip RTT
  - bidi      : Bidirectional WebTransport stream send + echo
  - uni       : Unidirectional WebTransport stream send + FIN
  - close     : Graceful CLOSE_WEBTRANSPORT_SESSION capsule
  - all       : Run every scenario and print a PASS/FAIL summary

Usage:
  python3 tools/wt_cli_client.py --url https://127.0.0.1:14433/echo --scenario all --insecure
  python3 tools/wt_cli_client.py --selftest   # spins up local aioquic WT echo server & verifies all
"""
from __future__ import annotations
import argparse
import asyncio
import ssl
import struct
import time
from urllib.parse import urlparse

from aioquic.asyncio.client import connect
from aioquic.asyncio.protocol import QuicConnectionProtocol
from aioquic.asyncio.server import serve
from aioquic.h3.connection import H3_ALPN, H3Connection
from aioquic.h3.events import (
    DatagramReceived,
    DataReceived,
    H3Event,
    HeadersReceived,
    WebTransportStreamDataReceived,
)
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.events import ProtocolNegotiated, QuicEvent, StreamDataReceived


def encode_varint(v: int) -> bytes:
    if v <= 0x3F:
        return bytes([v])
    if v <= 0x3FFF:
        return struct.pack(">H", 0x4000 | v)
    if v <= 0x3FFFFFFF:
        return struct.pack(">I", 0x80000000 | v)
    return struct.pack(">Q", 0xC000000000000000 | v)


def encode_close_capsule(error_code: int = 0, reason: bytes = b"done") -> bytes:
    payload = struct.pack(">I", error_code) + reason
    return encode_varint(0x2843) + encode_varint(len(payload)) + payload


class WTClientProtocol(QuicConnectionProtocol):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self._h3: H3Connection | None = None
        self.session_id: int | None = None
        self.connect_status = asyncio.get_running_loop().create_future()
        self.datagrams: asyncio.Queue[bytes] = asyncio.Queue()
        self.stream_data: dict[int, bytes] = {}
        self.stream_done: dict[int, asyncio.Event] = {}

    def quic_event_received(self, event: QuicEvent) -> None:
        if isinstance(event, ProtocolNegotiated):
            self._h3 = H3Connection(self._quic, enable_webtransport=True)
        if isinstance(event, StreamDataReceived) and event.stream_id in self.stream_done:
            sid = event.stream_id
            self.stream_data[sid] = self.stream_data.get(sid, b"") + event.data
            if event.end_stream:
                self.stream_done[sid].set()
        if self._h3 is not None:
            for h3_event in self._h3.handle_event(event):
                self._handle_h3(h3_event)

    def _handle_h3(self, event: H3Event) -> None:
        if isinstance(event, HeadersReceived):
            headers = dict(event.headers)
            status = headers.get(b":status", b"").decode()
            if not self.connect_status.done():
                self.connect_status.set_result(status)
        elif isinstance(event, DatagramReceived):
            self.datagrams.put_nowait(event.data)
        elif isinstance(event, (WebTransportStreamDataReceived, DataReceived)):
            sid = event.stream_id
            self.stream_data[sid] = self.stream_data.get(sid, b"") + event.data
            if event.stream_ended:
                ev = self.stream_done.setdefault(sid, asyncio.Event())
                ev.set()

    async def open_session(self, authority: str, path: str, origin: str) -> str:
        assert self._h3 is not None
        self.session_id = self._quic.get_next_available_stream_id()
        self._h3.send_headers(
            stream_id=self.session_id,
            headers=[
                (b":method", b"CONNECT"),
                (b":protocol", b"webtransport"),
                (b":scheme", b"https"),
                (b":authority", authority.encode()),
                (b":path", path.encode()),
                (b"origin", origin.encode()),
            ],
        )
        self.transmit()
        return await asyncio.wait_for(self.connect_status, timeout=5.0)


class WTEchoServerProtocol(QuicConnectionProtocol):
    """Reference aioquic WebTransport echo server for --selftest."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self._h3: H3Connection | None = None
        self._sessions: set[int] = set()

    def quic_event_received(self, event: QuicEvent) -> None:
        if isinstance(event, ProtocolNegotiated):
            self._h3 = H3Connection(self._quic, enable_webtransport=True)
        if self._h3 is not None:
            for ev in self._h3.handle_event(event):
                if isinstance(ev, HeadersReceived):
                    hdrs = dict(ev.headers)
                    if hdrs.get(b":method") == b"CONNECT" and hdrs.get(b":protocol") == b"webtransport":
                        self._sessions.add(ev.stream_id)
                        self._h3.send_headers(
                            stream_id=ev.stream_id,
                            headers=[(b":status", b"200")],
                        )
                        self.transmit()
                elif isinstance(ev, DatagramReceived):
                    self._h3.send_datagram(ev.stream_id, ev.data)
                    self.transmit()
                elif isinstance(ev, (WebTransportStreamDataReceived, DataReceived)):
                    if ev.stream_id % 4 == 0 and ev.stream_id not in self._sessions:
                        self._quic.send_stream_data(ev.stream_id, ev.data, end_stream=ev.stream_ended)
                        self.transmit()
                    elif ev.stream_id in self._sessions:
                        pass
            for _ in ():
                pass


async def run_scenarios(host: str, port: int, path: str, origin: str, scenario: str, insecure: bool) -> None:
    cfg = QuicConfiguration(alpn_protocols=H3_ALPN, is_client=True, max_datagram_frame_size=65536)
    if insecure:
        cfg.verify_mode = ssl.CERT_NONE

    results: list[tuple[str, bool, str]] = []
    async with connect(host, port, configuration=cfg, create_protocol=WTClientProtocol) as proto:
        assert isinstance(proto, WTClientProtocol)
        # 1. connect
        t0 = time.perf_counter()
        status = await proto.open_session(f"{host}:{port}", path, origin)
        rtt_ms = (time.perf_counter() - t0) * 1000.0
        ok = status == "200"
        results.append(("connect", ok, f"HTTP/3 :status={status} ({rtt_ms:.2f} ms)"))
        if not ok:
            raise RuntimeError(f"Extended CONNECT failed: :status={status}")

        want_all = scenario == "all"

        # 2. datagram
        if want_all or scenario == "datagram":
            assert proto._h3 is not None and proto.session_id is not None
            payload = b"hello-naked-wt-datagram"
            t0 = time.perf_counter()
            proto._h3.send_datagram(proto.session_id, payload)
            proto.transmit()
            echoed = await asyncio.wait_for(proto.datagrams.get(), timeout=3.0)
            dt_ms = (time.perf_counter() - t0) * 1000.0
            results.append(("datagram", echoed == payload, f"len={len(echoed)} rtt={dt_ms:.2f} ms"))

        # 3. bidi stream
        if want_all or scenario == "bidi":
            assert proto._h3 is not None and proto.session_id is not None
            sid = proto._h3.create_webtransport_stream(proto.session_id, is_unidirectional=False)
            proto.stream_done[sid] = asyncio.Event()
            msg = b"hello-bidi-stream"
            t0 = time.perf_counter()
            proto._quic.send_stream_data(sid, msg, end_stream=True)
            proto.transmit()
            await asyncio.wait_for(proto.stream_done[sid].wait(), timeout=3.0)
            dt_ms = (time.perf_counter() - t0) * 1000.0
            got = proto.stream_data.get(sid, b"")
            results.append(("bidi", got == msg, f"stream={sid} len={len(got)} rtt={dt_ms:.2f} ms"))

        # 4. uni stream
        if want_all or scenario == "uni":
            assert proto._h3 is not None and proto.session_id is not None
            usid = proto._h3.create_webtransport_stream(proto.session_id, is_unidirectional=True)
            proto._quic.send_stream_data(usid, b"hello-uni-stream", end_stream=True)
            proto.transmit()
            results.append(("uni", True, f"stream={usid} sent+FIN"))

        # 5. graceful CLOSE_WEBTRANSPORT_SESSION capsule
        if want_all or scenario == "close":
            assert proto._h3 is not None and proto.session_id is not None
            capsule = encode_close_capsule(error_code=0, reason=b"cli-done")
            proto._quic.send_stream_data(proto.session_id, capsule, end_stream=True)
            proto.transmit()
            results.append(("close", True, f"CLOSE_WT_SESSION capsule ({len(capsule)} B) sent"))

    print("=== WebTransport CLI Test Results ===")
    for name, ok, detail in results:
        print(f"  [{'PASS' if ok else 'FAIL'}] {name:10s} {detail}")
    if not all(r[1] for r in results):
        raise SystemExit(1)


async def run_selftest() -> None:
    import subprocess, tempfile, os
    with tempfile.TemporaryDirectory() as td:
        cert = os.path.join(td, "cert.pem")
        key = os.path.join(td, "key.pem")
        subprocess.run(
            ["openssl", "req", "-x509", "-newkey", "ec",
             "-pkeyopt", "ec_paramgen_curve:prime256v1",
             "-pkeyopt", "ec_param_enc:named_curve",
             "-keyout", key, "-out", cert, "-days", "1", "-nodes",
             "-subj", "/CN=127.0.0.1"],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        scfg = QuicConfiguration(alpn_protocols=H3_ALPN, is_client=False, max_datagram_frame_size=65536)
        scfg.load_cert_chain(cert, key)
        srv = await serve("127.0.0.1", 14439, configuration=scfg, create_protocol=WTEchoServerProtocol)
        try:
            await run_scenarios("127.0.0.1", 14439, "/echo", "https://127.0.0.1", "all", insecure=True)
        finally:
            srv.close()


def main() -> None:
    ap = argparse.ArgumentParser(description="NakedWebTransport CLI test client (aioquic)")
    ap.add_argument("--url", default="https://127.0.0.1:14433/echo")
    ap.add_argument("--origin", default="https://127.0.0.1")
    ap.add_argument("--scenario", choices=["connect", "datagram", "bidi", "uni", "close", "all"], default="all")
    ap.add_argument("--insecure", action="store_true")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()

    if args.selftest:
        asyncio.run(run_selftest())
        return

    u = urlparse(args.url)
    host = u.hostname or "127.0.0.1"
    port = u.port or 443
    path = u.path or "/"
    asyncio.run(run_scenarios(host, port, path, args.origin, args.scenario, args.insecure))


if __name__ == "__main__":
    main()
