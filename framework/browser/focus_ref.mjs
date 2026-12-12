import { insideAdapter } from "./javascript_adapters.mjs";

const componentSelector = "[data-ruby-component]";

export function findRef(root, name, selector = componentSelector) {
  const candidates = [root, ...root.querySelectorAll("[data-ruby-ref]")].filter(
    node => node.getAttribute("data-ruby-ref") === name && node.closest(selector) === root && !insideAdapter(node),
  );
  return candidates.length === 1 ? candidates[0] : null;
}

export function commitWithFocus(root, signal, takeFocus, patch) {
  const name = takeFocus();
  patch();
  if (!name || signal.aborted || !root.isConnected) return;
  const target = findRef(root, name);
  if (target && typeof target.focus === "function") target.focus();
}
