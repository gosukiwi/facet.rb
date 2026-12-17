import { insideAdapter } from "./javascript_adapters.mjs";

const keyAttribute = "data-ruby-key";

function encode(type, ...parts) {
  const body = parts.map(part => `${String(part).length}:${part}`).join("");
  return `${type}|${body}`;
}

const rootScope = encode("root");
const outerScope = encode("outer");

function isElementNode(node) {
  if (!node) return false;
  if (node.nodeType !== undefined) return node.nodeType === 1;
  return typeof node.getAttribute === "function";
}

function attribute(node, name) {
  return typeof node.getAttribute === "function" ? node.getAttribute(name) : null;
}

function markerFor(node) {
  const marker = attribute(node, keyAttribute);
  return marker === null || marker === undefined ? undefined : marker;
}

function idFor(node) {
  return attribute(node, "id") || node.id || undefined;
}

function nodeNameFor(node) {
  return String(node.nodeName || node.tagName || "").toLowerCase();
}

function siblingKeyed(sibling) {
  if (insideAdapter(sibling)) return false;
  return markerFor(sibling) !== undefined || !!idFor(sibling);
}

function siblingsOf(parent, context) {
  if (!parent) return null;
  if (context?.children.has(parent)) return context.children.get(parent);
  if (!parent.children) return null;
  const children = Array.from(parent.children);
  context?.children.set(parent, children);
  return children;
}

function precedingSiblings(node, context) {
  const siblings = siblingsOf(node.parentElement, context);
  if (!siblings) {
    const preceding = [];
    for (let sibling = node.previousElementSibling; sibling; sibling = sibling.previousElementSibling) {
      preceding.unshift(sibling);
    }
    return preceding;
  }
  const index = siblings.indexOf(node);
  return index === -1 ? siblings : siblings.slice(0, index);
}

function occurrenceIndex(node, marker, context) {
  let count = 0;
  for (const sibling of precedingSiblings(node, context)) {
    if (markerFor(sibling) === marker) count++;
  }
  return count;
}

function unkeyedIndex(node, context) {
  let count = 0;
  for (const sibling of precedingSiblings(node, context)) {
    if (!siblingKeyed(sibling)) count++;
  }
  return count;
}

function parentScopeFor(node, root, context) {
  if (node === root) return outerScope;
  const parent = node.parentElement;
  return parent ? scopeFor(parent, root, context) : outerScope;
}

function keyToken(node, marker, root, context) {
  const scope = parentScopeFor(node, root, context);
  return encode("key", scope, marker, occurrenceIndex(node, marker, context));
}

function unkeyedToken(node, root, context) {
  const scope = parentScopeFor(node, root, context);
  return encode("slot", scope, unkeyedIndex(node, context), nodeNameFor(node));
}

function scopeFor(element, root, context) {
  // The patch root anchors the scope so attached source nodes and detached target nodes agree.
  if (!element || element === root || !element.parentElement) return rootScope;
  const marker = markerFor(element);
  if (marker !== undefined) return keyToken(element, marker, root, context);
  const id = idFor(element);
  if (id) return encode("id", id);
  return unkeyedToken(element, root, context);
}

function computeNodeKey(node, root, context) {
  if (!isElementNode(node) || insideAdapter(node)) return undefined;
  const marker = markerFor(node);
  if (marker !== undefined) return keyToken(node, marker, root, context);
  const id = idFor(node);
  if (id) return encode("id", id);
  return unkeyedToken(node, root, context);
}

export function nodeKey(node, root) {
  return computeNodeKey(node, root);
}

export function createNodeKey(root) {
  const context = { children: new WeakMap() };
  return node => computeNodeKey(node, root, context);
}
