import { childNodesOf, elementChildren, isElementNode, matchesSelector } from "./dom.mjs";
import {
  markPortalElements,
  portalOwner,
  unmarkPortalElement,
  unmarkPortalElements,
} from "./ownership.mjs";

function defaultParseContent(doc, target, markup) {
  const range = doc.createRange();
  range.selectNodeContents(target);
  return range.createContextualFragment(markup);
}

export function createPortalContent({ root, componentSelector, hooks = {}, document: documentRef } = {}) {
  function resolveDocument() {
    return documentRef ?? root?.ownerDocument ?? (typeof document === "undefined" ? undefined : document);
  }

  function parseContent(target, markup) {
    const activeDocument = resolveDocument();
    if (typeof hooks.parseContent === "function") {
      return hooks.parseContent(markup, target, activeDocument);
    }
    return defaultParseContent(activeDocument, target, markup);
  }

  function collectOwnedElements(node, result) {
    if (!isElementNode(node)) return;
    if (matchesSelector(node, componentSelector)) return;
    if (portalOwner(node) === root) result.add(node);
    for (const child of elementChildren(node)) collectOwnedElements(child, result);
  }

  function sync(state) {
    markPortalElements(root, state.nodes, componentSelector);
    const current = new Set();
    for (const node of state.nodes) collectOwnedElements(node, current);
    for (const element of state.marked) {
      if (!current.has(element)) unmarkPortalElement(root, element);
    }
    state.marked = current;
  }

  function mount(state, content, { parseContent: parse = parseContent } = {}) {
    const target = state.target;
    const activeDocument = resolveDocument();
    const anchors = {
      start: activeDocument.createComment(""),
      end: activeDocument.createComment(""),
    };
    target.appendChild(anchors.start);
    target.appendChild(anchors.end);
    const parsed = parse(target, content);
    const nodes = Array.isArray(parsed) ? [...parsed] : childNodesOf(parsed);
    for (const node of nodes) target.insertBefore(node, anchors.end);
    state.anchors = anchors;
    state.nodes = nodes;
    state.mounted = true;
    state.mountedContent = content;
    sync(state);
  }

  function patch(state, content, { parseContent: parse = parseContent, patchChildren, suspend, resume } = {}) {
    const target = state.target;
    const { end } = state.anchors;
    const activeDocument = resolveDocument();
    const oldBox = activeDocument.createElement("div");
    const newBox = activeDocument.createElement("div");
    const parsed = parse(target, content);
    const newNodes = Array.isArray(parsed) ? [...parsed] : childNodesOf(parsed);
    for (const node of newNodes) newBox.appendChild(node);
    const oldNodes = [...state.nodes];
    target.insertBefore(oldBox, oldNodes[0] ?? end);
    for (const node of oldNodes) oldBox.appendChild(node);
    const parked = suspend ? suspend() : undefined;
    const restore = nodes => {
      for (const node of nodes) {
        if (oldBox.parentNode) oldBox.parentNode.insertBefore(node, oldBox);
        else target.insertBefore(node, end);
      }
    };
    let desired;
    let failed = false;
    try {
      patchChildren?.(oldBox, newBox);
      desired = [...oldBox.childNodes];
      restore(desired);
    } catch (error) {
      failed = true;
      desired = [...oldBox.childNodes];
      restore(desired);
      throw error;
    } finally {
      if (oldBox.parentNode) oldBox.parentNode.removeChild(oldBox);
      if (resume) resume(parked);
      if (failed) {
        state.nodes = desired;
        sync(state);
      }
    }
    state.nodes = desired;
    state.mountedContent = content;
    sync(state);
    return desired;
  }

  function unmount(state) {
    if (!state.mounted && !state.anchors && state.nodes.length === 0) return null;
    const target = state.target;
    const nodes = [...state.nodes];
    for (const node of nodes) hooks.detachSubtree?.(node);
    for (const element of state.marked) unmarkPortalElement(root, element);
    state.marked.clear();
    unmarkPortalElements(root, nodes);
    for (const node of nodes) {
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
    return target;
  }

  return { parseContent, sync, mount, patch, unmount };
}
