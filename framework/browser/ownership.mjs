const componentSelector = "[data-ruby-component]";
const portalOwners = new WeakMap();
const elementsByOwner = new WeakMap();
const componentScopes = new WeakMap();

function elementChildren(node) {
  if (!node) return [];
  if (node.children) return Array.from(node.children);
  if (node.childNodes) return Array.from(node.childNodes).filter(child => child?.nodeType === 1);
  return [];
}

function isElement(node) {
  return !!node && (node.nodeType === 1 || (node.nodeType === undefined && typeof node.getAttribute === "function"));
}

function matchesSelector(node, selector) {
  if (typeof node.matches === "function") return node.matches(selector);
  if (typeof node.getAttribute === "function") {
    if (selector === componentSelector) return node.getAttribute("data-ruby-component") !== null;
    const attribute = selector.match(/^\[([^\]]+)\]$/);
    if (attribute) return node.getAttribute(attribute[1]) !== null;
  }
  return false;
}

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
  const attribute = typeof root.getAttribute === "function" ? root.getAttribute("data-ruby-scope") : null;
  return attribute ?? undefined;
}

function scopeIncludes(scope, key) {
  if (typeof scope !== "string" || scope.length === 0 || typeof key !== "string") return false;
  return key === scope || (key.startsWith(scope) && key.charAt(scope.length) === "_");
}

function parentElementOf(node) {
  if (!node) return null;
  if (node.parentElement) return node.parentElement;
  return node.parentNode?.nodeType === 1 ? node.parentNode : null;
}

function nearestScopedRoot(element, key, selector) {
  let current = parentElementOf(element);
  while (current) {
    if (matchesSelector(current, selector) && scopeIncludes(componentScope(current), key)) return current;
    current = parentElementOf(current);
  }
  return null;
}

function hasScopedRoot(element, selector) {
  let current = parentElementOf(element);
  while (current) {
    if (matchesSelector(current, selector) &&
        typeof componentScope(current) === "string" && componentScope(current).length > 0) return true;
    current = parentElementOf(current);
  }
  return false;
}

export function ownsPortalPlaceholder(root, placeholder, selector = componentSelector) {
  if (!root || !placeholder) return false;
  const marked = portalOwner(placeholder);
  if (marked) return marked === root;
  const key = typeof placeholder.getAttribute === "function" ? placeholder.getAttribute("data-ruby-portal") : null;
  const scoped = nearestScopedRoot(placeholder, key, selector);
  if (scoped) return scoped === root;
  if (hasScopedRoot(placeholder, selector)) return scopeIncludes(componentScope(root), key);
  return ownedBy(root, placeholder, selector);
}

export function markPortalElement(root, element) {
  if (!root || !isElement(element)) return;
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
  if (isElement(node)) {
    if (matchesSelector(node, selector)) return;
    const owner = portalOwners.get(node);
    if (owner && owner !== root) return;
    markPortalElement(root, node);
  }
  for (const child of elementChildren(node)) markTree(root, child, selector);
}

export function markPortalElements(root, nodes, selector = componentSelector) {
  if (!nodes) return;
  if (nodes.nodeType !== undefined || typeof nodes.getAttribute === "function") {
    markTree(root, nodes, selector);
    return;
  }
  for (const node of nodes) markTree(root, node, selector);
}

export function markPortalTree(root, node, selector = componentSelector) {
  markTree(root, node, selector);
  return node;
}

export function unmarkPortalElement(root, element) {
  if (!root || !element) return;
  if (portalOwners.get(element) === root) portalOwners.delete(element);
  const elements = elementsByOwner.get(root);
  if (elements) elements.delete(element);
}

function unmarkTree(root, node) {
  if (!node) return;
  if (isElement(node)) {
    if (portalOwners.get(node) === root) portalOwners.delete(node);
    elementsByOwner.get(root)?.delete(node);
  }
  for (const child of elementChildren(node)) unmarkTree(root, child);
}

export function unmarkPortalElements(root, nodes) {
  if (!nodes) return;
  if (nodes.nodeType !== undefined || typeof nodes.getAttribute === "function") {
    unmarkTree(root, nodes);
    return;
  }
  for (const node of nodes) unmarkTree(root, node);
}

export function unmarkPortalTree(root, nodes) {
  unmarkPortalElements(root, nodes);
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
  if (!root) return false;
  if (!element) return false;
  if (element === root) return true;
  if (portalOwners.has(element)) return portalOwners.get(element) === root;

  const closest = typeof element.closest === "function" ? element.closest(selector) : null;
  if (closest && closest !== root) return false;
  if (closest === root) {
    if (typeof root.contains === "function") return root.contains(element);
    return true;
  }
  if (typeof root.contains === "function") return root.contains(element);
  return false;
}

export function markPortalContent(root, nodes, selector = componentSelector) {
  markPortalElements(root, nodes, selector);
}

export { portalOwners };
