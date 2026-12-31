<p align="center">
  <img src="assets/logo.svg" alt="NakedWebTransport logo" width="128" height="128" />
</p>

# NakedWebTransport (`nakedinfra/nakedwebtransport`)

**Bare-metal, zero-OS, SPARK-safe WebTransport over HTTP/3** built on [NakedQUIC](https://github.com/nakedinfra/nakedquic) and [NakedCore](https://github.com/nakedinfra/nakedcore).

API semantics and session/stream lifecycle take reference from [webtransport4j](https://github.com/webtransport4j/webtransport4j) and `draft-ietf-webtrans-http3`.

## Architecture

```text
Client <--QUIC / HTTP/3 / WebTransport (UDP :443)--> [ NakedWebTransport ]
                                                     [     NakedQUIC     ]
                                                     [     NakedCore     ]
```

No OS. No proxy hop required. No heap allocations.

- **`src/nakedwt_wire.{ads,adb}`** — `SPARK_Mode => On`, `Pure` codec for RFC 9000 VarInts, RFC 9297 HTTP Datagrams (quarter-stream-ID), HTTP/3 WebTransport `SETTINGS`, `WT_UNI_STREAM` / `WT_BIDI` signals, and `draft-ietf-webtrans-http3` capsules (`CLOSE_WEBTRANSPORT_SESSION`, `DRAIN_WEBTRANSPORT_SESSION`, `WT_MAX_DATA`, etc.).
- **`src/nakedwt_session.{ads,adb}`** — Dynamic per-session supervisor backed by `NakedCore.Memory.Chunk_Slab` (`0 B` idle, grows on demand, RFC 9218 priority, isolated close, generation-tagged handles, automatic chunk reclaim).
- **`guest/`** — `NakedHyper` `Guest ABI v1` freestanding ELF64 entry stubs (`x86_64` & `aarch64`).

## Build & Verify

```bash
ln -s /path/to/nakedcore vendor/nakedcore
ln -s /path/to/nakedquic vendor/nakedquic
gprbuild -P nakedwt.gpr -p
./build/bin/test_nakedwt
```

## License

Apache-2.0
