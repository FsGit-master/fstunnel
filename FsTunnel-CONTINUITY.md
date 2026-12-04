# FsTunnel continuity — 1.1.55

Baseline: FsTunnel 1.1.54. Release: 1.1.55.

## 1.1.55 — integrated transport engine v5.0.0
- Added the user-supplied DaggerConnect v5.0.0 bundle as an internal transport engine, not as a standalone menu.
- Integrated all 13 installer transport choices into the normal FsTunnel advanced-transport path: TCP, WS, WSS, HTTP, HTTPS, Quantum, Quantum+, TUN, XHTTP, XHTTPS, DC6, Quantum Gaming and Nova.
- The standard wizard maps Iran to the outbound Client endpoint and Kharej to the listening Server endpoint. Both peers must use matching transport, profile, pair ID and PSK.
- Engine wrapper, embedded core and compatibility runtime are hash-verified. The private compatibility runtime is installed only when host glibc is too old; system glibc is not replaced.
- Engine paths, config paths and service names are isolated under FsTunnel-specific locations. Configs are private and systemd services receive the network capabilities required by the supported raw/TUN modes, plus service sandboxing.
- Dagger engine service lifecycle is integrated into the regular FsTunnel manage/status flows. No independent engine menu is exposed.
- Removed the old SecureLink module and the bundled legacy Dagger/Quantum v4.3.1 engine from the package. The new v5.0.0 engine provides the replacement transport path.
- Local tests verify archive integrity, wrapper/core/runtime hashes, shell syntax, transport declarations, integration wiring and regression checks.
- Not proven by local tests: real Iran↔foreign connectivity, provider firewall reachability, actual throughput, packet loss, multi-day stability or leak behavior. These require live tests on both VPS peers.

## Retained components
- FsTunnel native core 5.4.1 and its native transport handling.
- EZTunnel, Pengu, GOST multiplexing and IP Spoof components remain separate engines.
- Existing unrelated services are not restarted by packaging checks.
