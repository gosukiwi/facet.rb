import test from "node:test";
import assert from "node:assert/strict";
import {
  markPortalElement,
  markPortalElements,
  ownedBy,
  ownedElements,
  portalOwner,
  releaseOwner,
  unmarkPortalElement,
} from "../../framework/browser/ownership.mjs";

function fakeElement(tag, attributes = {}, children = []) {
  const node = {
    nodeType: 1,
    nodeName: tag.toUpperCase(),
    tagName: tag.toUpperCase(),
    parentElement: null,
    children: [],
    attributes: new Map(Object.entries(attributes)),
    getAttribute(name) {
      return this.attributes.has(name) ? this.attributes.get(name) : null;
    },
    hasAttribute(name) {
      return this.attributes.has(name);
    },
    matches(selector) {
      return selector === "[data-ruby-component]" && this.attributes.has("data-ruby-component");
    },
    closest(selector) {
      for (let current = this; current; current = current.parentElement) {
        if (current.matches(selector)) return current;
      }
      return null;
    },
    contains(other) {
      for (let current = other; current; current = current.parentElement) {
        if (current === this) return true;
      }
      return false;
    },
  };
  for (const child of children) {
    child.parentElement = node;
    node.children.push(child);
  }
  return node;
}

test("markPortalElements marks portal content recursively and skips nested component subtrees", () => {
  const root = fakeElement("div", { "data-ruby-component": "owner" });
  const nestedRoot = fakeElement("section", { "data-ruby-component": "nested" });
  const nestedChild = fakeElement("span");
  const portalNode = fakeElement("p");
  const nested = fakeElement("div", {}, [nestedRoot]);
  nestedRoot.children.push(nestedChild);
  nestedChild.parentElement = nestedRoot;

  markPortalElements(root, [nested, portalNode]);

  assert.equal(portalOwner(portalNode), root);
  assert.equal(portalOwner(nested), root);
  assert.equal(portalOwner(nestedRoot), undefined);
  assert.equal(portalOwner(nestedChild), undefined);
  assert.deepEqual(ownedElements(root), [nested, portalNode]);
  assert.equal(ownedBy(root, portalNode), true);
  assert.equal(ownedBy(root, nestedRoot), false);
  assert.equal(ownedBy(root, nestedChild), false);
  assert.equal(ownedBy(root, root), true);
});

test("portal ownership overrides another component ancestor and release keeps nested owners", () => {
  const owner = fakeElement("div", { "data-ruby-component": "owner" });
  const targetOwner = fakeElement("div", { "data-ruby-component": "target-owner" });
  const target = fakeElement("div", {}, [targetOwner]);
  const portalContent = fakeElement("input");
  targetOwner.children.push(portalContent);
  portalContent.parentElement = targetOwner;

  const nestedOwner = fakeElement("div", { "data-ruby-component": "nested-owner" });
  const nestedContent = fakeElement("input");
  markPortalElement(owner, portalContent);
  markPortalElement(nestedOwner, nestedContent);

  assert.equal(ownedBy(owner, portalContent), true);
  assert.equal(ownedBy(targetOwner, portalContent), false);
  assert.equal(ownedBy(owner, nestedContent), false);
  assert.equal(ownedBy(nestedOwner, nestedContent), true);

  unmarkPortalElement(owner, fakeElement("input"));
  assert.equal(portalOwner(portalContent), owner);

  releaseOwner(owner);
  assert.equal(portalOwner(portalContent), undefined);
  assert.equal(portalOwner(nestedContent), nestedOwner);
  assert.deepEqual(ownedElements(owner), []);
});

test("markPortalElements preserves foreign portal ownership and does not claim its subtree", () => {
  const owner = fakeElement("div", { "data-ruby-component": "owner" });
  const foreignOwner = fakeElement("div", { "data-ruby-component": "foreign" });
  const foreignPortal = fakeElement("div");
  const foreignChild = fakeElement("span");
  foreignPortal.children.push(foreignChild);
  foreignChild.parentElement = foreignPortal;
  const wrapper = fakeElement("div", {}, [foreignPortal]);
  const ownNode = fakeElement("p");

  markPortalElement(foreignOwner, foreignPortal);
  markPortalElements(owner, [wrapper, ownNode]);

  assert.equal(portalOwner(foreignPortal), foreignOwner);
  assert.equal(portalOwner(foreignChild), undefined);
  assert.equal(portalOwner(wrapper), owner);
  assert.equal(portalOwner(ownNode), owner);
  assert.deepEqual(ownedElements(owner), [wrapper, ownNode]);

  markPortalElement(owner, foreignPortal);
  assert.equal(portalOwner(foreignPortal), foreignOwner);
  unmarkPortalElement(owner, foreignPortal);
  assert.equal(portalOwner(foreignPortal), foreignOwner);
});

test("ownedBy uses closest component ownership and contains fallback for fake nodes", () => {
  const root = fakeElement("div", { "data-ruby-component": "root" });
  const direct = fakeElement("span");
  root.children.push(direct);
  direct.parentElement = root;
  assert.equal(ownedBy(root, direct), true);

  const other = fakeElement("div", { "data-ruby-component": "other" });
  const otherChild = fakeElement("span");
  other.children.push(otherChild);
  otherChild.parentElement = other;
  assert.equal(ownedBy(root, otherChild), false);

  const rootWithContains = {
    ...root,
    children: [],
    contains: node => node === contained,
  };
  const outside = {
    parentElement: null,
    getAttribute: () => null,
    closest: () => rootWithContains,
  };
  const contained = {
    parentElement: null,
    getAttribute: () => null,
    closest: () => rootWithContains,
  };
  assert.equal(ownedBy(rootWithContains, outside), false);
  assert.equal(ownedBy(rootWithContains, contained), true);
});
