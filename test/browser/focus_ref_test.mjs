import test from "node:test";
import assert from "node:assert/strict";
import { captureFocus, commitWithFocus, findRef, restoreFocus } from "../../framework/browser/focus_ref.mjs";
import { markPortalElement, releaseOwner } from "../../framework/browser/ownership.mjs";

function fixture() {
  const root = { isConnected: true, nodes: [], getAttribute: () => null,
    closest() { return this; }, contains(node) { return node === this || this.nodes.includes(node); },
    querySelectorAll() { return this.nodes; } };
  const node = (name, owner = root) => ({
    nodeType: 1, getAttribute: () => name, closest: () => owner, focus() { this.focused = true; },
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

function focusFixture() {
  const log = [];
  const root = {
    isConnected: true,
    nodes: [],
    ownerDocument: null,
    getAttribute: () => null,
    closest() { return this; },
    querySelectorAll() { return this.nodes; },
    contains(node) { return node === this || this.nodes.includes(node); },
  };
  function node(name, options = {}) {
    const node = {
      nodeType: 1,
      name,
      tagName: options.tagName ?? "",
      nodeName: options.tagName ?? "",
      isConnected: true,
      focused: false,
      focusCalls: 0,
      getAttribute(attribute) {
        return attribute === "data-ruby-ref" ? (options.ref ?? null) : null;
      },
      closest() { return root; },
      focus() {
        this.focusCalls++;
        this.focused = true;
        log.push(this.name);
      },
      setSelectionRange(start, end, direction) {
        this.selectionStart = start;
        this.selectionEnd = end;
        if (direction !== undefined) this.selectionDirection = direction;
        this.selectionCalls = (this.selectionCalls ?? 0) + 1;
      },
    };
    if (options.selectionStart !== undefined) node.selectionStart = options.selectionStart;
    if (options.selectionEnd !== undefined) node.selectionEnd = options.selectionEnd;
    if (options.selectionDirection !== undefined) node.selectionDirection = options.selectionDirection;
    return node;
  }
  return { root, node, log };
}

test("captureFocus and restoreFocus restore focus and selection for a preserved input", () => {
  const { root, node, log } = focusFixture();
  const input = node("title", {
    tagName: "INPUT",
    selectionStart: 2,
    selectionEnd: 5,
    selectionDirection: "backward",
  });
  root.nodes = [input];

  const captured = captureFocus(input, root);
  assert.ok(captured);
  input.focused = false;
  input.selectionStart = 0;
  input.selectionEnd = 0;

  assert.equal(restoreFocus(captured, root), true);
  assert.equal(input.focused, true);
  assert.deepEqual(
    [input.selectionStart, input.selectionEnd, input.selectionDirection],
    [2, 5, "backward"],
  );
  assert.deepEqual(log, ["title"]);
});

test("restoreFocus ignores removed elements and focus outside the patch root", () => {
  const { root, node } = focusFixture();
  const input = node("title", {tagName: "INPUT"});
  root.nodes = [input];
  const captured = captureFocus(input, root);
  input.isConnected = false;
  root.nodes = [];

  assert.equal(restoreFocus(captured, root), false);
  assert.equal(input.focusCalls, 0);

  const outside = node("outside", {tagName: "INPUT"});
  assert.equal(captureFocus(outside, root), null);
});

test("commitWithFocus restores active input focus and selection after a patch", () => {
  const { root, node, log } = focusFixture();
  const active = node("editor", {
    tagName: "TEXTAREA",
    selectionStart: 3,
    selectionEnd: 6,
  });
  root.nodes = [active];
  root.ownerDocument = {activeElement: active};

  commitWithFocus(root, {aborted: false}, () => "", () => {
    active.focused = false;
    active.selectionStart = 0;
    active.selectionEnd = 0;
  });

  assert.equal(active.focused, true);
  assert.deepEqual([active.selectionStart, active.selectionEnd], [3, 6]);
  assert.deepEqual(log, ["editor"]);
});

test("commitWithFocus restores focus before explicit ref focus takes precedence", () => {
  const { root, node, log } = focusFixture();
  const active = node("editor", {tagName: "INPUT", selectionStart: 1, selectionEnd: 4});
  const target = node("search", {ref: "search"});
  root.nodes = [active, target];
  root.ownerDocument = {activeElement: active};

  commitWithFocus(root, {aborted: false}, () => "search", () => {
    active.focused = false;
    active.selectionStart = 0;
    active.selectionEnd = 0;
  });

  assert.deepEqual(log, ["editor", "search"]);
  assert.equal(active.focusCalls, 1);
  assert.deepEqual([active.selectionStart, active.selectionEnd], [1, 4]);
  assert.equal(target.focused, true);
});

test("commitWithFocus does not restore focus when the active element is removed", () => {
  const { root, node, log } = focusFixture();
  const active = node("editor", {tagName: "INPUT"});
  root.nodes = [active];
  root.ownerDocument = {activeElement: active};

  commitWithFocus(root, {aborted: false}, () => "", () => {
    active.isConnected = false;
    active.focused = false;
    root.nodes = [];
  });

  assert.equal(active.focusCalls, 0);
  assert.equal(active.focused, false);
  assert.deepEqual(log, []);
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

test("portal content placed outside the root stays owned for focus restoration and ref lookup", () => {
  const { root, node } = focusFixture();
  const otherRoot = { getAttribute: () => null, closest: () => null };
  const portalInput = node("portal", {
    tagName: "INPUT",
    ref: "portal",
    selectionStart: 1,
    selectionEnd: 3,
  });
  portalInput.closest = () => otherRoot;
  const nestedPortal = node("nested", { ref: "portal" });
  nestedPortal.closest = () => otherRoot;
  root.nodes = [nestedPortal];
  markPortalElement(root, portalInput);

  const captured = captureFocus(portalInput, root);
  assert.ok(captured);
  assert.equal(restoreFocus(captured, root), true);
  assert.equal(portalInput.focused, true);
  assert.deepEqual([portalInput.selectionStart, portalInput.selectionEnd], [1, 3]);
  assert.equal(findRef(root, "portal"), portalInput);
  assert.equal(captureFocus(nestedPortal, root), null);

  releaseOwner(root);
  assert.equal(captureFocus(portalInput, root), null);
  assert.equal(findRef(root, "portal"), null);
});

test("findRef ignores adapter descendants in portal content and still resolves the root", () => {
  const { root, node } = focusFixture();
  const adapterChild = node("adapted", { ref: "panel" });
  adapterChild.closest = selector => (selector === "[data-ruby-component]" ? root : selector === "[data-ruby-adapter]" ? { parentElement: null } : null);
  adapterChild.parentElement = { closest: () => ({}) };
  root.nodes = [adapterChild];
  assert.equal(findRef(root, "panel"), null);

  root.getAttribute = attribute => (attribute === "data-ruby-ref" ? "root" : null);
  assert.equal(findRef(root, "root"), root);
});
