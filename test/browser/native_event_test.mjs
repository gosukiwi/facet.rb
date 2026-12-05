import { test } from "node:test";
import assert from "node:assert/strict";
import { dispatchNativeEvent } from "../../framework/browser/native_event.mjs";

test("ready native listeners cancel only when requested and cancelable", () => {
  const target = new EventTarget();
  let requested = true;
  target.addEventListener("click", event => dispatchNativeEvent(event, true, finish => finish({ prevent_default: requested })));
  assert.equal(target.dispatchEvent(new Event("click", { cancelable: true })), false);
  requested = false;
  assert.equal(target.dispatchEvent(new Event("click", { cancelable: true })), true);
  requested = true;
  assert.equal(target.dispatchEvent(new Event("click")), true);
});

test("events received before readiness are delivered later without cancellation", async () => {
  const target = new EventTarget();
  let resolveReady;
  const ready = new Promise(resolve => { resolveReady = resolve; });
  let delivered = false;
  target.addEventListener("click", event => dispatchNativeEvent(event, false, finish => { delivered = true; finish({ prevent_default: true }); }, ready));
  const event = new Event("click", { cancelable: true });
  assert.equal(target.dispatchEvent(event), true);
  assert.equal(delivered, false);
  resolveReady(true);
  await ready;
  await Promise.resolve();
  assert.equal(delivered, true);
  assert.equal(event.defaultPrevented, false);
});

test("cancellation takes effect before later render effects", () => {
  const event = new Event("click", { cancelable: true });
  assert.throws(() => dispatchNativeEvent(event, true, finish => {
    finish({ prevent_default: true });
    throw new Error("patch failed");
  }), /patch failed/);
  assert.equal(event.defaultPrevented, true);
});
