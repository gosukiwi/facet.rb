import { containsNode, elementChildren, isElementNode, matchesSelector } from "./dom.mjs";
import { createNodeKey } from "./dom_keys.mjs";
import { ownsPortalPlaceholder, releaseOwner } from "./ownership.mjs";
import { createPortalContent } from "./portal_content.mjs";
import { describePortalTarget, resolvePortalTarget } from "./portal_target.mjs";

export { resolvePortalTarget };

const portalTemplateSelector = "template[data-ruby-portal]";
const defaultComponentSelector = "[data-ruby-component]";
const activeManagers = new Set();

function isDisconnected(node) {
  return !node || !node.isConnected;
}

function resumeGroups(groups) {
  let remaining = [...(groups ?? [])];
  let progressed = true;
  while (remaining.length && progressed) {
    progressed = false;
    for (const group of remaining) {
      if (group.resume(group.entries) > 0) progressed = true;
    }
  }
}

export function createPortalManager({
  root,
  signal,
  document: doc,
  morphdom,
  hooks = {},
  componentSelector = defaultComponentSelector,
  scope,
} = {}) {
  if (!root) throw new Error("Portal manager requires a root element");
  const documentRef = doc ?? (typeof document === "undefined" ? undefined : document);
  const states = new Map();
  const targetCounts = new Map();
  const contentOps = createPortalContent({ root, componentSelector, hooks, document: documentRef });
  let managerMorphdom = morphdom;
  let disposed = false;

  function resolveDocument() {
    return documentRef ?? root.ownerDocument ?? (typeof document === "undefined" ? undefined : document);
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

  function unmountContent(state) {
    const target = contentOps.unmount(state);
    if (target) releaseTarget(target);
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

  function patchChildren(oldBox, newBox) {
    if (typeof hooks.patchChildren === "function") return hooks.patchChildren(oldBox, newBox);
    if (typeof managerMorphdom === "function") {
      const getNodeKey = createNodeKey(oldBox, [oldBox, newBox]);
      return managerMorphdom(oldBox, newBox, {
        childrenOnly: true,
        getNodeKey,
        onNodeDiscarded: node => hooks.detachSubtree?.(node),
      });
    }
    return undefined;
  }

  function placeholderChildren(state) {
    const placeholders = [];
    const visit = node => {
      if (!node || !isElementNode(node)) return;
      if (matchesSelector(node, portalTemplateSelector)) placeholders.push(node);
      for (const child of elementChildren(node)) visit(child);
    };
    for (const node of state.nodes) visit(node);
    return placeholders;
  }

  function processContent(state, parentVisited, activeMorphdom) {
    for (const placeholder of placeholderChildren(state)) {
      if (!ownsPortalPlaceholder(root, placeholder, componentSelector, scope)) continue;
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
    const development = placeholder.hasAttribute("data-ruby-portal-development");
    const descriptor = `${kind}\u0000${kind === "body" ? "" : targetValue ?? ""}`;
    if (state.descriptor !== undefined && state.descriptor !== descriptor) {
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
      managerMorphdom = activeMorphdom ?? managerMorphdom;
      contentOps.mount(state, content, { parseContent: contentOps.parseContent });
      acquireTarget(target);
      state.warnedMissing = false;
    } else if (state.mountedContent !== content) {
      managerMorphdom = activeMorphdom ?? managerMorphdom;
      contentOps.patch(state, content, {
        parseContent: contentOps.parseContent,
        patchChildren,
        suspend: () => suspendNestedTargets(state),
        resume: resumeGroups,
      });
      state.warnedMissing = false;
    }
    processContent(state, visited, activeMorphdom);
  }

  function insideMountedContent(node) {
    for (const state of states.values()) {
      if (!state.mounted) continue;
      for (const top of state.nodes) {
        if (containsNode(top, node)) return true;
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
    return nodes.some(node => containsNode(node, target));
  }

  function suspendNestedTargets(state) {
    const groups = [];
    const own = suspendTargets((target, candidate) => candidate !== state && targetInsideNodes(state.nodes, target));
    if (own.length) groups.push({ resume: resumeTargets, entries: own });
    for (const manager of activeManagers) {
      if (manager === self) continue;
      const entries = manager.suspendTargets(target => targetInsideNodes(state.nodes, target));
      if (entries.length) groups.push({ resume: manager.resumeTargets, entries });
    }
    return groups;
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
    const candidates = Array.from(root.querySelectorAll(portalTemplateSelector));
    for (const placeholder of candidates) {
      if (insideMountedContent(placeholder)) continue;
      if (!ownsPortalPlaceholder(root, placeholder, componentSelector, scope)) continue;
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
    activeManagers.delete(self);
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

  const self = { reconcile, prune, unmountAll, suspendTargets, resumeTargets };
  activeManagers.add(self);

  signal?.addEventListener("abort", unmountAll, { once: true });

  return self;
}

export function suspendPortalTargets(shouldSuspend) {
  const parked = [];
  for (const manager of activeManagers) {
    const entries = manager.suspendTargets(shouldSuspend);
    if (entries.length) parked.push({ resume: manager.resumeTargets, entries });
  }
  return parked;
}

export function resumePortalTargets(parked) {
  resumeGroups(parked);
}

export function prunePortalManagers() {
  for (const manager of activeManagers) manager.prune();
}
