import { isElementNode } from "./dom.mjs";
import { insideAdapter } from "./javascript_adapters.mjs";

const keyAttribute = "data-ruby-key";

function encode(type, ...parts) {
  const body = parts.map(part => `${String(part).length}:${part}`).join("");
  return `${type}|${body}`;
}

const rootScope = encode("root");
const outerScope = encode("outer");

function markerFor(node) {
  const marker = node.getAttribute(keyAttribute);
  return marker === null ? undefined : marker;
}

function idFor(node) {
  return node.getAttribute("id") || node.id || undefined;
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

function keyToken(scope, marker, occurrence) {
  return encode("key", scope, marker, occurrence);
}

function idToken(id) {
  return encode("id", id);
}

function unkeyedToken(scope, index, nodeName) {
  return encode("slot", scope, index, nodeName);
}

function nodeKeyToken(node, marker, root, context) {
  return keyToken(parentScopeFor(node, root, context), marker, occurrenceIndex(node, marker, context));
}

function nodeUnkeyedToken(node, root, context) {
  return unkeyedToken(parentScopeFor(node, root, context), unkeyedIndex(node, context), nodeNameFor(node));
}

function scopeFor(element, root, context) {
  // The patch root anchors the scope so attached source nodes and detached target nodes agree.
  if (!element || element === root || !element.parentElement) return rootScope;
  const marker = markerFor(element);
  if (marker !== undefined) return nodeKeyToken(element, marker, root, context);
  const id = idFor(element);
  if (id) return idToken(id);
  return nodeUnkeyedToken(element, root, context);
}

function computeNodeKey(node, root, context) {
  if (!isElementNode(node) || insideAdapter(node)) return undefined;
  const marker = markerFor(node);
  if (marker !== undefined) return nodeKeyToken(node, marker, root, context);
  const id = idFor(node);
  if (id) return idToken(id);
  return nodeUnkeyedToken(node, root, context);
}

export function nodeKey(node, root) {
  return computeNodeKey(node, root);
}

export function createNodeKey(root, excluded) {
  const context = { children: new WeakMap() };
  const skip = excluded ? new Set(excluded) : null;
  return node => {
    if (skip?.has(node)) return undefined;
    return computeNodeKey(node, root, context);
  };
}

export function createRangeNodeKey(nodes) {
  const keys = new Map();
  const markerCounts = new Map();
  let unkeyedCount = 0;
  for (const node of nodes) {
    if (!isElementNode(node)) continue;
    const marker = markerFor(node);
    const id = idFor(node);
    const adapterInternal = insideAdapter(node);
    const keyed = !adapterInternal && (marker !== undefined || !!id);
    if (!adapterInternal) {
      if (marker !== undefined) {
        keys.set(node, keyToken(rootScope, marker, markerCounts.get(marker) ?? 0));
      } else if (id) {
        keys.set(node, idToken(id));
      } else {
        keys.set(node, unkeyedToken(rootScope, unkeyedCount, nodeNameFor(node)));
      }
    }
    if (marker !== undefined) {
      markerCounts.set(marker, (markerCounts.get(marker) ?? 0) + 1);
    }
    if (!keyed) unkeyedCount++;
  }
  return node => keys.get(node);
}
