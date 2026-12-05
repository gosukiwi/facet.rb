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
  const dispatch = componentRequest(root, lifetime.signal, (handler, status, body) => {
    deliveries.push([handler, status, body.text]);
  });
  return {
    deliveries, pending,
    search: text => dispatch({ type: "get", url: "/api/search", handler: "received", query: { q: text } }),
    clear: () => dispatch({ type: "cancel" }),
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
  const dispatch = componentRequest(root, lifetime.signal, (...args) => deliveries.push(args));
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
  const dispatch = componentRequest(root, lifetime.signal, (...args) => deliveries.push(args));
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
  const dispatch = componentRequest(root, lifetime.signal, (...args) => deliveries.push(args));
  const post = dispatch({ type: "post", url: "/save", fields: {}, handler: "saved" });
  const get = dispatch({ type: "get", url: "/search", query: {}, handler: "found" });
  await dispatch({ type: "cancel" });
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
  const dispatch = componentRequest(root, new AbortController().signal, (...args) => deliveries.push(args));
  await dispatch({ type: "post", url: "/save", fields: {}, handler: "saved" });
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(deliveries, [["saved", 0, null]]);
  assert.equal(calls, 1);
});

test("a synchronous GET failure cannot replace a POST queued in the same turn", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const sent = [];
  t.mock.method(globalThis, "fetch", (url) => { sent.push(url.pathname); return Promise.resolve(Response.json({ ok: true })); });
  const dispatch = componentRequest(root, new AbortController().signal, handler => {
    if (handler === "failed") dispatch({ type: "post", url: "/competing", fields: {}, handler: "saved" });
  });
  const get = dispatch({ type: "get", url: "https://other.example/", query: {}, handler: "failed" });
  const post = dispatch({ type: "post", url: "/original", fields: {}, handler: "saved" });
  await Promise.all([get, post]);
  assert.deepEqual(sent, ["/original"]);
});

test("a failed render discards commands before the next turn", () => {
  let staged = "";
  const dispatched = [];
  const drain = () => { const result = staged; staged = ""; return result; };
  const dispatch = command => dispatched.push(command);
  assert.throws(() => bridge.componentTurn(() => {
    staged = "post from failed turn";
    throw new Error("render failed");
  }, drain, dispatch), /render failed/);
  bridge.componentTurn(() => {}, drain, dispatch);
  assert.deepEqual(dispatched, []);
  bridge.componentTurn(() => { staged = "post from successful turn"; }, drain, dispatch);
  assert.deepEqual(dispatched, ["post from successful turn"]);
});

test("non-JSON and malformed JSON POST responses report failure", async t => {
  const root = { isConnected: true, baseURI: "http://localhost/", ownerDocument: { location: new URL("http://localhost/") } };
  const responses = [new Response('{"ok":true}', { status: 422, headers: { "Content-Type": "text/plain" } }), new Response("{", { headers: { "Content-Type": "application/json" } })];
  const deliveries = [];
  t.mock.method(console, "error", () => {});
  t.mock.method(globalThis, "fetch", async () => responses.shift());
  const dispatch = componentRequest(root, new AbortController().signal, (...args) => deliveries.push(args));
  await dispatch({ type: "post", url: "/save", fields: {}, handler: "saved" });
  await dispatch({ type: "post", url: "/save", fields: {}, handler: "saved" });
  assert.deepEqual(deliveries, [["saved", 0, null], ["saved", 0, null]]);
});
