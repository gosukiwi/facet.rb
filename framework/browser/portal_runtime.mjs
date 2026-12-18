import { portalOwner } from "./ownership.mjs";

export function isExternalPortalTarget(root, target) {
  if (!target || target === root) return false;
  if (typeof root.contains === "function" && root.contains(target)) return false;
  return typeof target.addEventListener === "function";
}

export function portalContentTouched(root, event) {
  const path = typeof event?.composedPath === "function" ? event.composedPath() : [];
  for (const node of path) {
    if (node && node.nodeType === 1 && portalOwner(node) === root) return true;
  }
  return false;
}

export function createPortalTargetListeners({ root, eventTypes, handledEvents, onEvent }) {
  const attached = new Set();
  const listener = event => {
    if (handledEvents?.has(event)) return;
    if (!portalContentTouched(root, event)) return;
    onEvent(event);
  };

  function attach(target) {
    if (!isExternalPortalTarget(root, target) || attached.has(target)) return false;
    for (const type of eventTypes) {
      target.addEventListener(type, listener, { capture: type !== "submit", passive: false });
    }
    attached.add(target);
    return true;
  }

  function detach(target) {
    if (!attached.has(target)) return false;
    for (const type of eventTypes) {
      target.removeEventListener(type, listener, { capture: type !== "submit" });
    }
    attached.delete(target);
    return true;
  }

  function clear() {
    for (const target of [...attached]) detach(target);
  }

  return {
    attach,
    detach,
    clear,
    listener,
    targets: () => [...attached],
  };
}
