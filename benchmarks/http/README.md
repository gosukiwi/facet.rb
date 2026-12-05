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
  for every request. Facet closes connections after a response, so the driver
  also tells Express to close them. After reading the full response, the
  driver resets the socket. This prevents localhost trials from using up
  macOS's temporary TCP ports while closed connections wait to expire.
  Express normally also supports persistent connections.
- Both use one prepared insert on one SQLite connection and commit each
  request separately. Both use WAL mode and `synchronous = FULL`.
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

## Results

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
