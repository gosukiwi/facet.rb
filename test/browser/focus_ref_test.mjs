import test from "node:test";
import assert from "node:assert/strict";
import { commitWithFocus } from "../../framework/browser/focus_ref.mjs";

function fixture() {
  const root = { isConnected: true, nodes: [], getAttribute: () => null,
    closest() { return this; }, querySelectorAll() { return this.nodes; } };
  const node = (name, owner = root) => ({
    getAttribute: () => name, closest: () => owner, focus() { this.focused = true; },
  });
  return { root, node };
}

test("focus resolves only one owned element after patch, including the root", () => {
  const { root, node } = fixture();
  const nested = node("title", {});
  const adapterChild = node("title");
  adapterChild.parentElement = { closest: () => ({}) };
  const target = node("title");
  root.nodes = [nested, adapterChild];
  commitWithFocus(root, { aborted: false }, () => "title", () => root.nodes.push(target));
  assert.equal(target.focused, true);
  assert.equal(nested.focused, undefined);
  assert.equal(adapterChild.focused, undefined);
  root.getAttribute = () => "root";
  root.focus = () => { root.focused = true; };
  commitWithFocus(root, { aborted: false }, () => "root", () => {});
  assert.equal(root.focused, true);
});

test("missing, ambiguous, disconnected and aborted focus requests are discarded", () => {
  const { root, node } = fixture();
  const target = node("title");
  let command = "title";
  const take = () => { const value = command; command = ""; return value; };
  commitWithFocus(root, { aborted: false }, take, () => {});
  root.nodes = [target];
  commitWithFocus(root, { aborted: false }, take, () => {});
  assert.equal(target.focused, undefined);
  root.nodes.push(node("title"));
  commitWithFocus(root, { aborted: false }, () => "title", () => {});
  root.nodes.pop();
  root.isConnected = false;
  commitWithFocus(root, { aborted: false }, () => "title", () => {});
  root.isConnected = true;
  commitWithFocus(root, { aborted: true }, () => "title", () => {});
  assert.equal(target.focused, undefined);
});

test("a failing patch cannot replay a focus command", () => {
  const { root, node } = fixture();
  const target = node("title");
  root.nodes = [target];
  let command = "title";
  const take = () => { const value = command; command = ""; return value; };
  assert.throws(() => commitWithFocus(root, { aborted: false }, take, () => { throw Error("patch"); }));
  commitWithFocus(root, { aborted: false }, take, () => {});
  assert.equal(target.focused, undefined);
});
