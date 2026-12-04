import assert from "node:assert/strict";
import { test } from "node:test";
import { componentRequest } from "../../framework/browser/component_request.mjs";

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
    search: text => dispatch({ url: "/api/search", handler: "received", query: { q: text } }),
    clear: () => dispatch(null),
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
