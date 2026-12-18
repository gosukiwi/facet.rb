import test from "node:test";
import assert from "node:assert/strict";
import { jsInterop } from "../../framework/browser/js_interop.mjs";
import { releaseOwner, markPortalElement } from "../../framework/browser/ownership.mjs";

function createFixture({ baseURI = "https://example.test/app/" } = {}) {
  const controller = new AbortController();
  const root = {
    isConnected: true,
    baseURI,
    nodes: [],
    getAttribute: () => null,
    closest(selector) {
      return selector === "[data-ruby-component]" ? this : null;
    },
    contains(node) {
      return node === this || this.nodes.includes(node);
    },
    querySelectorAll() {
      return this.nodes;
    },
  };

  function makeNode(refName, { owner = root, parentElement = null, props = {} } = {}) {
    return {
      nodeType: 1,
      ...props,
      parentElement,
      getAttribute(attr) {
        return attr === "data-ruby-ref" ? refName : null;
      },
      closest(selector) {
        return selector === "[data-ruby-component]" ? owner : null;
      },
    };
  }

  const delivered = [];
  const deliverJs = (handler, payload) => {
    delivered.push({ handler, payload });
  };

  return { controller, root, makeNode, delivered, deliverJs };
}

test("call on globalThis preserves this on nested objects", async () => {
  const { controller, root, delivered, deliverJs } = createFixture();
  const globalKey = "__facetInteropTestObj";
  globalThis[globalKey] = {
    prefix: "hello",
    greet(name) {
      return `${this.prefix}, ${name}`;
    },
  };

  try {
    const interop = jsInterop(root, "[data-ruby-component]", controller.signal, deliverJs);
    await interop.run([
      { op: "call", path: `${globalKey}.greet`, args: ["world"], on_result: "on_greet" },
    ]);

    assert.deepEqual(delivered, [{ handler: "on_greet", payload: "hello, world" }]);
  } finally {
    delete globalThis[globalKey];
  }
});

test("import supports relative, root, and bare specifiers and pipelines object ops and dispose", async () => {
  const { controller, root, delivered, deliverJs } = createFixture();
  const importedSpecifiers = [];
  class Widget {
    constructor(label) {
      this.label = label;
    }
    describe(suffix) {
      return `${this.label}:${suffix}`;
    }
  }
  const fakeModule = {
    Widget,
    create(name) {
      return {
        name,
        rename(next) {
          this.name = next;
          return this.name;
        },
      };
    },
  };

  const interop = jsInterop(root, "[data-ruby-component]", controller.signal, deliverJs, {
    importModule: async (specifier) => {
      importedSpecifiers.push(specifier);
      return fakeModule;
    },
  });

  await interop.run([
    { op: "import", path: "./mod.mjs", id: 1 },
    { op: "import", path: "/vendor/lib.mjs", id: 2 },
    { op: "import", path: "chart.js", id: 3 },
    { op: "call_target", target: { __facet_js_ref: 1 }, method: "create", args: ["alpha"], id: 4 },
    { op: "get_target", target: { __facet_js_ref: 4 }, prop: "name", on_result: "got_name" },
    { op: "set_target", target: { __facet_js_ref: 4 }, prop: "name", value: "beta" },
    { op: "call_target", target: { __facet_js_ref: 4 }, method: "rename", args: ["gamma"], on_result: "renamed" },
    { op: "new_object", target: 3, method: "Widget", args: ["spark"], id: 5 },
    { op: "call_target", target: { __facet_js_ref: 5 }, method: "describe", args: ["ok"], on_result: "described" },
    { op: "dispose", target: 4 },
    { op: "get_target", target: { __facet_js_ref: 4 }, prop: "name", on_error: "disposed_err" },
  ]);

  assert.deepEqual(importedSpecifiers, ["./mod.mjs", "/vendor/lib.mjs", "chart.js"]);
  assert.deepEqual(delivered.slice(0, 3), [
    { handler: "got_name", payload: "alpha" },
    { handler: "renamed", payload: "gamma" },
    { handler: "described", payload: "spark:ok" },
  ]);
  assert.equal(delivered[3].handler, "disposed_err");
  assert.match(delivered[3].payload, /Disposed or unknown JS handle: 4/);
});

test("default importModule resolves relative and root specifiers against root.baseURI and preserves bare specifiers", async () => {
  const { controller, root, delivered, deliverJs } = createFixture({
    baseURI: "file:///app/sub/page",
  });
  const interop = jsInterop(root, "[data-ruby-component]", controller.signal, deliverJs);

  await interop.run([
    { op: "import", path: "./does-not-exist.mjs", on_error: "rel_err" },
    { op: "import", path: "/abs-missing.mjs", on_error: "abs_err" },
    { op: "import", path: "bare-missing-pkg", on_error: "bare_err" },
  ]);

  assert.equal(delivered.length, 3);
  assert.equal(delivered[0].handler, "rel_err");
  assert.match(delivered[0].payload, /\/app\/sub\/does-not-exist\.mjs/);
  assert.equal(delivered[1].handler, "abs_err");
  assert.match(delivered[1].payload, /'\/abs-missing\.mjs'/);
  assert.equal(delivered[2].handler, "bare_err");
  assert.match(delivered[2].payload, /'bare-missing-pkg'/);
});

test("call_target, get_target, and set_target on __facet_ref enforce component ownership and adapter exclusion", async () => {
  const { controller, root, makeNode, delivered, deliverJs } = createFixture();
  const foreign = makeNode("box", {
    owner: {},
    props: { value: "foreign", ping: () => "foreign" },
  });
  const adapted = makeNode("box", {
    parentElement: { closest: (sel) => (sel === "[data-ruby-adapter]" ? {} : null) },
    props: { value: "adapted", ping: () => "adapted" },
  });
  const owned = makeNode("box", {
    props: {
      value: "initial",
      ping(arg) {
        return `${this.value}:${arg}`;
      },
    },
  });
  root.nodes = [foreign, adapted, owned];

  const interop = jsInterop(root, "[data-ruby-component]", controller.signal, deliverJs);
  await interop.run([
    { op: "get_target", target: { __facet_ref: "box" }, prop: "value", on_result: "got" },
    { op: "set_target", target: { __facet_ref: "box" }, prop: "value", value: "updated" },
    { op: "call_target", target: { __facet_ref: "box" }, method: "ping", args: ["done"], on_result: "called" },
  ]);

  assert.deepEqual(delivered, [
    { handler: "got", payload: "initial" },
    { handler: "called", payload: "updated:done" },
  ]);
  assert.equal(foreign.value, "foreign");
  assert.equal(adapted.value, "adapted");
});

test("on_result passes raw result to deliverJs and on_error receives error messages", async () => {
  const { controller, root, delivered, deliverJs } = createFixture();
  const globalKey = "__facetInteropResultTest";
  globalThis[globalKey] = {
    nothing() {
      return undefined;
    },
    boom() {
      throw new Error("kaboom");
    },
  };

  try {
    const interop = jsInterop(root, "[data-ruby-component]", controller.signal, deliverJs);
    await interop.run([
      { op: "call", path: `${globalKey}.nothing`, args: [], on_result: "on_nothing" },
      { op: "call", path: `${globalKey}.boom`, args: [], on_error: "on_boom" },
    ]);

    assert.deepEqual(delivered, [
      { handler: "on_nothing", payload: undefined },
      { handler: "on_boom", payload: "kaboom" },
    ]);
  } finally {
    delete globalThis[globalKey];
  }
});

test("deliverJs throwing during on_result does not trigger on_error", async () => {
  const { controller, root } = createFixture();
  const calls = [];
  const globalKey = "__facetInteropOnResultThrow";
  globalThis[globalKey] = {
    ok() {
      return "done";
    },
  };

  try {
    const interop = jsInterop(root, "[data-ruby-component]", controller.signal, (handler, payload) => {
      calls.push({ handler, payload });
      if (handler === "on_ok") throw new TypeError("Do not know how to serialize a BigInt");
    });

    await assert.rejects(
      () => interop.run([{ op: "call", path: `${globalKey}.ok`, args: [], on_result: "on_ok", on_error: "on_err" }]),
      /serialize a BigInt/
    );
    assert.deepEqual(calls, [{ handler: "on_ok", payload: "done" }]);
  } finally {
    delete globalThis[globalKey];
  }
});

test("missing ref or disposed handle without on_error warns and skips without throwing", async () => {
  const { controller, root, delivered, deliverJs } = createFixture();
  const warnings = [];
  const errors = [];
  const origWarn = console.warn;
  const origError = console.error;
  console.warn = (err) => warnings.push(err);
  console.error = (err) => errors.push(err);

  try {
    const interop = jsInterop(root, "[data-ruby-component]", controller.signal, deliverJs);
    await interop.run([
      { op: "get_target", target: { __facet_ref: "missing" }, prop: "value" },
      { op: "get_target", target: { __facet_js_ref: 999 }, prop: "value" },
    ]);

    assert.equal(warnings.length, 2);
    assert.equal(errors.length, 0);
    assert.deepEqual(delivered, []);
  } finally {
    console.warn = origWarn;
    console.error = origError;
  }
});

test("js.callback caches function identity, wraps objects as negative handles, passes primitives, and no-ops after abort", async () => {
  const { controller, root, delivered, deliverJs } = createFixture();
  const registered = [];
  const globalKey = "__facetInteropCbTest";
  globalThis[globalKey] = {
    register(fn) {
      registered.push(fn);
      return registered.length;
    },
  };

  try {
    const interop = jsInterop(root, "[data-ruby-component]", controller.signal, deliverJs);
    await interop.run([
      { op: "call", path: `${globalKey}.register`, args: [{ __facet_js_cb: "on_tick" }] },
      { op: "call", path: `${globalKey}.register`, args: [{ __facet_js_cb: "on_tick" }] },
    ]);

    assert.equal(registered.length, 2);
    assert.equal(registered[0], registered[1]);

    const objArg = { count: 42, read() { return this.count; } };
    registered[0](objArg);
    registered[0]("plain");
    registered[0](undefined);

    assert.deepEqual(delivered, [
      { handler: "on_tick", payload: { __facet_js_ref: -1 } },
      { handler: "on_tick", payload: "plain" },
      { handler: "on_tick", payload: undefined },
    ]);

    await interop.run([
      { op: "call_target", target: { __facet_js_ref: -1 }, method: "read", args: [], on_result: "read_cb_obj" },
    ]);
    assert.deepEqual(delivered[3], { handler: "read_cb_obj", payload: 42 });

    controller.abort();
    registered[0]("after_abort");
    assert.equal(delivered.length, 4);

    await interop.run([
      { op: "call_target", target: { __facet_js_ref: -1 }, method: "read", args: [], on_error: "after_abort_err" },
    ]);
    assert.equal(delivered.length, 4);
  } finally {
    delete globalThis[globalKey];
  }
});

test("new constructs global class, resolveArg recurses nested refs/handles, and concurrent runs stay ordered", async () => {
  const { controller, root, makeNode, delivered, deliverJs } = createFixture();
  const globalKey = "__facetInteropQueueTest";
  const events = [];
  class Pair {
    constructor(opts) {
      this.opts = opts;
    }
    summary() {
      return `${this.opts.el.tag}:${this.opts.nested[0].value}`;
    }
  }
  globalThis[globalKey] = {
    Pair,
    async delay(label) {
      await new Promise((resolve) => setTimeout(resolve, label === "first" ? 10 : 1));
      events.push(label);
      return label;
    },
  };

  const el = makeNode("panel", { props: { tag: "DIV" } });
  root.nodes = [el];

  try {
    const interop = jsInterop(root, "[data-ruby-component]", controller.signal, deliverJs);
    const p1 = interop.run([
      { op: "call", path: `${globalKey}.delay`, args: ["first"], on_result: "r1" },
      { op: "call", path: `${globalKey}.delay`, args: ["second"], id: 1 },
    ]);
    const p2 = interop.run([
      {
        op: "new",
        path: `${globalKey}.Pair`,
        args: [{ el: { __facet_ref: "panel" }, nested: [{ value: { __facet_js_ref: 1 } }] }],
        id: 2,
      },
      { op: "call_target", target: { __facet_js_ref: 2 }, method: "summary", args: [], on_result: "r2" },
    ]);

    await Promise.all([p1, p2]);
    assert.deepEqual(events, ["first", "second"]);
    assert.deepEqual(delivered, [
      { handler: "r1", payload: "first" },
      { handler: "r2", payload: "DIV:second" },
    ]);
  } finally {
    delete globalThis[globalKey];
  }
});

test("portal content refs outside the root resolve for js interop with owner lifetime", async () => {
  const { controller, root, makeNode, delivered, deliverJs } = createFixture();
  const portalNode = makeNode("portal", {
    owner: {},
    props: { value: "outside", read(prefix) { return `${prefix}:${this.value}`; } },
  });
  markPortalElement(root, portalNode);

  const interop = jsInterop(root, "[data-ruby-component]", controller.signal, deliverJs);
  await interop.run([
    { op: "get_target", target: { __facet_ref: "portal" }, prop: "value", on_result: "got" },
    { op: "set_target", target: { __facet_ref: "portal" }, prop: "value", value: "updated" },
    { op: "call_target", target: { __facet_ref: "portal" }, method: "read", args: ["ok"], on_result: "read" },
  ]);

  assert.deepEqual(delivered, [
    { handler: "got", payload: "outside" },
    { handler: "read", payload: "ok:updated" },
  ]);
  releaseOwner(root);
});
