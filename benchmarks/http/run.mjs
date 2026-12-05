import { spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createConnection } from "node:net";
import { arch, cpus, platform, release, tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { DatabaseSync } from "node:sqlite";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: {
    connection: { type: "string", default: "close" },
    "compare-facet": { type: "string" },
    concurrency: { type: "string", default: "1,8,32,64" },
    rounds: { type: "string", default: "3" },
    seconds: { type: "string", default: "3" },
    warmup: { type: "string", default: "1" },
    workload: { type: "string" },
    output: { type: "string" },
  },
});
const reuse = values.connection === "reuse";
if (!reuse && values.connection !== "close") throw new Error("Pass --connection close or reuse");
const concurrencies = values.concurrency.split(",").map(Number);
const rounds = Number(values.rounds);
const seconds = Number(values.seconds);
const warmup = Number(values.warmup);
if (![rounds, ...concurrencies].every((value) => Number.isSafeInteger(value) && value > 0) ||
    ![seconds, warmup].every((value) => Number.isFinite(value) && value > 0)) {
  throw new Error("Pass positive rounds, concurrency levels, seconds, and warmup");
}

const servers = {
  facet: fileURLToPath(new URL("./facet/build/server", import.meta.url)),
  express: fileURLToPath(new URL("./express.mjs", import.meta.url)),
};
if (!existsSync(servers.facet)) throw new Error("Run npm run build:facet first");
if (values["compare-facet"]) {
  servers.comparison = resolve(values["compare-facet"]);
  if (!existsSync(servers.comparison)) throw new Error("Pass a Facet benchmark server to --compare-facet");
}

const writePayload = "a".repeat(64);
const workloads = {
  hello: { path: "/hello", method: "GET", status: 200, expected: "hello\n" },
  writes: {
    path: "/writes", method: "POST", status: 201, expected: "saved\n",
    body: `body=${writePayload}`,
  },
};

const selectedWorkloads = values.workload ? [values.workload] : Object.keys(workloads);
if (!selectedWorkloads.every((name) => Object.hasOwn(workloads, name))) {
  throw new Error("Pass --workload hello or writes");
}


let server;
let workspace;
for (const signal of ["SIGINT", "SIGTERM"]) {
  process.once(signal, () => {
    server?.kill();
    if (workspace) rmSync(workspace, { recursive: true, force: true });
    process.exit(signal === "SIGINT" ? 130 : 143);
  });
}

async function start(kind, database) {
  const args = kind === "express" ? [servers.express, database] : ["0", database];
  const command = kind === "express" ? process.execPath : servers[kind];
  server = spawn(command, args, {
    env: { ...process.env, FACET_ENV: "" },
    stdio: ["ignore", "pipe", "inherit"],
  });

  const child = server;
  const lines = createInterface({ input: child.stdout });
  try {
    return await new Promise((resolve, reject) => {
      let sqlite;
      let checkpointFullfsync;
      const timer = setTimeout(() => finish(new Error(`${kind} did not start`)), 10_000);
      const onError = (error) => finish(error);
      const onExit = (code, signal) => finish(new Error(`${kind} exited before startup (${code ?? signal})`));

      function finish(error, result) {
        clearTimeout(timer);
        child.off("error", onError);
        child.off("exit", onExit);
        if (error) reject(error);
        else resolve(result);
      }

      child.once("error", onError);
      child.once("exit", onExit);
      lines.on("line", (line) => {
        const version = /^SQLite (\S+)$/.exec(line);
        if (version && !version[1].includes("=")) sqlite = version[1];
        const setting = /^SQLite checkpoint_fullfsync=(0|1)$/.exec(line);
        if (setting) checkpointFullfsync = Number(setting[1]);
        const ready = /^(?:Facet\.rb|Express) at (http:\/\/127\.0\.0\.1:\d+)$/.exec(line);
        if (ready) {
          const olderComparison = kind === "comparison" && checkpointFullfsync === undefined;
          if (!sqlite || (!olderComparison && checkpointFullfsync !== 1)) {
            finish(new Error(`${kind} did not report SQLite version and checkpoint_fullfsync=1`));
          } else {
            finish(null, { origin: ready[1], sqlite, checkpointFullfsync });
          }
        }
      });
    });
  } finally {
    lines.close();
  }
}

async function stop() {
  if (!server?.pid || server.exitCode !== null || server.signalCode !== null) return;
  const exited = once(server, "exit");
  server.kill();
  await Promise.race([exited, sleep(2_000, null, { ref: false })]);
  if (server.exitCode === null && server.signalCode === null) {
    server.kill("SIGKILL");
    await exited;
  }
}

function requestBytes(port, workload) {
  const headers = [`${workload.method} ${workload.path} HTTP/1.1`,
    `Host: 127.0.0.1:${port}`, `Connection: ${reuse ? "keep-alive" : "close"}`];
  if (workload.body) {
    headers.push(`Origin: http://127.0.0.1:${port}`,
      "Content-Type: application/x-www-form-urlencoded",
      `Content-Length: ${Buffer.byteLength(workload.body)}`);
  }
  return headers.join("\r\n") + "\r\n\r\n" + (workload.body ?? "");
}

function exchange(client, port, bytes, workload) {
  return new Promise((resolve, reject) => {
    if (!client.socket || client.socket.destroyed || client.socket.readableEnded) {
      client.socket?.destroy();
      client.socket = createConnection({ host: "127.0.0.1", port, allowHalfOpen: true, noDelay: true });
      // A persistent socket may close between requests.
      client.socket.on("error", () => {});
      client.connections++;
    }
    const socket = client.socket;
    let response = "";

    function removeListeners() {
      socket.setTimeout(0);
      socket.off("timeout", onTimeout);
      socket.off("error", fail);
      socket.off("end", onEnd);
      socket.off("data", onData);
      socket.off("close", onEnd);
      socket.off("connect", send);
    }

    function fail(error) {
      removeListeners();
      socket.destroy();
      reject(error);
    }

    const onTimeout = () => fail(new Error("Request timed out"));
    const onEnd = () => fail(new Error("Connection closed before the complete response"));
    const send = () => socket.write(bytes);

    function onData(chunk) {
      response += chunk;
      const boundary = response.indexOf("\r\n\r\n");
      if (boundary < 0) return;
      const headers = response.slice(0, boundary);
      const body = response.slice(boundary + 4);
      const length = /^Content-Length: (\d+)$/im.exec(headers);
      if (!length) return fail(new Error("Missing response Content-Length"));
      if (Buffer.byteLength(body) < Number(length[1])) return;

      const closed = /^Connection: close$/im.test(headers);
      const status = Number(headers.split(" ", 3)[1]);
      removeListeners();
      // Reset completed sockets to avoid exhausting localhost ports.
      if (!reuse || closed) socket.resetAndDestroy();
      if (status === workload.status && body === workload.expected && (reuse || closed)) {
        resolve();
      } else {
        socket.destroy();
        reject(new Error(`Unexpected response ${status}: ${JSON.stringify(body.slice(0, 80))}`));
      }
    }

    socket.setTimeout(5_000);
    socket.once("timeout", onTimeout);
    socket.once("error", fail);
    socket.once("end", onEnd);
    socket.once("close", onEnd);
    socket.setEncoding("utf8");
    socket.on("data", onData);
    if (socket.connecting) socket.once("connect", send);
    else send();
  });
}

async function load(origin, workload, concurrency, duration) {
  const port = Number(new URL(origin).port);
  const bytes = requestBytes(port, workload);
  const cpuStart = process.cpuUsage();
  const start = performance.now();
  const deadline = start + duration * 1000;
  const latencies = [];
  let errors = 0;
  let firstError;
  const clients = Array.from({ length: concurrency }, () => ({ connections: 0 }));
  await Promise.all(clients.map(async (client) => {
    try {
      while (performance.now() < deadline) {
        const sent = performance.now();
        try {
          await exchange(client, port, bytes, workload);
          latencies.push(performance.now() - sent);
        } catch (error) {
          errors++;
          firstError ??= error.message;
        }
      }
    } finally {
      if (client.socket && !client.socket.destroyed) client.socket.resetAndDestroy();
    }
  }));
  const elapsed = (performance.now() - start) / 1000;
  const cpu = process.cpuUsage(cpuStart);
  latencies.sort((a, b) => a - b);
  const quantile = (p) => latencies[Math.ceil(latencies.length * p) - 1] ?? null;
  return {
    requests: latencies.length, connections: clients.reduce((sum, client) => sum + client.connections, 0),
    errors, firstError, elapsed,
    requestsPerSecond: latencies.length / elapsed,
    clientCpuPercent: (cpu.user + cpu.system) / (elapsed * 10_000),
    p50Ms: quantile(0.5), p95Ms: quantile(0.95), p99Ms: quantile(0.99),
  };
}

async function trial(kind, name, concurrency, round) {
  workspace = mkdtempSync(join(tmpdir(), "facet-benchmark-"));
  const database = join(workspace, "writes.sqlite3");
  try {
    const { origin, sqlite, checkpointFullfsync } = await start(kind, database);
    const workload = workloads[name];
    const warmed = await load(origin, workload, concurrency, warmup);
    const measured = await load(origin, workload, concurrency, seconds);
    const reader = new DatabaseSync(database, { readOnly: true });
    let rows;
    let matchingRows;
    try {
      ({ rows, matchingRows } = reader.prepare(
        "SELECT COUNT(*) AS rows, COUNT(CASE WHEN body = ? THEN 1 END) AS matchingRows FROM writes",
      ).get(writePayload));
    } finally {
      reader.close();
    }
    const expectedRows = name === "writes" ? warmed.requests + measured.requests : 0;
    const valid = warmed.requests > 0 && measured.requests > 0 &&
      !warmed.errors && !measured.errors && rows === expectedRows && matchingRows === expectedRows &&
      (!reuse || measured.connections < measured.requests);
    console.error(`${name} c=${concurrency} round=${round} ${kind}: ${measured.requestsPerSecond.toFixed(0)} req/s, ${measured.p95Ms?.toFixed(2)} ms p95${valid ? "" : " (invalid trial)"}`);
    return { kind, workload: name, concurrency, round, sqlite, checkpointFullfsync, warmup: warmed, measured, rows, matchingRows, valid };
  } finally {
    await stop();
    server = undefined;
    rmSync(workspace, { recursive: true, force: true });
    workspace = undefined;
  }
}

const result = {
  machine: { platform: platform(), arch: arch(), kernel: release(), cpu: cpus()[0]?.model, logicalCpus: cpus().length },
  node: process.version,
  express: JSON.parse(readFileSync(new URL("./node_modules/express/package.json", import.meta.url), "utf8")).version,
  measuredAt: new Date().toISOString(),
  settings: { concurrencies, rounds, seconds, warmup, connection: values.connection, journalMode: "wal", synchronous: "full" },
  trials: [],
};
for (let round = 1; round <= rounds; round++) {
  for (const name of selectedWorkloads) {
    for (const concurrency of concurrencies) {
      let order = round % 2 ? ["facet", "express"] : ["express", "facet"];
      if (values["compare-facet"]) {
        const variants = ["comparison", "facet", "express"];
        const offset = (round - 1) % variants.length;
        order = variants.slice(offset).concat(variants.slice(0, offset));
      }
      for (const kind of order) result.trials.push(await trial(kind, name, concurrency, round));
    }
  }
}

const json = JSON.stringify(result, null, 2) + "\n";
if (values.output) writeFileSync(values.output, json);
else process.stdout.write(json);
if (result.trials.some(({ valid }) => !valid)) process.exitCode = 1;
