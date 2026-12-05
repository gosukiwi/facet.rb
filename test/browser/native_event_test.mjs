import { test } from "node:test";
import assert from "node:assert/strict";
import { commitNativeEvent, dispatchNativeEvent } from "../../framework/browser/native_event.mjs";

test("ready native listeners cancel only when requested and cancelable", () => {
  const target = new EventTarget();
  let requested = true;
  target.addEventListener("click", event => dispatchNativeEvent(event, true, native => commitNativeEvent(native, () => ({ prevent_default: requested }), () => {})));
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
  target.addEventListener("click", event => dispatchNativeEvent(event, false, native => commitNativeEvent(native, () => { delivered = true; return { prevent_default: true }; }, () => {}), ready));
  const event = new Event("click", { cancelable: true });
  assert.equal(target.dispatchEvent(event), true);
  assert.equal(delivered, false);
  resolveReady(true);
  await ready;
  await Promise.resolve();
  assert.equal(delivered, true);
  assert.equal(event.defaultPrevented, false);
});

test("native listener cancels before committing the Ruby update", () => {
  const target = new EventTarget();
  const event = new Event("click", { cancelable: true });
  let preventedDuringPatch;
  let markup;
  target.addEventListener("click", native => dispatchNativeEvent(native, true, current => {
    commitNativeEvent(current, () => ({ prevent_default: true, markup: "updated" }), html => {
      preventedDuringPatch = event.defaultPrevented;
      markup = html;
    });
  }));
  assert.equal(target.dispatchEvent(event), false);
  assert.equal(preventedDuringPatch, true);
  assert.equal(markup, "updated");
});
