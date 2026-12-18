export function isElementNode(node) {
  return !!node && node.nodeType === 1;
}

export function childNodesOf(node) {
  return Array.from(node.childNodes);
}

export function containsNode(node, other) {
  if (node === other) return true;
  return !!node && typeof node.contains === "function" && node.contains(other);
}

export function elementChildren(node) {
  return node?.children ? Array.from(node.children) : [];
}

export function matchesSelector(node, selector) {
  return typeof node.matches === "function" && node.matches(selector);
}

export function nodeNameOf(node) {
  return String(node.nodeName).toUpperCase();
}
