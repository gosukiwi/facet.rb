import { elementChildren, isElementNode, matchesSelector } from "./dom.mjs";

const componentSelector = "[data-ruby-component]";
const portalOwners = new WeakMap();
const elementsByOwner = new WeakMap();
const componentScopes = new WeakMap();

export function portalOwner(element) {
  return element ? portalOwners.get(element) : undefined;
}

export function setComponentScope(root, scope) {
  if (!root) return;
  if (typeof scope === "string" && scope.length > 0) componentScopes.set(root, scope);
  else componentScopes.delete(root);
}

export function componentScope(root) {
  if (!root) return undefined;
  const stored = componentScopes.get(root);
  if (stored !== undefined) return stored;
  return root.getAttribute("data-ruby-scope") ?? undefined;
}

export function releaseComponentScope(root) {
  if (!root) return;
  componentScopes.delete(root);
}

export function ownsPortalPlaceholder(root, placeholder, selector = componentSelector, scope = componentScope(root)) {
  if (!root || !placeholder) return false;
  const marked = portalOwner(placeholder);
  if (marked) return marked === root;
  const author = placeholder.getAttribute("data-ruby-portal-owner");
  if (typeof author === "string" && author.length > 0) return scope === author;
  return ownedBy(root, placeholder, selector);
}

export function markPortalElement(root, element) {
  if (!root || !isElementNode(element)) return;
  const existing = portalOwners.get(element);
  if (existing) return;
  portalOwners.set(element, root);
  let elements = elementsByOwner.get(root);
  if (!elements) {
    elements = new Set();
    elementsByOwner.set(root, elements);
  }
  elements.add(element);
}

function markTree(root, node, selector) {
  if (!node) return;
  if (isElementNode(node)) {
    if (matchesSelector(node, selector)) return;
    const owner = portalOwners.get(node);
    if (owner && owner !== root) return;
    markPortalElement(root, node);
  }
  for (const child of elementChildren(node)) markTree(root, child, selector);
}

export function markPortalElements(root, nodes, selector = componentSelector) {
  if (!nodes) return;
  for (const node of nodes) markTree(root, node, selector);
}

export function unmarkPortalElement(root, element) {
  if (!root || !element) return;
  if (portalOwners.get(element) === root) portalOwners.delete(element);
  const elements = elementsByOwner.get(root);
  if (elements) elements.delete(element);
}

function unmarkTree(root, node) {
  if (!node) return;
  if (isElementNode(node)) {
    if (portalOwners.get(node) === root) portalOwners.delete(node);
    elementsByOwner.get(root)?.delete(node);
  }
  for (const child of elementChildren(node)) unmarkTree(root, child);
}

export function unmarkPortalElements(root, nodes) {
  if (!nodes) return;
  for (const node of nodes) unmarkTree(root, node);
}

export function releaseOwner(root) {
  if (!root) return;
  const elements = elementsByOwner.get(root);
  if (!elements) return;
  for (const element of elements) {
    if (portalOwners.get(element) === root) portalOwners.delete(element);
  }
  elementsByOwner.delete(root);
}

export function ownedElements(root) {
  if (!root) return [];
  const elements = elementsByOwner.get(root);
  return elements ? Array.from(elements) : [];
}

export function ownedBy(root, element, selector = componentSelector) {
  if (!root || !element) return false;
  if (element === root) return true;
  if (portalOwners.has(element)) return portalOwners.get(element) === root;
  const closest = element.closest(selector);
  if (closest && closest !== root) return false;
  return root.contains(element);
}
