import test from "node:test";
import assert from "node:assert/strict";
import {
  createPortalTargetListeners,
  isExternalPortalTarget,
  portalContentTouched,
} from "../../framework/browser/portal_runtime.mjs";
import { markPortalElement, releaseOwner } from "../../framework/browser/ownership.mjs";

function fakeTarget() {
  const listeners = new Map();
  return {
    listeners,
    addEventListener(type, listener, options) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push({ listener, options });
    },
    removeEventListener(type, listener, options) {
      const entries = listeners.get(type) ?? [];
      listeners.set(type, entries.filter(entry =>
        entry.listener !== listener || entry.options.capture !== options.capture));
    },
    emit(type, event) {
      for (const entry of [...(listeners.get(type) ?? [])]) {
        entry.listener(event);
      }
    },
  };
}

test("external portal targets exclude the root, its descendants, and non-listeners", () => {
  const root = {};
  const inside = {};
  root.contains = node => node === inside;
  const external = fakeTarget();
  const nonListener = {};

  assert.equal(isExternalPortalTarget(root, null), false);
  assert.equal(isExternalPortalTarget(root, root), false);
  assert.equal(isExternalPortalTarget(root, inside), false);
  assert.equal(isExternalPortalTarget(root, nonListener), false);
  assert.equal(isExternalPortalTarget(root, external), true);
});

test("portal content event routing only matches path elements owned by the root", () => {
  const root = {};
  const foreign = {};
  const owned = { nodeType: 1 };
  const foreignNode = { nodeType: 1 };
  const unmarked = { nodeType: 1 };
  markPortalElement(root, owned);
  markPortalElement(foreign, foreignNode);
  const event = path => ({ composedPath: () => path });

  try {
    assert.equal(portalContentTouched(root, event([unmarked, owned])), true);
    assert.equal(portalContentTouched(root, event([foreignNode])), false);
    assert.equal(portalContentTouched(root, event([null, { nodeType: 3 }])), false);
    assert.equal(portalContentTouched(root, { composedPath: () => [] }), false);
    assert.equal(portalContentTouched(root, {}), false);
  } finally {
    releaseOwner(root);
    releaseOwner(foreign);
  }
  assert.equal(portalContentTouched(root, event([owned])), false);
});

test("portal target listeners attach once, route guarded events, detach, and clear", () => {
  const root = {};
  const inside = {};
  root.contains = node => node === inside;
  const target = fakeTarget();
  const eventTypes = ["click", "submit", "input"];
  const handledEvents = new WeakSet();
  const received = [];
  const registry = createPortalTargetListeners({
    root,
    eventTypes,
    handledEvents,
    onEvent: event => received.push(event),
  });

  assert.equal(registry.attach(inside), false);
  assert.equal(registry.attach(root), false);
  assert.equal(registry.attach(target), true);
  assert.equal(registry.attach(target), false);
  assert.deepEqual(registry.targets(), [target]);
  assert.equal(target.listeners.get("click").length, 1);
  assert.deepEqual(target.listeners.get("click")[0].options, { capture: true, passive: false });
  assert.deepEqual(target.listeners.get("submit")[0].options, { capture: false, passive: false });
  assert.deepEqual(target.listeners.get("input")[0].options, { capture: true, passive: false });

  const owned = { nodeType: 1 };
  markPortalElement(root, owned);
  const untouched = { composedPath: () => [] };
  const event = { composedPath: () => [owned] };
  target.emit("click", untouched);
  assert.deepEqual(received, []);
  target.emit("click", event);
  assert.deepEqual(received, [event]);

  const duplicate = { composedPath: () => [owned] };
  handledEvents.add(duplicate);
  target.emit("click", duplicate);
  assert.deepEqual(received, [event]);
  releaseOwner(root);

  assert.equal(registry.detach(target), true);
  assert.equal(registry.detach(target), false);
  assert.deepEqual(registry.targets(), []);
  for (const type of eventTypes) {
    assert.equal(target.listeners.get(type).length, 0);
  }

  assert.equal(registry.attach(target), true);
  assert.equal(registry.attach(target), false);
  registry.clear();
  assert.deepEqual(registry.targets(), []);
  for (const type of eventTypes) {
    assert.equal(target.listeners.get(type).length, 0);
  }
});
