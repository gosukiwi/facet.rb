import assert from "node:assert/strict";
import test from "node:test";
import { javascriptAdapters } from "../../framework/browser/javascript_adapters.mjs";
import { markPortalElement, unmarkPortalElement } from "../../framework/browser/ownership.mjs";

function fixture(load) {
  const owner = {};
  const otherOwner = {};
  const attributes = new Map([
    ["data-ruby-adapter", "preview"],
    ["data-ruby-adapter-options", '{"source":"initial"}'],
    ["data-ruby-adapter-on-copied", "received"],
  ]);
  const container = {
    isConnected: true,
    closest: () => owner,
    getAttribute: (name) => attributes.get(name) ?? null,
  };
  const nested = { ...container, closest: () => otherOwner };
  const root = Object.assign(owner, {
    matches: () => false,
    contains: node => node === owner || node.closest?.() === owner,
    querySelectorAll: () => [container, nested],
  });
  const controller = new AbortController();
  const delivered = [];
  const adapters = javascriptAdapters(root, "[data-ruby-component]", controller.signal, (payload) => {
    delivered.push(JSON.parse(payload));
  }, load);
  return { attributes, container, controller, delivered, adapters };
}

test("loads only owned adapters, uses fresh options, updates in place, and scopes events", async () => {
  const calls = [];
  let imported;
  let emit;
  const { attributes, container, controller, delivered, adapters } = fixture((name) => {
    calls.push(["import", name]);
    return new Promise((resolve) => { imported = resolve; });
  });
  assert.deepEqual(calls, []);
  adapters.sync();
  attributes.set("data-ruby-adapter-options", '{"source":"latest"}');
  adapters.sync();
  imported({
    mount(element, options, callback) {
      assert.equal(element, container);
      calls.push(["mount", options]);
      emit = callback;
      return {
        update(options) { calls.push(["update", options]); },
        destroy() { calls.push(["destroy"]); },
      };
    },
  });
  await Promise.resolve();
  adapters.sync();
  adapters.sync();
  assert.equal(adapters.preservesChildren(container, container), true);
  attributes.set("data-ruby-adapter-options", '{"source":"changed"}');
  adapters.sync();
  emit("unbound", { text: "ignored" });
  emit("copied", { text: "You copied this." });
  await Promise.resolve();
  emit("copied", { text: "stale" });
  controller.abort();
  await Promise.resolve();

  assert.deepEqual(calls, [
    ["import", "preview"],
    ["mount", { source: "latest" }],
    ["update", { source: "changed" }],
    ["destroy"],
  ]);
  assert.deepEqual(delivered, [
    { handler: "received", type: "copied", detail: { text: "You copied this." } },
  ]);
});

test("ignores a late import after its container disappears and mounts when it returns", async () => {
  const imports = [];
  const { container, adapters } = fixture(() => new Promise((resolve) => imports.push(resolve)));
  const calls = [];
  const library = { mount() {
    calls.push("mount");
    return { update() {}, destroy() { calls.push("destroy"); } };
  } };

  adapters.sync();
  container.isConnected = false;
  adapters.sync();
  imports[0](library);
  await Promise.resolve();
  assert.deepEqual(calls, []);

  container.isConnected = true;
  adapters.sync();
  imports[1](library);
  await Promise.resolve();
  container.isConnected = false;
  adapters.sweep();
  assert.deepEqual(calls, ["mount", "destroy"]);
});

function adapterTreeFixture() {
  const mounted = [];
  const destroyed = [];
  const controller = new AbortController();
  const root = {
    matches: () => false,
    contains: node => node === root || node.closest?.("[data-ruby-component]") === root,
    querySelectorAll: () => [],
  };
  const make = (name, query = () => []) => {
    const attributes = new Map([
      ["data-ruby-adapter", name],
      ["data-ruby-adapter-options", "{}"],
    ]);
    return {
      nodeType: 1,
      isConnected: true,
      parentElement: null,
      getAttribute: attribute => attributes.get(attribute) ?? null,
      setAttribute(attribute, value) { attributes.set(attribute, String(value)); },
      closest: selector => (selector === "[data-ruby-component]" ? root : null),
      querySelectorAll: selector => (selector === "[data-ruby-adapter]" ? query() : []),
    };
  };
  const descendant = make("inner");
  const container = make("outer", () => [descendant]);
  root.querySelectorAll = selector => (selector === "[data-ruby-adapter]" ? [container, descendant] : []);
  const adapters = javascriptAdapters(root, "[data-ruby-component]", controller.signal, () => {}, async name => ({
    mount() {
      mounted.push(name);
      return { update() {}, destroy() { destroyed.push(name); } };
    },
  }));
  return { adapters, container, controller, descendant, destroyed, mounted };
}

test("changing an adapter name destroys only that adapter and keeps descendant adapters", async () => {
  const { adapters, container, controller, destroyed, mounted } = adapterTreeFixture();
  adapters.sync();
  await Promise.resolve();
  await Promise.resolve();
  assert.deepEqual(mounted, ["outer", "inner"]);

  container.setAttribute("data-ruby-adapter", "renamed");
  adapters.prepare(container, container);
  assert.deepEqual(destroyed, ["outer"]);

  controller.abort();
  assert.deepEqual(destroyed, ["outer", "inner"]);
});

test("removeSubtree destroys adapters across a torn down subtree", async () => {
  const { adapters, container, destroyed, mounted } = adapterTreeFixture();
  adapters.sync();
  await Promise.resolve();
  await Promise.resolve();
  assert.deepEqual(mounted, ["outer", "inner"]);

  adapters.removeSubtree(container);
  assert.deepEqual(destroyed, ["outer", "inner"]);
});

test("removeSubtree skips text and comment nodes and still destroys element subtrees", async () => {
  const { adapters, container, destroyed } = adapterTreeFixture();
  adapters.sync();
  await Promise.resolve();
  await Promise.resolve();
  assert.deepEqual(destroyed, []);

  assert.doesNotThrow(() => adapters.removeSubtree({ nodeType: 3 }));
  assert.doesNotThrow(() => adapters.removeSubtree({ nodeType: 8 }));
  assert.deepEqual(destroyed, []);

  adapters.removeSubtree(container);
  assert.deepEqual(destroyed, ["outer", "inner"]);
});

test("sync discovers owned portal content adapters and destroys them when removed", async () => {
  const otherOwner = {};
  const attributes = new Map([
    ["data-ruby-adapter", "preview"],
    ["data-ruby-adapter-options", "{}"],
  ]);
  const container = {
    nodeType: 1,
    isConnected: true,
    closest: () => otherOwner,
    getAttribute: name => attributes.get(name) ?? null,
    matches: selector => selector === "[data-ruby-adapter]",
  };
  const root = {
    matches: () => false,
    contains: node => node === root || node === container,
    querySelectorAll: () => [],
  };
  markPortalElement(root, container);
  const controller = new AbortController();
  const calls = [];
  const adapters = javascriptAdapters(root, "[data-ruby-component]", controller.signal, () => {}, async () => ({
    mount() {
      calls.push("mount");
      return { update() {}, destroy() { calls.push("destroy"); } };
    },
  }));

  adapters.sync();
  await Promise.resolve();
  await Promise.resolve();
  assert.deepEqual(calls, ["mount"]);

  unmarkPortalElement(root, container);
  adapters.sync();
  assert.deepEqual(calls, ["mount", "destroy"]);
});

test("sync ignores owned non-adapter containers without adapter attributes", () => {
  const controller = new AbortController();
  const owned = {
    nodeType: 1,
    isConnected: true,
    closest: () => root,
  };
  const root = {
    matches: () => false,
    querySelectorAll: () => [],
    contains: node => node === root || node === owned,
  };
  owned.closest = () => root;
  markPortalElement(root, owned);
  const errors = [];
  const originalError = console.error;
  console.error = error => errors.push(error);
  try {
    const adapters = javascriptAdapters(root, "[data-ruby-component]", controller.signal, () => {}, async () => ({
      mount() { throw new Error("non-adapter container must not mount"); },
    }));
    adapters.sync();
    assert.deepEqual(errors, []);
  } finally {
    console.error = originalError;
    controller.abort();
  }
});
