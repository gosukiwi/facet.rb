import test from "node:test";
import assert from "node:assert/strict";
import { encodeMountInput, mountScope, preserveMount } from "../../framework/browser/client_tree.mjs";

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

test("mountScope reads the root data-ruby-scope attribute", () => {
  const root = { dataset: { rubyScope: "_root" } };

  assert.equal(mountScope(root), "_root");
});

test("mountScope reads the scope from a nested mount tree record", () => {
  const records = [["<span", [], "{}", null, "_nested"]];
  const parent = { dataset: { rubyTree: JSON.stringify([[], records]) } };
  const root = { dataset: { rubyMount: "0" }, parentElement: parent };

  assert.equal(mountScope(root), "_nested");
});

test("encodeMountInput appends scope bytes after multibyte props", () => {
  const input = encodeMountInput('{"value":"é"}', "_scope");
  const encoder = new TextEncoder();
  const props = encoder.encode('{"value":"é"}');
  const scope = encoder.encode("_scope");

  assert.equal(input.propsLength, props.length);
  assert.equal(input.scopeLength, scope.length);
  assert.equal(input.length, props.length + scope.length);
  assert.deepEqual(input.bytes, Uint8Array.from([...props, ...scope]));
});

test("encodeMountInput encodes a missing scope as zero bytes", () => {
  const input = encodeMountInput('{"value":null}', null);

  assert.equal(input.scopeLength, 0);
  assert.equal(input.length, input.propsLength);
  assert.deepEqual(input.bytes, new TextEncoder().encode('{"value":null}'));
});

test("mountScope returns null when no scope is present", () => {
  const records = [["<span", [], "{}", null]];
  const parent = { dataset: { rubyTree: JSON.stringify([[], records]) } };
  const nested = { dataset: { rubyMount: "0" }, parentElement: parent };

  assert.equal(mountScope({ dataset: {} }), null);
  assert.equal(mountScope(nested), null);
});
