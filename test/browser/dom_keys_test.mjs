import test from "node:test";
import assert from "node:assert/strict";
import { createNodeKey, createRangeNodeKey, nodeKey } from "../../framework/browser/dom_keys.mjs";

function element(name, attributes = {}, children = []) {
  const node = {
    nodeType: 1,
    nodeName: name.toUpperCase(),
    parentElement: null,
    previousElementSibling: null,
    attributes: new Map(Object.entries(attributes)),
    getAttribute(attribute) {
      return this.attributes.has(attribute) ? this.attributes.get(attribute) : null;
    },
    closest(selector) {
      for (let current = this; current; current = current.parentElement) {
        if (selector === "[data-ruby-adapter]" && current.attributes.has("data-ruby-adapter")) return current;
      }
      return null;
    },
  };
  if (attributes.id !== undefined) node.id = attributes.id;
  place(node, children);
  return node;
}

function place(parent, children) {
  let previous = null;
  for (const child of children) {
    child.parentElement = parent;
    child.previousElementSibling = previous;
    previous = child;
  }
  parent.children = children;
  return parent;
}

test("same sibling keys under different unkeyed parents get independent tokens", () => {
  const first = element("p", {"data-ruby-key": "same"});
  const second = element("p", {"data-ruby-key": "same"});
  element("main", {}, [
    element("section", {}, [first]),
    element("section", {}, [second]),
  ]);

  assert.ok(nodeKey(first));
  assert.notEqual(nodeKey(first), nodeKey(second));
});

test("unkeyed parent slots ignore keyed siblings", () => {
  const first = element("p", {"data-ruby-key": "item"});
  const second = element("p", {"data-ruby-key": "item"});
  element("main", {}, [
    element("aside", {"data-ruby-key": "banner"}),
    element("section", {}, [first]),
  ]);
  element("main", {}, [element("section", {}, [second])]);

  assert.equal(nodeKey(first), nodeKey(second));
});

test("reordering a keyed parent preserves descendant key tokens", () => {
  const leaf = () => element("p", {"data-ruby-key": "child"});
  const parent = (key, child) => element("section", {"data-ruby-key": key}, [child]);
  const firstLeaf = leaf();
  const secondLeaf = leaf();
  const first = parent("first", firstLeaf);
  const second = parent("second", secondLeaf);
  const root = element("main", {}, [first, second]);

  const firstToken = nodeKey(firstLeaf);
  const secondToken = nodeKey(secondLeaf);
  assert.notEqual(firstToken, secondToken);

  place(root, [second, first]);
  assert.equal(nodeKey(firstLeaf), firstToken);
  assert.equal(nodeKey(secondLeaf), secondToken);

  const movedFirstLeaf = leaf();
  const movedSecondLeaf = leaf();
  element("main", {}, [
    parent("second", movedSecondLeaf),
    parent("first", movedFirstLeaf),
  ]);
  assert.equal(nodeKey(movedFirstLeaf), firstToken);
  assert.equal(nodeKey(movedSecondLeaf), secondToken);
});

test("a keyed node does not collide with its keyed parent using the same key", () => {
  const child = element("p", {"data-ruby-key": "same"});
  const parent = element("section", {"data-ruby-key": "same"}, [child]);
  element("main", {}, [parent]);

  assert.notEqual(nodeKey(child), nodeKey(parent));
});

test("multiple top-level elements with the same marker get distinct stable tokens", () => {
  const first = element("p", {"data-ruby-key": "pair"});
  const second = element("p", {"data-ruby-key": "pair"});
  const other = element("span", {"data-ruby-key": "other"});
  const root = element("main", {}, [first, second, other]);

  const firstToken = nodeKey(first);
  const secondToken = nodeKey(second);
  assert.notEqual(firstToken, secondToken);

  place(root, [other, first, second]);
  assert.equal(nodeKey(first), firstToken);
  assert.equal(nodeKey(second), secondToken);
});

test("changing a key changes its token", () => {
  const one = element("p", {"data-ruby-key": "one"});
  const two = element("p", {"data-ruby-key": "two"});
  element("main", {}, [one, two]);

  assert.notEqual(nodeKey(one), nodeKey(two));
});

test("explicit key marker takes precedence over id", () => {
  const keyedOne = element("p", {id: "same", "data-ruby-key": "one"});
  const keyedTwo = element("p", {id: "same", "data-ruby-key": "two"});
  const unkeyed = element("p", {id: "same"});
  element("main", {}, [keyedOne, keyedTwo, unkeyed]);

  assert.notEqual(nodeKey(keyedOne), nodeKey(keyedTwo));
  assert.notEqual(nodeKey(keyedOne), nodeKey(unkeyed));
});

test("nodes inside adapters are not keyed", () => {
  const keyed = element("p", {"data-ruby-key": "field"});
  const identified = element("p", {id: "field"});
  const adapter = element("div", {"data-ruby-adapter": "preview"}, [keyed, identified]);
  const outside = element("p", {"data-ruby-key": "field"});
  element("main", {}, [adapter, outside]);

  assert.equal(nodeKey(keyed), undefined);
  assert.equal(nodeKey(identified), undefined);
  assert.ok(nodeKey(outside));
});

test("unkeyed siblings get positional tokens that ignore keyed siblings", () => {
  const first = element("p");
  const second = element("p");
  element("main", {}, [first, second]);
  assert.ok(nodeKey(first));
  assert.notEqual(nodeKey(first), nodeKey(second));

  const before = element("p");
  element("main", {}, [element("span", {"data-ruby-key": "a"}), before]);
  const beforeToken = nodeKey(before);

  const inserted = element("p");
  element("main", {}, [
    element("i", {"data-ruby-key": "changed"}),
    element("span", {id: "anchor"}),
    element("span", {"data-ruby-key": "new"}),
    inserted,
  ]);
  assert.equal(nodeKey(inserted), beforeToken);

  const moved = element("p");
  element("main", {}, [moved]);
  assert.equal(nodeKey(moved), beforeToken);
});

test("unkeyed positional tokens are local to their parent", () => {
  const first = element("p");
  const second = element("p");
  element("main", {}, [
    element("section", {}, [first]),
    element("section", {}, [second]),
  ]);

  assert.notEqual(nodeKey(first), nodeKey(second));
});

test("a sibling changing between keyed and unkeyed gets a different token", () => {
  const keyed = element("p", {"data-ruby-key": "same"});
  const unkeyed = element("p");
  element("main", {}, [keyed, unkeyed]);

  assert.notEqual(nodeKey(keyed), nodeKey(unkeyed));
});

test("ids remain globally keyed and differ from positional tokens", () => {
  const unkeyed = element("p");
  const idOne = element("p", {id: "target"});
  const idOther = element("p", {id: "other"});
  element("main", {}, [unkeyed, idOne, idOther]);
  const idAgain = element("p", {id: "target"});

  assert.ok(nodeKey(unkeyed));
  assert.notEqual(nodeKey(unkeyed), nodeKey(idOne));
  assert.ok(nodeKey(idOne));
  assert.equal(nodeKey(idOne), nodeKey(idAgain));
  assert.notEqual(nodeKey(idOne), nodeKey(idOther));
});

test("key tokens stay stable between an attached patch root and its detached target", () => {
  const fromField = element("input", {"data-ruby-key": "field"});
  const fromRoot = element("button", {"data-ruby-component": "form"}, [fromField]);
  element("section", {}, [element("div"), fromRoot]);
  const toField = element("input", {"data-ruby-key": "field"});
  const toRoot = element("button", {"data-ruby-component": "form"}, [toField]);

  assert.equal(nodeKey(fromField, fromRoot), nodeKey(toField, fromRoot));
  assert.ok(nodeKey(fromField, fromRoot));
});

test("a patch resolver keeps sibling positions stable while morphdom moves target nodes", () => {
  const first = element("p", {"data-ruby-key": "pair"});
  const second = element("p", {"data-ruby-key": "pair"});
  const root = element("main", {}, [first, second]);
  const resolve = createNodeKey(root);

  const firstToken = resolve(first);
  place(root, [second]);
  const secondToken = resolve(second);

  assert.notEqual(firstToken, secondToken);
});

test("a patch resolver keeps unkeyed sibling positions stable while siblings move", () => {
  const first = element("p");
  const keyed = element("span", {"data-ruby-key": "key"});
  const second = element("p");
  const root = element("main", {}, [first, keyed, second]);
  const resolve = createNodeKey(root);

  const firstToken = resolve(first);
  const secondToken = resolve(second);
  place(root, [keyed, first, second]);
  assert.equal(resolve(first), firstToken);
  assert.equal(resolve(second), secondToken);

  place(root, [keyed, second]);
  assert.equal(resolve(second), secondToken);
});

test("empty key markers remain keyed", () => {
  const empty = element("p", {"data-ruby-key": ""});
  element("main", {}, [empty]);

  assert.ok(nodeKey(empty));
});

test("range keys give duplicate keyed occurrences distinct positional tokens", () => {
  const first = element("p", {"data-ruby-key": "pair"});
  const second = element("p", {"data-ruby-key": "pair"});
  const id = element("p", {id: "target"});

  const firstResolve = createRangeNodeKey([first, second, id]);
  const firstToken = firstResolve(first);
  const secondToken = firstResolve(second);
  assert.ok(firstToken);
  assert.ok(secondToken);
  assert.notEqual(firstToken, secondToken);
  assert.notEqual(firstResolve(id), firstToken);

  const secondResolve = createRangeNodeKey([element("p", {id: "other"}), second, first]);
  assert.equal(secondResolve(second), firstToken);
  assert.equal(secondResolve(first), secondToken);
});

test("range keys match unkeyed positions while ignoring keyed siblings and non-elements", () => {
  const text = { nodeType: 3, nodeName: "#text" };
  const comment = { nodeType: 8, nodeName: "#comment" };
  const oldFirst = element("p");
  const oldSecond = element("p");
  const oldResolve = createRangeNodeKey([text, oldFirst, element("span", {"data-ruby-key": "a"}), oldSecond]);

  const newFirst = element("p");
  const newSecond = element("p");
  const newResolve = createRangeNodeKey([
    element("span", {id: "anchor"}),
    comment,
    newFirst,
    element("span", {"data-ruby-key": "changed"}),
    newSecond,
  ]);

  assert.equal(oldResolve(text), undefined);
  assert.equal(oldResolve(comment), undefined);
  assert.equal(oldResolve(oldFirst), newResolve(newFirst));
  assert.equal(oldResolve(oldSecond), newResolve(newSecond));
});

test("range keys use id and marker rules and exclude adapter internals", () => {
  const first = element("p", {id: "same"});
  const marked = element("p", {id: "same", "data-ruby-key": "one"});
  const otherMarked = element("p", {id: "same", "data-ruby-key": "two"});
  const resolve = createRangeNodeKey([first, marked, otherMarked]);
  assert.ok(resolve(first));
  assert.notEqual(resolve(first), resolve(marked));
  assert.notEqual(resolve(marked), resolve(otherMarked));

  const sameId = element("p", {id: "same"});
  const sameIdResolve = createRangeNodeKey([sameId]);
  assert.equal(sameIdResolve(sameId), resolve(first));

  const adapter = element("div", {"data-ruby-adapter": "preview"}, [
    element("p", {"data-ruby-key": "field"}),
  ]);
  const inside = adapter.children[0];
  const adapterResolve = createRangeNodeKey([inside]);
  assert.equal(adapterResolve(inside), undefined);
});
