export function isElementNode(node) {
  return !!node && node.nodeType === 1;
}

export function childNodesOf(node) {
  return Array.from(node.childNodes);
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
