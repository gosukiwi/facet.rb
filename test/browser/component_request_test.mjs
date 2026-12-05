import assert from "node:assert/strict";
import { test } from "node:test";
import * as bridge from "../../framework/browser/component_request.mjs";
const { componentRequest } = bridge;

function mount(t) {
  const page = new URL("http://localhost/posts");
  const root = { isConnected: true, baseURI: page.href, ownerDocument: { location: page } };
  const lifetime = new AbortController();
  const deliveries = [];
  const pending = [];

  t.mock.method(globalThis, "fetch", (_url, { signal }) => new Promise(resolve => {
    // Deliver even after abort, as when response body decoding is already in flight.
    pending.push({ signal, finish: text => resolve(Response.json({ text })) });
  }));
  const prepare = componentRequest(root, lifetime.signal, (handler, status, body) => {
    deliveries.push([handler, status, body.text]);
  });
  const dispatch = request => prepare(request)?.launch();
  return {
    deliveries, pending,
    search: text => dispatch({ type: "get", url: "/api/search", handler: "received", query: { q: text } }),
    clear: () => dispatch({ type: "cancel", method: "get" }),
    unmount: () => lifetime.abort(),
  };
}

test("a late reply cannot overwrite newer search results", async t => {
  const ui = mount(t);
  const older = ui.search("ru");
  const newer = ui.search("ruby");
  ui.pending[1].finish("Ruby");
  await newer;
  ui.pending[0].finish("Old");
  await older;
  assert.deepEqual(ui.deliveries, [["received", 200, "Ruby"]]);
  assert.equal(ui.pending[0].signal.aborted, true);
});

for (const action of ["clear", "unmount"]) {
  test(action + " aborts the pending GET and suppresses its late callback", async t => {
    const ui = mount(t);
    const search = ui.search("ruby");
    ui[action]();
    ui.pending[0].finish("Old");
    await search;
    assert.deepEqual(ui.deliveries, []);
    assert.equal(ui.pending[0].signal.aborted, true);
  });
}

test("POST is independent of GET, ignores duplicates, and permits another after a response", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const lifetime = new AbortController();
  const pending = [];
  const deliveries = [];
  t.mock.method(globalThis, "fetch", (url, options) => new Promise(resolve => pending.push({ url, options, resolve })));
  const prepare = componentRequest(root, lifetime.signal, (...args) => deliveries.push(args));
  const dispatch = request => prepare(request)?.launch();
  const first = dispatch({ type: "post", url: "/save", fields: { name: "a b" }, handler: "saved" });
  await dispatch({ type: "post", url: "/duplicate", fields: {}, handler: "saved" });
  const get = dispatch({ type: "get", url: "/find", query: {}, handler: "found" });
  assert.equal(pending.length, 2);
  assert.equal(pending[0].options.method, "POST");
  assert.equal(pending[0].options.headers.Accept, "application/json");
  assert.equal(pending[0].options.redirect, "error");
  assert.equal(pending[0].options.body.toString(), "name=a+b");
  pending[0].resolve(Response.json({ error: "invalid" }, { status: 422 }));
  pending[1].resolve(Response.json({ ok: true }));
  await Promise.all([first, get]);
  assert.deepEqual(deliveries, [["saved", 422, { error: "invalid" }], ["found", 200, { ok: true }]]);
  const next = dispatch({ type: "post", url: "/next", fields: {}, handler: "saved" });
  pending[2].resolve(Response.json({ ok: true }));
  await next;
});

test("POST failures deliver status zero, and unmount suppresses a pending response", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const lifetime = new AbortController();
  const deliveries = [];
  let finish;
  let postSignal;
  t.mock.method(globalThis, "fetch", (_url, options) => new Promise(resolve => { postSignal = options.signal; finish = resolve; }));
  const prepare = componentRequest(root, lifetime.signal, (...args) => deliveries.push(args));
  const dispatch = request => prepare(request)?.launch();
  await dispatch({ type: "post", url: "https://other.example/", fields: {}, handler: "saved" });
  assert.deepEqual(deliveries, [["saved", 0, null]]);
  const post = dispatch({ type: "post", url: "/save", fields: {}, handler: "saved" });
  lifetime.abort();
  assert.equal(postSignal.aborted, true);
  finish(Response.json({ ok: true }));
  await post;
  assert.equal(deliveries.length, 1);
});

test("canceling a GET leaves a pending POST active", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const lifetime = new AbortController();
  const pending = [];
  const deliveries = [];
  t.mock.method(globalThis, "fetch", (_url, options) => new Promise(resolve => pending.push({ options, resolve })));
  const prepare = componentRequest(root, lifetime.signal, (...args) => deliveries.push(args));
  const dispatch = request => prepare(request)?.launch();
  const post = dispatch({ type: "post", url: "/save", fields: {}, handler: "saved" });
  const get = dispatch({ type: "get", url: "/search", query: {}, handler: "found" });
  await dispatch({ type: "cancel", method: "get" });
  assert.equal(pending[0].options.signal.aborted, false);
  assert.equal(pending[1].options.signal.aborted, true);
  pending[0].resolve(Response.json({ ok: true }));
  pending[1].resolve(Response.json({ old: true }));
  await Promise.all([post, get]);
  assert.deepEqual(deliveries, [["saved", 200, { ok: true }]]);
});


test("a rejected POST reports failure once without replay", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const deliveries = [];
  let calls = 0;
  t.mock.method(console, "error", () => {});
  t.mock.method(globalThis, "fetch", () => { calls++; return Promise.reject(new Error("network failure")); });
  const prepare = componentRequest(root, new AbortController().signal, (...args) => deliveries.push(args));
  const dispatch = request => prepare(request)?.launch();
  await dispatch({ type: "post", url: "/save", fields: {}, handler: "saved" });
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(deliveries, [["saved", 0, null]]);
  assert.equal(calls, 1);
});

test("a synchronous GET failure cannot replace a POST queued in the same turn", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const sent = [];
  t.mock.method(globalThis, "fetch", (url) => { sent.push(url.pathname); return Promise.resolve(Response.json({ ok: true })); });
  const prepare = componentRequest(root, new AbortController().signal, handler => {
    if (handler === "failed") dispatch({ type: "post", url: "/competing", fields: {}, handler: "saved" });
  });
  const dispatch = request => prepare(request)?.launch();
  const get = dispatch({ type: "get", url: "https://other.example/", query: {}, handler: "failed" });
  const post = dispatch({ type: "post", url: "/original", fields: {}, handler: "saved" });
  await Promise.all([get, post]);
  assert.deepEqual(sent, ["/original"]);
});

test("non-JSON and malformed JSON POST responses report failure", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const responses = [new Response('{"ok":true}', { status: 422, headers: { "Content-Type": "text/plain" } }), new Response("{", { headers: { "Content-Type": "application/json" } })];
  const deliveries = [];
  t.mock.method(console, "error", () => {});
  t.mock.method(globalThis, "fetch", async () => responses.shift());
  const prepare = componentRequest(root, new AbortController().signal, (...args) => deliveries.push(args));
  const dispatch = request => prepare(request)?.launch();
  await dispatch({ type: "post", url: "/save", fields: {}, handler: "saved" });
  await dispatch({ type: "post", url: "/save", fields: {}, handler: "saved" });
  assert.deepEqual(deliveries, [["saved", 0, null], ["saved", 0, null]]);
});

test("scheduled GET turns invalidate old replies before committing and launch only the newest", async t => {
  const { effectQueue, scheduleTurn } = await import("../../framework/browser/native_event.mjs");
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const pending = [];
  const deliveries = [];
  t.mock.method(globalThis, "fetch", (url, options) => new Promise(resolve => pending.push({ url, signal: options.signal, resolve })));
  const prepare = componentRequest(root, new AbortController().signal, (...args) => deliveries.push(args));
  const get = q => ({ type: "get", url: "/search", query: { q }, handler: "received" });
  const dispatch = request => prepare(request)?.launch();
  const old = dispatch(get("old"));
  const queue = effectQueue(() => true);
  const turn = request => scheduleTurn({ update: () => ({}), event: null, takeFocus: () => "", drainCommands: () => request, enqueue: queue,
    apply: (_result, _focus, launch) => launch?.launch(), prepare });
  turn(get("middle"));
  turn(get("new"));
  pending[0].resolve(Response.json({ text: "old" }));
  await old;
  assert.deepEqual(deliveries, []);
  assert.equal(pending.length, 1);
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(pending.length, 2);
  assert.equal(pending[1].url.searchParams.get("q"), "new");
  pending[1].resolve(Response.json({ text: "new" }));
});

test("a scheduled cancel suppresses an old response before its patch", async t => {
  const { effectQueue, scheduleTurn } = await import("../../framework/browser/native_event.mjs");
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  let finish;
  const deliveries = [];
  t.mock.method(globalThis, "fetch", () => new Promise(resolve => { finish = resolve; }));
  const prepare = componentRequest(root, new AbortController().signal, (...args) => deliveries.push(args));
  const dispatch = request => prepare(request)?.launch();
  const old = dispatch({ type: "get", url: "/search", query: {}, handler: "received" });
  scheduleTurn({ update: () => ({}), event: null, takeFocus: () => "", drainCommands: () => ({ type: "cancel", method: "get" }), enqueue: effectQueue(() => true),
    apply: (_result, _focus, launch) => launch?.launch(), prepare });
  finish(Response.json({ text: "old" }));
  await old;
  assert.deepEqual(deliveries, []);
});

test("a POST prepared while another is pending stays rejected after it completes", async t => {
  const { effectQueue, scheduleTurn } = await import("../../framework/browser/native_event.mjs");
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const pending = [];
  t.mock.method(globalThis, "fetch", (url, options) => new Promise(resolve => pending.push({ url, options, resolve })));
  const prepare = componentRequest(root, new AbortController().signal, () => {});
  const post = url => ({ type: "post", url, fields: {}, handler: "saved" });
  const dispatch = request => prepare(request)?.launch();
  const first = dispatch(post("/first"));
  scheduleTurn({ update: () => ({}), event: null, takeFocus: () => "", drainCommands: () => post("/duplicate"), enqueue: effectQueue(() => true),
    apply: (_result, _focus, launch) => launch?.launch(), prepare });
  pending[0].resolve(Response.json({ ok: true }));
  await first;
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(pending.length, 1);
});

test("named slots reserve independently and cancellation releases queued work", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const pending = [];
  const warnings = [];
  t.mock.method(console, "warn", (...args) => warnings.push(args.join(" ")));
  t.mock.method(globalThis, "fetch", (url, options) => new Promise(resolve => pending.push({ url, options, resolve })));
  const deliveries = [];
  const prepare = componentRequest(root, new AbortController().signal, (...args) => deliveries.push(args));
  const post = (url, slot) => ({ type: "post", url, fields: {}, handler: url, slot });
  const first = prepare(post("/first", "save"));
  assert.equal(prepare({ ...post("/secret", "save"), fields: { private: "payload" } }), undefined);
  assert.equal(prepare({ ...post("/secret2", "save"), fields: { private: "payload2" } }), undefined);
  const other = prepare(post("/other", "default"));
  prepare({ type: "cancel", method: "post", slot: "save" });
  const replacement = prepare(post("/replacement", "save"));
  first.launch();
  const launched = [other.launch(), replacement.launch()];
  assert.deepEqual(pending.map(p => p.url.pathname), ["/other", "/replacement"]);
  assert.equal(warnings.length, 2);
  for (const warning of warnings) {
    assert.match(warning, /save/);
    assert.doesNotMatch(warning, /secret|payload/);
  }
  pending.forEach(p => p.resolve(Response.json({ ok: true })));
  await Promise.all(launched);
  assert.deepEqual(deliveries.map(d => d[0]), ["/other", "/replacement"]);
});

test("GET slots replace independently; targeted POST cancellation and unmount suppress callbacks", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const lifetime = new AbortController();
  const pending = [];
  const deliveries = [];
  t.mock.method(globalThis, "fetch", (url, options) => new Promise(resolve => pending.push({ url, signal: options.signal, resolve })));
  const prepare = componentRequest(root, lifetime.signal, (...args) => deliveries.push(args));
  const get = (url, slot) => prepare({ type: "get", url, slot, query: {}, handler: url }).launch();
  const post = (url, slot) => prepare({ type: "post", url, slot, fields: {}, handler: url }).launch();
  const calls = [get("/old", "search"), get("/unnamed"), get("/named-default", "default"), post("/save", "search"), get("/new", "search")];
  assert.equal(pending[0].signal.aborted, true);
  assert.equal(pending[1].signal.aborted, false);
  assert.equal(pending[2].signal.aborted, false);
  prepare({ type: "cancel", method: "post", slot: "search" });
  assert.equal(pending[3].signal.aborted, true);
  assert.equal(pending[4].signal.aborted, false);
  pending.forEach(p => p.resolve(Response.json({ ok: true })));
  await Promise.all(calls);
  assert.deepEqual(deliveries.map(d => d[0]), ["/unnamed", "/named-default", "/new"]);
  const last = [post("/last", "another"), post("/last-default"), get("/last-get", "another"), get("/last-get-default")];
  lifetime.abort();
  for (const request of pending.slice(5)) {
    assert.equal(request.signal.aborted, true);
    request.resolve(Response.json({ ok: true }));
  }
  await Promise.all(last);
  assert.equal(deliveries.length, 3);
});

test("a failed commit discards reservations without launching or releasing newer requests", async t => {
  const { commitRequests } = bridge;
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const pending = [];
  t.mock.method(globalThis, "fetch", (url, options) => new Promise(resolve => pending.push({ url, options, resolve })));
  const prepare = componentRequest(root, new AbortController().signal, () => {});
  const post = url => ({ type: "post", slot: "save", url, fields: {}, handler: "saved" });
  const get = url => ({ type: "get", slot: "search", url, query: {}, handler: "found" });
  const failedPost = prepare(post("/failed"));
  const oldGet = prepare(get("/old"));
  const oldPost = prepare({ ...post("/old-post"), slot: "other" });
  prepare({ type: "cancel", method: "post", slot: "other" });
  const newPost = prepare({ ...post("/new-post"), slot: "other" });
  const newGet = prepare(get("/new"));
  assert.throws(() => commitRequests(() => { throw new Error("patch failed"); }, [failedPost, oldGet, oldPost]), /patch failed/);
  assert.equal(pending.length, 0);
  const nextPost = prepare(post("/next"));
  assert.ok(nextPost);
  const launched = [nextPost.launch(), newGet.launch(), newPost.launch()];
  assert.deepEqual(pending.map(p => p.url.pathname), ["/next", "/new", "/new-post"]);
  pending.forEach(p => p.resolve(Response.json({ ok: true })));
  await Promise.all(launched);
});
