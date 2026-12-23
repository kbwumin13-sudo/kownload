# Anacrolix Torrent source and backport

This Go module comes from [anacrolix/torrent](https://github.com/anacrolix/torrent) and its contributors. The upstream revision is [`ffbaa65d54e7aa189f89ec0854fb031aba9a6a78`](https://github.com/anacrolix/torrent/tree/ffbaa65d54e7aa189f89ec0854fb031aba9a6a78), published as `v1.62.1-0.20261117094750-ffbaa65d54e7`. The upstream Go module sum is `h1:S5mjpko74IQB+j7dJ92O52JrVDw/ykZaS7I1yMkoxYI=`.

The local module incorporates four upstream changes.

- [#1273](https://github.com/anacrolix/torrent/pull/1273) by Finomosec updates announcement row ordering when an infohash becomes busy or idle.
- [#1081](https://github.com/anacrolix/torrent/pull/1081) by Aodi resets announcement state when a torrent is re-added.
- [`f601c604a67778347eeb2fbf7963ea4fb1fc21b2`](https://github.com/anacrolix/torrent/commit/f601c604a67778347eeb2fbf7963ea4fb1fc21b2) makes tracker input updates safe when a dropped torrent has dormant announcement keys.
- [#1275](https://github.com/anacrolix/torrent/pull/1275) by saltglass stops announcing to regular trackers removed by `ModifyTrackers`.

Kownload also limits concurrent regular tracker announces to 32 per client, reserves four slots for first announces and preserves registration order for those requests, cancels in-flight work and retires dormant announcement rows on drop, and preserves a bounded context for the stopped event. The resulting source changes are in `client-tracker-announcer.go` and `torrent.go`, with tests in `client-tracker-announcer_test.go`, `client-tracker-concurrency_test.go` and `client-tracker_test.go`.

Kownload adds a metadata-only outbound dial pause in `torrent.go` for fair rotation of background magnets. Existing peer sessions and file transfers are retained.

Kownload also adjusts the initial request window for sparse swarms in `peerconn.go` and schedules one bounded retry after a productive last source disconnects in `client.go`, `last-source.go` and `torrent.go`.

Payload timing and connected source counts in `peer.go`, `torrent.go` and `payload-activity.go` support local diagnostics.

The module ships under the upstream [Mozilla Public License 2.0](LICENSE). The [webtorrent subdirectory license](webtorrent/LICENSE) preserves its separate MIT notice. This directory in the Kownload Corresponding Source archive contains the exact local module used by the native build. Upstream CI, Git and workspace configuration were omitted.

Kownload's sparse-swarm changes also cover the bounded read-only DHT
lookups in `sparse-dht.go`, pipelined requests in `requesting.go` and
`peerconn.go`, and the quiet-source timer in `last-source.go`.

For magnets, Kownload counts DHT replies and returned peer addresses separately.
When routing replies repeat a single endpoint, it advances two read-only
lookups and rate limits shared table refreshes. User-confirmed additional
trackers are withdrawn on private metadata. See `sparse-dht.go`, `client.go`,
`payload-activity.go`, `t.go` and `torrent.go`.

The quiet-source watchdog in `last-source.go` also distinguishes previously
fast, unresponsive sole peers from slow contributors and respects the retry
cooldown. The matching tests are in `last-source_test.go`.

Kownload 2.0.5 advances two existing read-only DHT retries for empty active magnets. It also retries a proven sole source sooner after a disconnect and retains one delayed retry, subject to the existing pause, tracker and privacy guards.

Kownload 2.0.6 brings existing read-only discovery retries forward for public torrents with no payload or live peers, including magnets whose returned addresses failed. A sole supplier can fill up to 64 standard blocks initially and refill its pipeline before it drains, within the remote request limit.

Kownload also advances the existing metadata search for magnets connected
only to legacy peers without extension support. In small swarms, choked peers
advertising no pieces no longer disable a sole supplier's request window
or prevent reconnecting a proven public source.
