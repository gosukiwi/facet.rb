# Facet vs. Express HTTP benchmark

Two minimal apps expose the same endpoints. The Facet app compiles with
Spinel. The Express app runs on Node.js. Requests go over IPv4 localhost.

| Workload | Request | Success response |
| --- | --- | --- |
| Hello | `GET /hello` | 200 and `hello\n` |
| SQLite write | `POST /writes` with a URL-encoded 64-byte value | 201 and `saved\n` after committing an insert |

## Run it

Use Node.js 24+, CRuby 3.4+ for the checkout CLI, and the
[pinned Spinel toolchain](../../README.md#install-the-cli). Node's built-in
SQLite driver runs the Express fixture and verifies the benchmark databases.

```sh
cd benchmarks/http
npm ci
npm run build:facet
npm run benchmark -- --output /tmp/facet-express.json
```

The default runs three rounds at 1, 8, 32, and 64 concurrent requests. Each
trial starts a fresh server on a free port with a new database, warms up for
one second, then sends requests for three seconds and waits for in-flight
requests to finish. One client worker keeps one request in flight. Request
latency includes opening the socket and reading the full response. Pass
`--concurrency 1,8 --rounds 1 --warmup 0.25 --seconds 0.5` for a short run.
The runner exits with an error if any response or database check fails.

## What is matched

- Both servers run one process and skip per-request logging. Facet uses a
  release build. The client opens a fresh HTTP/1.1 connection
  for every request in the default `--connection close` mode. The driver asks
  both servers to close those connections. For the keep-alive follow-up, pass
  `--connection reuse`. Each worker then sends requests in order over one
  socket until reaching the server's 1,000-request cap. The runner records
  how many connections it opened. It resets completed sockets when done
  to keep localhost trials from exhausting macOS's temporary TCP ports.
- Both use one prepared insert on one SQLite connection and commit each
  request separately. The current fixtures use WAL, `synchronous = FULL`,
  `checkpoint_fullfsync = ON`, and `auto_vacuum = NONE` on both servers.
  The client sends the same form body to both servers. An independent SQLite
  connection checks that the row count and payload match every successful
  write, including warm-up. Each database lives in a temporary directory.
- The runner alternates which server goes first by round. Build time, process
  startup, database setup, warm-up and row verification are outside the timed
  window. The timer includes the final in-flight responses.
- The machine runs both the load generator and the server. Client CPU use is
  recorded in each trial as a percentage of one logical CPU. This is a
  local HTTP comparison of two small fixtures. A deployment with remote
  clients, persistent connections, or full app routes can have different results.

The historical measurements below used each SQLite build's default
`checkpoint_fullfsync` and `auto_vacuum` settings. See the provider comparison
for the explicitly matched settings.

## Original connection-close results

Measured on an Apple A18 Pro with six logical CPUs, macOS 26.7.3, Node v24.14.1, Express 5.3.0, and Spinel 2026.11.29 (355f03cb). The Facet runtime was built from `1458bcf`. Facet used system SQLite 3.51.0. Node bundled SQLite 3.51.2. The SQLite versions differ, so the write numbers include both the framework and database driver differences.

Values are medians across three trials. The p95 column is the median of the three p95 values.

| Workload | In flight | Facet req/s | Express req/s | Facet p95 | Express p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Hello | 1 | 13,123 | 11,478 | 0.10 ms | 0.12 ms |
| Hello | 8 | 19,479 | 17,624 | 0.47 ms | 0.64 ms |
| Hello | 32 | 22,212 | 19,688 | 1.84 ms | 2.05 ms |
| Hello | 64 | 23,482 | 20,356 | 3.32 ms | 4.10 ms |
| SQLite write | 1 | 8,434 | 8,065 | 0.16 ms | 0.16 ms |
| SQLite write | 8 | 11,736 | 10,942 | 0.94 ms | 1.01 ms |
| SQLite write | 32 | 11,933 | 11,263 | 3.64 ms | 3.67 ms |
| SQLite write | 64 | 12,156 | 11,022 | 7.17 ms | 7.67 ms |

Facet processed 11,736 writes/s at eight in flight and 12,156 at 64. Express processed 10,942 and 11,022. The median p95 rose on both as more requests competed for the same writer. All 48 trials passed the HTTP and database checks. The per-trial results include warm-up counts and client CPU use. [Raw measurements](results/apple-a18-pro.json)


## HTTP keep-alive follow-up

The same machine and versions ran both modes with the new Facet server.
Each table entry is the median of three trials with 0.20 s of warm-up and
0.65 s of measured traffic. A longer fresh-connection run hit macOS
`ENOBUFS`, so both modes use the same shorter windows below.

```sh
npm run benchmark -- --connection close --concurrency 1,8,64 --rounds 3 --warmup 0.20 --seconds 0.65
npm run benchmark -- --connection reuse --concurrency 1,8,64 --rounds 3 --warmup 0.20 --seconds 0.65
```

| Connection | Workload | In flight | Facet req/s | Express req/s | Facet p95 | Express p95 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Fresh | Hello | 1 | 14,499 | 11,930 | 0.09 ms | 0.11 ms |
| Fresh | Hello | 8 | 21,623 | 18,123 | 0.49 ms | 0.65 ms |
| Fresh | Hello | 64 | 23,697 | 19,421 | 3.39 ms | 4.59 ms |
| Fresh | SQLite write | 1 | 7,936 | 7,866 | 0.15 ms | 0.16 ms |
| Fresh | SQLite write | 8 | 11,098 | 11,156 | 0.88 ms | 0.97 ms |
| Fresh | SQLite write | 64 | 10,675 | 10,949 | 9.49 ms | 7.10 ms |
| Reused | Hello | 1 | 32,083 | 27,483 | 0.05 ms | 0.06 ms |
| Reused | Hello | 8 | 53,095 | 39,889 | 0.24 ms | 0.35 ms |
| Reused | Hello | 64 | 49,517 | 46,913 | 2.32 ms | 2.27 ms |
| Reused | SQLite write | 1 | 11,772 | 12,861 | 0.11 ms | 0.11 ms |
| Reused | SQLite write | 8 | 14,187 | 15,674 | 0.95 ms | 0.90 ms |
| Reused | SQLite write | 64 | 2,500 | 15,300 | 6.71 ms | 5.60 ms |

At 64 in flight, reusing connections gave Facet 2.09× the plain-response
throughput of fresh connections. The short reused SQLite trials were
sensitive to stalls. Facet's individual rates ranged from 2,456 to 12,878
writes/s, and both servers had at least one write trial with p99 above
400 ms. The two SQLite drivers still use one synchronous writer each.

All 72 trials passed the HTTP and database checks. The measured reuse trials
sent 328,584 requests to Facet over 631 connections.
[Fresh-connection data](results/keepalive-close-apple-a18-pro.json) ·
[Keep-alive data](results/keepalive-reuse-apple-a18-pro.json)

### Longer reused-connection trials at 64 in flight

Three more trials per workload and server used a 0.75 s warm-up and a
3 s measurement window on the same machine.

```sh
npm run benchmark -- --connection reuse --concurrency 64 --rounds 3 --warmup 0.75 --seconds 3
```

| Workload | Facet req/s | Express req/s | Facet p95 | Express p95 |
| --- | ---: | ---: | ---: | ---: |
| Hello | 55,496 | 50,390 | 2.17 ms | 2.02 ms |
| SQLite write | 17,394 | 17,369 | 5.01 ms | 4.35 ms |

The longer write medians were close. Facet's three write trials ranged
from 8,996 to 18,720 writes/s, and one had a p99 of 55.87 ms. A single
throughput number hides the variation at this concurrency. All 12 trials
passed the HTTP and database checks. [Longer-run data](results/keepalive-reuse-64-longer-apple-a18-pro.json)


## SQLite provider comparison on macOS

Apple's SQLite 3.51.0 reports `DEFAULT_CKPTFULLFSYNC` and starts with
`checkpoint_fullfsync = 1`. Node v24.14.1's SQLite 3.51.2 starts with that
flag off. `synchronous = FULL` controls when SQLite syncs, while
`checkpoint_fullfsync` controls whether it requests `F_FULLFSYNC` during
checkpoints on macOS. The earlier results matched the first setting and
left the second to each build's default. [SQLite checkpoint PRAGMA](https://www.sqlite.org/pragma.html#pragma_checkpoint_fullfsync)

Timing calls around the prepared statement found 30 Facet writes above 10 ms
across two instrumented trials with automatic checkpoints. The slowest call
took 1.14 s. Disabling automatic checkpoints in two disposable trials removed
those long calls. That was a diagnostic test. It leaves routine checkpoints
unscheduled, so the WAL can grow. A second connection running passive
checkpoints still produced a 645 ms checkpoint that overlapped a 692 ms
writer call. [SQLite WAL checkpoints](https://sqlite.org/wal.html)

The current benchmark preserves durable per-request commits and enables the
same checkpoint setting on both servers. It compares the same optimized Facet
code linked against Apple's SQLite and against stock SQLite 3.51.2. The
optional stock build uses a pinned source archive and the normal Facet build
with the archive directory on the compiler's library search path. The
ordinary build still uses the system library.

```sh
npm run build:facet
cp facet/build/server build/facet-system
sqlite_lib=$(./build-stock-sqlite)
LIBRARY_PATH="$sqlite_lib" npm run build:facet
cp facet/build/server build/facet-stock
cp build/facet-system facet/build/server
npm run benchmark -- --compare-facet build/facet-stock --connection reuse \
  --concurrency 8,64 --rounds 3 --warmup 0.4 --seconds 2
```

The runner labels the stock binary `comparison`. Supply a previous Facet
executable with the same flag for a before-and-after HTTP run. With three
servers, their order rotates each round.

On the same Apple A18 Pro, each value is the median requests/s from three
trials. Facet's stock build and Express both used SQLite 3.51.2. The system
build used Apple's SQLite 3.51.0. These are local measurements on one machine.

| Workload | In flight | System SQLite Facet | Stock SQLite Facet | Express |
| --- | ---: | ---: | ---: | ---: |
| Hello | 8 | 57,442 | 57,394 | 45,306 |
| Hello | 64 | 58,359 | 58,650 | 49,318 |
| SQLite write | 8 | 8,167 | 16,644 | 15,114 |
| SQLite write | 64 | 3,574 | 16,818 | 14,864 |

At 64 in flight, the optimized system build handled 18% more
plain responses per second than Express. In a separate rotating run, the
same plain workload went from 54,911 replies/s before the request-path
changes to 60,597 after them. [Before-and-after HTTP measurements](results/http-request-path-macos-arm64.json)

The stock build handled 13% more writes/s than Express at 64 in flight.
Individual stock trials ranged from 16,152 to 17,421
writes/s. The system build ranged from 3,305 to 3,899.
This comparison isolates the choice of SQLite build inside Facet. It does
not identify which upstream or Apple-specific SQLite implementation detail
accounts for the remaining difference.

All 36 trials passed the HTTP and database checks. [Raw measurements](results/sqlite-provider-macos-arm64.json)
