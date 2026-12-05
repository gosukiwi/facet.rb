import { test } from "node:test";
import assert from "node:assert/strict";
import { dispatchNativeEvent, effectQueue, scheduleTurn } from "../../framework/browser/native_event.mjs";

test("native turns cancel synchronously only when requested and cancelable", () => {
  const target = new EventTarget();
  let requested = true;
  target.addEventListener("click", event => dispatchNativeEvent(event, true, native =>
    scheduleTurn({ update: () => ({prevent_default: requested}), event: native, takeFocus: () => "", drainCommands: () => "", enqueue: () => {}, apply: () => {}, prepare: () => [] })));
  assert.equal(target.dispatchEvent(new Event("click", {cancelable: true})), false);
  requested = false;
  assert.equal(target.dispatchEvent(new Event("click", {cancelable: true})), true);
  requested = true;
  assert.equal(target.dispatchEvent(new Event("click")), true);
});

test("events received before readiness are delivered later without cancellation", async () => {
  const target = new EventTarget();
  let resolveReady;
  const ready = new Promise(resolve => { resolveReady = resolve; });
  let delivered = false;
  target.addEventListener("click", event => dispatchNativeEvent(event, false, native =>
    scheduleTurn({ update: () => { delivered = true; return {prevent_default: true}; }, event: native, takeFocus: () => "", drainCommands: () => "", enqueue: () => {}, apply: () => {}, prepare: () => [] }), ready));
  const event = new Event("click", {cancelable: true});
  assert.equal(target.dispatchEvent(event), true);
  assert.equal(delivered, false);
  resolveReady(true);
  await ready;
  await Promise.resolve();
  assert.equal(delivered, true);
  assert.equal(event.defaultPrevented, false);
});

test("a failed turn drains and discards its commands", async () => {
  let staged = "";
  const dispatched = [];
  const queue = effectQueue(() => true);
  const turn = update => scheduleTurn({ update, event: null, takeFocus: () => "", drainCommands: () => { const value = staged; staged = ""; return value; }, enqueue: queue, apply: (_result, _focus, command) => { if (command) dispatched.push(command); }, prepare: command => command });
  assert.throws(() => turn(() => { staged = "failed"; throw new Error("render failed"); }), /render failed/);
  turn(() => ({}));
  turn(() => { staged = "successful"; return {}; });
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(dispatched, ["successful"]);
});

test("uncanceled native default runs before DOM effects, preserving turn order", async () => {
  const target = new EventTarget();
  const effects = [];
  const enqueue = effectQueue(() => true);
  let focus = "first focus";
  let commands = "first request";
  const turn = (event, markup) => scheduleTurn({
    update: () => ({ prevent_default: false, markup }), event,
    takeFocus: () => { const value = focus; focus = ""; return value; },
    drainCommands: () => { const value = commands; commands = ""; return value; },
    enqueue, apply: (result, capturedFocus, capturedCommands) => effects.push([result.markup, capturedFocus, capturedCommands]),
    prepare: command => command,
  });
  target.addEventListener("click", event => {
    turn(event, "first");
    focus = "second focus";
    commands = "second request";
    turn(event, "second");
    effects.push("listener returned");
  });
  assert.equal(target.dispatchEvent(new Event("click", { cancelable: true })), true);
  effects.push("default action");
  assert.deepEqual(effects, ["listener returned", "default action"]);
  await Promise.resolve();
  assert.deepEqual(effects, ["listener returned", "default action"]);
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(effects, ["listener returned", "default action", ["first", "first focus", "first request"], ["second", "second focus", "second request"]]);
});

test("queued effects keep their snapshots and skip disconnected components", async () => {
  let active = true;
  let command = "first";
  const effects = [];
  const enqueue = effectQueue(() => active);
  const snapshot = command;
  enqueue(() => effects.push(snapshot));
  command = "second";
  enqueue(() => effects.push(command));
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(effects, ["first", "second"]);
  enqueue(() => effects.push("discarded"));
  active = false;
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.deepEqual(effects, ["first", "second"]);
});
