import {
  markPortalElements,
  ownedBy,
  portalOwner,
  releaseOwner,
  unmarkPortalElement,
  unmarkPortalTree,
} from "./ownership.mjs";

const portalTemplateSelector = "template[data-ruby-portal]";
const defaultComponentSelector = "[data-ruby-component]";
const activeManagers = new Set();

function isElementNode(node) {
  return !!node && (node.nodeType === 1 || (node.nodeType === undefined && typeof node.getAttribute === "function"));
}

function childNodesOf(node) {
  return node?.childNodes ? Array.from(node.childNodes) : [];
}

function matchesSelector(node, selector) {
  if (!node || typeof node.getAttribute !== "function") return false;
  if (typeof node.matches === "function") return node.matches(selector);
  if (selector === portalTemplateSelector) {
    return nodeNameOf(node) === "TEMPLATE" && node.getAttribute("data-ruby-portal") !== null;
  }
  const attribute = selector.match(/^\[([^\]]+)\]$/);
  return attribute ? node.getAttribute(attribute[1]) !== null : false;
}

function nodeNameOf(node) {
  return String(node?.nodeName || node?.tagName || "").toUpperCase();
}

function describePortalTarget(kind, target) {
  if (kind === "body") return "document.body";
  return `${kind} ${JSON.stringify(target ?? "")}`;
}

export function resolvePortalTarget(doc, kind, target) {
  if (!doc) throw new Error("Portal requires a document");
  switch (kind) {
    case "body":
      return doc.body ?? null;
    case "selector": {
      if (typeof target !== "string" || target.trim() === "") {
        throw new Error(`Invalid Portal selector ${JSON.stringify(target ?? "")}: selector must be a non-empty string`);
      }
      try {
        return doc.querySelector(target) ?? null;
      } catch (error) {
        throw new Error(`Invalid Portal selector ${JSON.stringify(target)}: ${error?.message ?? String(error)}`);
      }
    }
    case "id": {
      if (typeof target !== "string" || target === "") {
        throw new Error(`Invalid Portal id target ${JSON.stringify(target ?? "")}: id must be a non-empty string`);
      }
      if (typeof doc.getElementById === "function") {
        const element = doc.getElementById(target);
        if (element) return element;
      }
      if (typeof doc.querySelectorAll === "function") {
        for (const element of doc.querySelectorAll("[id]")) {
          const id = typeof element.getAttribute === "function" ? element.getAttribute("id") : element.id;
          if (id === target) return element;
        }
      }
      return null;
    }
    default:
      throw new Error(`Invalid Portal target kind ${JSON.stringify(kind ?? "")}`);
  }
}

function defaultParseContent(doc, target, markup) {
  if (typeof doc.createRange === "function") {
    const range = doc.createRange();
    if (typeof range.selectNodeContents === "function") range.selectNodeContents(target);
    else if (typeof range.setStart === "function") range.setStart(target, 0);
    if (typeof range.createContextualFragment === "function") {
      return range.createContextualFragment(markup);
    }
  }
  if (typeof doc.createElement === "function") {
    const template = doc.createElement("template");
    template.innerHTML = markup;
    return template.content ?? template;
  }
  throw new Error("Portal content cannot be parsed in this document");
}

function keyedToken(node) {
  if (!isElementNode(node)) return null;
  const attribute = typeof node.getAttribute === "function" ? node.getAttribute("data-ruby-key") : null;
  if (attribute !== null && attribute !== undefined) return `key\u0000${attribute}`;
  const id = typeof node.getAttribute === "function" ? node.getAttribute("id") : null;
  if (id) return `id\u0000${id}`;
  return null;
}

function compatibleNodes(oldNode, newNode) {
  if (!oldNode || !newNode) return false;
  if (oldNode.nodeType !== newNode.nodeType) return false;
  if (oldNode.nodeType === 1) return nodeNameOf(oldNode) === nodeNameOf(newNode);
  return oldNode.nodeType === 3 || oldNode.nodeType === 8;
}

function isDisconnected(node) {
  if (!node) return true;
  if (node.isConnected === false) return true;
  if (node.isConnected === undefined && !node.parentNode) return true;
  return false;
}

export function createPortalManager({
  root,
  signal,
  document: doc,
  morphdom,
  hooks = {},
  componentSelector = defaultComponentSelector,
} = {}) {
  if (!root) throw new Error("Portal manager requires a root element");
  const documentRef = doc ?? (typeof document === "undefined" ? undefined : document);
  const states = new Map();
  const targetCounts = new Map();
  let managerMorphdom = morphdom;
  let disposed = false;

  function resolveDocument() {
    return documentRef ?? root.ownerDocument ?? (typeof document === "undefined" ? undefined : document);
  }

  function parseContent(target, markup) {
    const activeDocument = resolveDocument();
    if (typeof hooks.parseContent === "function") {
      return hooks.parseContent(markup, target, activeDocument);
    }
    return defaultParseContent(activeDocument, target, markup);
  }

  function acquireTarget(target) {
    if (!target) return;
    const count = targetCounts.get(target) ?? 0;
    targetCounts.set(target, count + 1);
    if (count === 0) hooks.onPortalTargetMounted?.(target);
  }

  function releaseTarget(target) {
    if (!target) return;
    const count = targetCounts.get(target) ?? 0;
    if (count <= 1) {
      targetCounts.delete(target);
      hooks.onPortalTargetUnmounted?.(target);
    } else {
      targetCounts.set(target, count - 1);
    }
  }

  function collectOwnedElements(node, result) {
    if (!isElementNode(node)) return;
    if (matchesSelector(node, componentSelector)) return;
    if (portalOwner(node) === root) result.add(node);
    for (const child of childNodesOf(node)) collectOwnedElements(child, result);
  }

  function syncStateOwnership(state) {
    markPortalElements(root, state.nodes, componentSelector);
    const current = new Set();
    for (const node of state.nodes) collectOwnedElements(node, current);
    for (const element of state.marked) {
      if (!current.has(element)) unmarkPortalElement(root, element);
    }
    state.marked = current;
  }

  function unmountContent(state) {
    if (!state.mounted && !state.anchors && state.nodes.length === 0) return;
    const target = state.target;
    const nodes = [...state.nodes];
    for (const node of nodes) hooks.detachSubtree?.(node);
    for (const element of state.marked) unmarkPortalElement(root, element);
    state.marked.clear();
    for (const node of nodes) {
      unmarkPortalTree(root, node);
      if (node.parentNode) node.parentNode.removeChild(node);
    }
    if (state.anchors) {
      for (const anchor of [state.anchors.start, state.anchors.end]) {
        if (anchor?.parentNode) anchor.parentNode.removeChild(anchor);
      }
    }
    state.anchors = null;
    state.nodes = [];
    state.mounted = false;
    state.mountedContent = undefined;
    releaseTarget(target);
  }

  function destroyState(state) {
    for (const child of [...state.children]) {
      state.children.delete(child);
      child.parent = null;
      destroyState(child);
    }
    unmountContent(state);
    state.target = null;
    if (state.parent) {
      state.parent.children.delete(state);
      state.parent = null;
    }
    states.delete(state.key);
  }

  function unmountStateContent(state, { destroyChildren = false } = {}) {
    if (destroyChildren) {
      for (const child of [...state.children]) {
        state.children.delete(child);
        child.parent = null;
        destroyState(child);
      }
    }
    unmountContent(state);
  }

  function attachParent(state, parent) {
    if (state.parent === parent || state.parent === (parent ?? null)) return;
    if (state.parent) state.parent.children.delete(state);
    state.parent = parent ?? null;
    if (state.parent) state.parent.children.add(state);
  }

  function patchElement(oldElement, newElement) {
    if (typeof hooks.patchElement === "function") return hooks.patchElement(oldElement, newElement);
    if (typeof managerMorphdom === "function") return managerMorphdom(oldElement, newElement);
    return newElement;
  }

  function removeUnmatched(oldNode) {
    hooks.detachSubtree?.(oldNode);
    unmarkPortalTree(root, oldNode);
    if (oldNode.parentNode) oldNode.parentNode.removeChild(oldNode);
  }

  function positionNodes(target, anchors, desired) {
    let current = anchors.start.nextSibling;
    for (const node of desired) {
      if (node === current) {
        current = current.nextSibling;
        continue;
      }
      const reference = current && current !== anchors.end ? current : anchors.end;
      target.insertBefore(node, reference);
    }
    while (current && current !== anchors.end) {
      const next = current.nextSibling;
      if (current.parentNode) current.parentNode.removeChild(current);
      current = next;
    }
  }

  function patchContent(state, content, activeMorphdom) {
    managerMorphdom = activeMorphdom ?? managerMorphdom;
    const target = state.target;
    const { start, end } = state.anchors;
    const parsed = parseContent(target, content);
    const newNodes = Array.isArray(parsed) ? [...parsed] : childNodesOf(parsed);
    const oldNodes = [...state.nodes];

    const oldKeyed = new Map();
    const oldUnkeyed = [];
    for (const node of oldNodes) {
      const token = keyedToken(node);
      if (token) {
        if (!oldKeyed.has(token)) oldKeyed.set(token, []);
        oldKeyed.get(token).push(node);
      } else {
        oldUnkeyed.push(node);
      }
    }

    const matches = new Map();
    const matchedOld = new Set();
    let unkeyedCursor = 0;
    for (const node of newNodes) {
      const token = keyedToken(node);
      if (token) {
        const candidates = oldKeyed.get(token);
        if (!candidates) continue;
        for (let index = 0; index < candidates.length; index++) {
          const candidate = candidates[index];
          if (!compatibleNodes(candidate, node)) continue;
          matches.set(node, candidate);
          matchedOld.add(candidate);
          candidates.splice(index, 1);
          break;
        }
      } else {
        const candidate = oldUnkeyed[unkeyedCursor++];
        if (candidate && !matchedOld.has(candidate) && compatibleNodes(candidate, node)) {
          matches.set(node, candidate);
          matchedOld.add(candidate);
        }
      }
    }

    const nestedParked = suspendNestedTargets(state);
    let desired;
    try {
      for (const oldNode of oldNodes) {
        if (!matchedOld.has(oldNode)) removeUnmatched(oldNode);
      }

      desired = [];
      for (const newNode of newNodes) {
        const oldNode = matches.get(newNode);
        if (!oldNode) {
          desired.push(newNode);
          continue;
        }
        if (oldNode.nodeType === 3 || oldNode.nodeType === 8) {
          if (oldNode.nodeValue !== newNode.nodeValue) oldNode.nodeValue = newNode.nodeValue;
          desired.push(oldNode);
          continue;
        }
        const patched = patchElement(oldNode, newNode);
        if (patched && patched !== oldNode) {
          hooks.detachSubtree?.(oldNode);
          unmarkPortalTree(root, oldNode);
          if (oldNode.parentNode) oldNode.parentNode.removeChild(oldNode);
          desired.push(patched);
        } else {
          desired.push(oldNode);
        }
      }

      positionNodes(target, { start, end }, desired);
    } finally {
      resumeNestedTargets(nestedParked);
    }
    state.nodes = desired;
    state.mountedContent = content;
    syncStateOwnership(state);
  }

  function mountContent(state, content, activeMorphdom) {
    managerMorphdom = activeMorphdom ?? managerMorphdom;
    const target = state.target;
    const activeDocument = resolveDocument();
    const anchors = {
      start: activeDocument.createComment(""),
      end: activeDocument.createComment(""),
    };
    target.appendChild(anchors.start);
    target.appendChild(anchors.end);
    const parsed = parseContent(target, content);
    const nodes = Array.isArray(parsed) ? [...parsed] : childNodesOf(parsed);
    for (const node of nodes) target.insertBefore(node, anchors.end);
    state.anchors = anchors;
    state.nodes = nodes;
    state.mounted = true;
    state.mountedContent = content;
    syncStateOwnership(state);
    acquireTarget(target);
  }

  function placeholderChildren(state) {
    const placeholders = [];
    const visit = node => {
      if (!node || !isElementNode(node)) return;
      if (matchesSelector(node, portalTemplateSelector)) placeholders.push(node);
      for (const child of childNodesOf(node)) visit(child);
    };
    for (const node of state.nodes) visit(node);
    return placeholders;
  }

  function processContent(state, parentVisited, activeMorphdom) {
    for (const placeholder of placeholderChildren(state)) {
      if (!ownedBy(root, placeholder, componentSelector)) continue;
      processPlaceholder(placeholder, state, parentVisited, activeMorphdom);
    }
  }

  function processPlaceholder(placeholder, parent, visited, activeMorphdom) {
    const key = placeholder.getAttribute("data-ruby-portal");
    if (!key) throw new Error("Portal placeholder is missing data-ruby-portal");
    if (visited.has(key)) return;
    visited.add(key);

    let state = states.get(key);
    if (!state) {
      state = {
        key,
        children: new Set(),
        parent: null,
        descriptor: undefined,
        warnedMissing: false,
        mounted: false,
        mountedContent: undefined,
        anchors: null,
        nodes: [],
        marked: new Set(),
        target: null,
        kind: undefined,
        targetValue: undefined,
        development: false,
        placeholder: null,
      };
      states.set(key, state);
    }
    state.placeholder = placeholder;
    attachParent(state, parent);

    const kind = placeholder.getAttribute("data-ruby-portal-kind");
    const targetValue = kind === "body" ? undefined : placeholder.getAttribute("data-ruby-portal-target");
    const content = placeholder.getAttribute("data-ruby-portal-content") ?? "";
    const development = typeof placeholder.hasAttribute === "function"
      ? placeholder.hasAttribute("data-ruby-portal-development")
      : placeholder.getAttribute("data-ruby-portal-development") !== null;
    const descriptor = `${kind}\u0000${kind === "body" ? "" : targetValue ?? ""}`;
    if (state.descriptor !== undefined && state.descriptor !== descriptor) {
      unmountStateContent(state, { destroyChildren: true });
      state.warnedMissing = false;
    }
    state.descriptor = descriptor;
    state.kind = kind;
    state.targetValue = targetValue;
    state.development = development;
    state.contentMarkup = content;

    const target = resolvePortalTarget(resolveDocument(), kind, targetValue);
    if (state.target !== target) {
      if (state.mounted || state.anchors) unmountStateContent(state, { destroyChildren: true });
      state.target = target;
    }
    if (!target) {
      if (state.mounted || state.anchors) unmountStateContent(state, { destroyChildren: true });
      state.target = null;
      if (development && !state.warnedMissing) {
        console.warn(
          `Facet warning: Portal ${key} target ${describePortalTarget(kind, targetValue)} was not found`,
        );
        state.warnedMissing = true;
      }
      return;
    }
    if (!state.mounted) {
      mountContent(state, content, activeMorphdom);
      state.warnedMissing = false;
    } else if (state.mountedContent !== content) {
      patchContent(state, content, activeMorphdom);
      state.warnedMissing = false;
    }
    processContent(state, visited, activeMorphdom);
  }

  function insideMountedContent(node) {
    for (const state of states.values()) {
      if (!state.mounted) continue;
      for (const top of state.nodes) {
        if (top === node || top.contains?.(node)) return true;
      }
    }
    return false;
  }


  function suspendTargets(shouldSuspend) {
    const parked = [];
    for (const state of states.values()) {
      if (!state.mounted || !state.anchors || !state.target) continue;
      if (typeof shouldSuspend === "function" && !shouldSuspend(state.target, state)) continue;
      if (!state.anchors.start.parentNode) continue;
      for (const anchor of [state.anchors.start, state.anchors.end]) {
        if (anchor.parentNode) anchor.parentNode.removeChild(anchor);
      }
      for (const node of state.nodes) {
        if (node.parentNode) node.parentNode.removeChild(node);
      }
      parked.push({ state, target: state.target, anchors: state.anchors, nodes: state.nodes });
    }
    return parked;
  }

  function targetInsideNodes(nodes, target) {
    if (!target) return false;
    return nodes.some(node => node === target || node.contains?.(target));
  }

  function suspendNestedTargets(state) {
    const groups = [];
    const own = suspendTargets((target, candidate) => candidate !== state && targetInsideNodes(state.nodes, target));
    if (own.length) groups.push({ resume: resumeTargets, entries: own });
    for (const manager of activeManagers) {
      if (manager === coordinator) continue;
      const entries = manager.suspendWithin(state.nodes);
      if (entries?.length) groups.push({ resume: manager.resume, entries });
    }
    return groups;
  }

  function resumeNestedTargets(groups) {
    let remaining = [...(groups ?? [])];
    let progressed = true;
    while (remaining.length && progressed) {
      progressed = false;
      for (const group of remaining) {
        if (group.resume(group.entries) > 0) progressed = true;
      }
    }
  }

  function resumeTargets(parked) {
    let remaining = [...(parked ?? [])];
    let progressed = true;
    let restoredCount = 0;
    while (remaining.length && progressed) {
      progressed = false;
      const pending = [];
      for (const entry of remaining) {
        const { state, target, anchors, nodes } = entry;
        if (state.target !== target || !state.mounted || state.anchors !== anchors) continue;
        if (anchors.start.parentNode === target && anchors.end.parentNode === target) continue;
        if (isDisconnected(target)) {
          pending.push(entry);
          continue;
        }
        target.appendChild(anchors.start);
        target.appendChild(anchors.end);
        for (const node of nodes) target.insertBefore(node, anchors.end);
        progressed = true;
        restoredCount++;
      }
      remaining = pending;
    }
    return restoredCount;
  }

  function reconcile(activeMorphdom) {
    if (disposed || signal?.aborted) return;
    managerMorphdom = activeMorphdom ?? managerMorphdom;
    const visited = new Set();
    const candidates = typeof root.querySelectorAll === "function"
      ? Array.from(root.querySelectorAll(portalTemplateSelector))
      : [];
    for (const placeholder of candidates) {
      if (insideMountedContent(placeholder)) continue;
      if (!ownedBy(root, placeholder, componentSelector)) continue;
      processPlaceholder(placeholder, null, visited, managerMorphdom);
    }
    for (const state of [...states.values()]) {
      if (!states.has(state.key) || visited.has(state.key)) continue;
      destroyState(state);
    }
  }

  function prune() {
    if (disposed || signal?.aborted) return;
    for (const state of [...states.values()]) {
      if (!states.has(state.key)) continue;
      if (!state.mounted && !state.anchors) continue;
      if (!isDisconnected(state.target)) continue;
      unmountStateContent(state, { destroyChildren: true });
      state.target = null;
    }
  }

  function unmountAll() {
    if (disposed) return;
    disposed = true;
    activeManagers.delete(coordinator);
    for (const state of [...states.values()]) {
      if (states.has(state.key)) destroyState(state);
    }
    states.clear();
    for (const target of [...targetCounts.keys()]) {
      targetCounts.delete(target);
      hooks.onPortalTargetUnmounted?.(target);
    }
    releaseOwner(root);
  }

  const coordinator = {
    suspendWithin(nodes) {
      if (disposed) return [];
      return suspendTargets(target => targetInsideNodes(nodes, target));
    },
    resume(entries) {
      return resumeTargets(entries);
    },
  };
  activeManagers.add(coordinator);

  signal?.addEventListener("abort", unmountAll, { once: true });

  return { reconcile, prune, unmountAll, suspendTargets, resumeTargets };
}
