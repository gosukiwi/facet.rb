import { insideAdapter } from "./javascript_adapters.mjs";

const componentSelector = "[data-ruby-component]";

export function commitWithFocus(root, signal, takeFocus, patch) {
  const name = takeFocus();
  patch();
  if (!name || signal.aborted || !root.isConnected) return;
  const candidates = [root, ...root.querySelectorAll("[data-ruby-ref]")].filter(
    node => node.getAttribute("data-ruby-ref") === name && node.closest(componentSelector) === root && !insideAdapter(node),
  );
  if (candidates.length === 1 && typeof candidates[0].focus === "function") candidates[0].focus();
}
