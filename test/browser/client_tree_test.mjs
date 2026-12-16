import test from "node:test";
import assert from "node:assert/strict";
import { preserveMount } from "../../framework/browser/client_tree.mjs";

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
