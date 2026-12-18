import { insideAdapter } from "./javascript_adapters.mjs";
import { ownedBy, ownedElements } from "./ownership.mjs";

const componentSelector = "[data-ruby-component]";

function defaultActiveElement(root) {
  if (root.ownerDocument) return root.ownerDocument.activeElement ?? null;
  return typeof document === "undefined" ? null : document.activeElement ?? null;
}

function ownedByRoot(root, element) {
  if (!root) return true;
  return ownedBy(root, element, componentSelector);
}

function isTextControl(element) {
  const name = String(element.tagName || element.nodeName || "").toUpperCase();
  return name === "INPUT" || name === "TEXTAREA";
}

function captureSelection(element) {
  if (!isTextControl(element)) return null;
  try {
    const { selectionStart, selectionEnd, selectionDirection } = element;
    if (typeof selectionStart !== "number" || typeof selectionEnd !== "number") return null;
    return {
      start: selectionStart,
      end: selectionEnd,
      direction: typeof selectionDirection === "string" ? selectionDirection : undefined,
    };
  } catch {
    return null;
  }
}

function restoreSelection(element, selection) {
  if (!selection || typeof element.setSelectionRange !== "function") return;
  try {
    if (selection.direction === undefined) element.setSelectionRange(selection.start, selection.end);
    else element.setSelectionRange(selection.start, selection.end, selection.direction);
  } catch {
    // Some input types reject selection ranges.
  }
}

export function captureFocus(element, root) {
  if (!element || typeof element.focus !== "function") return null;
  if (element.isConnected === false || !ownedByRoot(root, element)) return null;
  return { element, selection: captureSelection(element) };
}

export function restoreFocus(captured, root) {
  if (!captured?.element) return false;
  const { element, selection } = captured;
  if (typeof element.focus !== "function" || element.isConnected === false) return false;
  if (!ownedByRoot(root, element)) return false;
  element.focus();
  restoreSelection(element, selection);
  return true;
}

export function findRef(root, name, selector = componentSelector) {
  const nodes = [
    root,
    ...(typeof root.querySelectorAll === "function" ? root.querySelectorAll("[data-ruby-ref]") : []),
    ...ownedElements(root),
  ];
  const candidates = [];
  const seen = new Set();
  for (const node of nodes) {
    if (!node || seen.has(node)) continue;
    seen.add(node);
    if (node.getAttribute?.("data-ruby-ref") !== name) continue;
    if (!ownedBy(root, node, selector)) continue;
    if (insideAdapter(node)) continue;
    candidates.push(node);
  }
  return candidates.length === 1 ? candidates[0] : null;
}

export function commitWithFocus(root, signal, takeFocus, patch, activeElement = defaultActiveElement(root)) {
  const name = takeFocus();
  const focused = captureFocus(activeElement, root);
  patch();
  if (!signal.aborted && root.isConnected) restoreFocus(focused, root);
  if (!name || signal.aborted || !root.isConnected) return;
  const target = findRef(root, name);
  if (target && typeof target.focus === "function") target.focus();
}
