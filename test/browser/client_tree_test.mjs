import test from "node:test";
import assert from "node:assert/strict";
import { mountPayload, mountScope, preserveMount } from "../../framework/browser/client_tree.mjs";

test("mountPayload keeps raw props JSON and escapes the scope", () => {
  assert.equal(
    mountPayload('{"value":9007199254740993,"text":"hé"}', 'a"b\n'),
    '{"props":{"value":9007199254740993,"text":"hé"},"scope":"a\\"b\\n"}',
  );
  assert.equal(mountPayload('{"value":null}', null), '{"props":{"value":null},"scope":null}');
});

function attributes(values) {
  return {
    getAttribute(name) { return values.get(name) ?? null; },
    hasAttribute(name) { return values.has(name); },
    setAttribute(name, value) { values.set(name, value); },
  };
}

test("preserveMount keeps the parent-owned key marker across a local root patch", () => {
  const current = attributes(new Map([
    ["data-ruby-key", "item"],
    ["data-ruby-props", "{}"],
  ]));
  const next = attributes(new Map([["data-ruby-component", "child"]]));

  preserveMount(current, next);

  assert.equal(next.getAttribute("data-ruby-key"), "item");
  assert.equal(next.getAttribute("data-ruby-props"), "{}");
});

test("preserveMount does not add mount metadata when the current root has none", () => {
  const current = attributes(new Map([["data-ruby-component", "child"]]));
  const next = attributes(new Map([["data-ruby-component", "child"]]));

  preserveMount(current, next);

  assert.equal(next.getAttribute("data-ruby-key"), null);
  assert.equal(next.getAttribute("data-ruby-props"), null);
});

test("preserveMount keeps the persisted scope across a local root patch", () => {
  const current = attributes(new Map([
    ["data-ruby-component", "child"],
    ["data-ruby-scope", "_abc"],
  ]));
  const next = attributes(new Map([["data-ruby-component", "child"]]));

  preserveMount(current, next);

  assert.equal(next.getAttribute("data-ruby-scope"), "_abc");
});

test("mountScope reads root, nested record, and missing scopes", () => {
  assert.equal(mountScope({ dataset: { rubyScope: "_root" } }), "_root");

  const records = [{ opening: "<span", body: [], props: "{}", children: null, scope: "_nested" }];
  const parent = { dataset: { rubyTree: JSON.stringify({ children: [], records }) } };
  const root = { dataset: { rubyMount: "0" }, parentElement: parent };
  assert.equal(mountScope(root), "_nested");

  const unscopedRecords = [{ opening: "<span", body: [], props: "{}", children: null }];
  const unscopedParent = { dataset: { rubyTree: JSON.stringify({ children: [], records: unscopedRecords }) } };
  const nested = { dataset: { rubyMount: "0" }, parentElement: unscopedParent };
  assert.equal(mountScope({ dataset: {} }), null);
  assert.equal(mountScope(nested), null);
});
