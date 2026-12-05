import assert from "node:assert/strict";
import test from "node:test";
import { enhancedForm } from "../../framework/browser/enhanced_form.mjs";

class Form extends EventTarget {
  constructor() {
    super();
    this.attrs = { method: "post", action: "/original", "data-ruby-on-response": "submitted", "data-ruby-form-request-start": "saving" };
    this.fields = { title: "before" };
    this.ownerDocument = { baseURI: "https://example.test/base/", location: new URL("https://example.test/"), querySelector: () => null };
    this.owner = 1;
  }
  getAttribute(name) { return this.attrs[name] ?? null; }
}
class SubmitEvent extends Event {
  constructor(submitter) { super("submit", { cancelable: true }); this.submitter = submitter; }
}
globalThis.HTMLFormElement = Form;
globalThis.FormData = class extends URLSearchParams {
  constructor(form, submitter) { super(form.fields); if (submitter?.name) this.append(submitter.name, submitter.value); }
};
function button(attrs = {}) { return { name: "intent", value: "publish", getAttribute: name => attrs[name] ?? null }; }
function setup() {
  const requests = [], calls = [], controller = new AbortController();
  globalThis.fetch = (url, options) => new Promise(resolve => requests.push({ url: String(url), options, resolve }));
  const create = (owner, signal = controller.signal, start = name => calls.push([owner, "start", name])) => enhancedForm({
    signal, owns: form => form.owner === owner, start, deliver: (...args) => calls.push([owner, ...args]),
  });
  const submit = (form, handle, ready = true, submitter = null, prevent = false) => {
    const event = new SubmitEvent(submitter);
    if (prevent) event.preventDefault();
    form.dispatchEvent(event);
    return [event, handle(event, ready)];
  };
  const respond = (index, status = 200, body = {}) => requests[index].resolve(new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } }));
  return { requests, calls, controller, create, submit, respond };
}

test("snapshots submission and reserves it across moves until delivery", async () => {
  const { requests, calls, create, submit, respond } = setup();
  const form = new Form();
  form.addEventListener = { name: "addEventListener" };
  form.removeEventListener = { name: "removeEventListener" };
  let duplicate;
  const handle = create(1, undefined, name => {
    calls.push([1, "start", name]);
    form.fields.title = "after";
    form.attrs.method = "get";
    duplicate = submit(form, handle, false);
  });
  const [event, promise] = submit(form, handle, true, button({ formaction: "/override", formmethod: "post" }));
  assert.equal(event.defaultPrevented, true);
  assert.equal(duplicate[0].defaultPrevented, true);
  assert.equal(duplicate[1], null);
  assert.equal(requests.length, 1);
  assert.equal(requests[0].url, "https://example.test/override");
  assert.equal(requests[0].options.body.toString(), "title=before&intent=publish");
  assert.deepEqual(calls, [[1, "start", "saving"]]);
  form.owner = 2;
  assert.equal(submit(form, create(2))[0].defaultPrevented, true);
  form.owner = null;
  assert.equal(submit(form, create(2))[0].defaultPrevented, true);
  respond(0, 422, { error: "invalid" });
  await promise;
  assert.deepEqual(calls.at(-1), [1, "submitted", 422, { error: "invalid" }]);
  assert.equal(submit(form, create(2))[0].defaultPrevented, false);
});

test("delivers without a start hook when the form is removed", async () => {
  const { calls, create, submit, respond } = setup();
  const form = new Form(); delete form.attrs["data-ruby-form-request-start"];
  const [, promise] = submit(form, create(1));
  form.owner = null;
  respond(0, 201, { id: 7 });
  await promise;
  assert.deepEqual(calls, [[1, "submitted", 201, { id: 7 }]]);
});

test("abort releases reservation and stale completion cannot release a newer one", async () => {
  const { requests, calls, controller, create, submit, respond } = setup();
  const form = new Form();
  const [, old] = submit(form, create(1));
  controller.abort();
  form.owner = 2;
  const nextController = new AbortController();
  const next = create(2, nextController.signal);
  const [, current] = submit(form, next);
  respond(0);
  await old;
  assert.equal(submit(form, next)[1], null);
  assert.equal(requests.length, 2);
  respond(1);
  await current;
  assert.deepEqual(calls.filter(call => call[1] === "submitted"), [[2, "submitted", 200, {}]]);
  const [, last] = submit(form, next);
  assert.equal(requests.length, 3);
  respond(2);
  await last;
});

test("unready, prevented and ineligible submissions fall through", () => {
  const { requests, create, submit } = setup();
  const form = new Form(), handle = create(1);
  assert.equal(submit(form, handle, false)[1], undefined);
  assert.equal(submit(form, handle, true, null, true)[1], undefined);
  delete form.attrs["data-ruby-on-response"];
  const [event, result] = submit(form, handle);
  assert.equal(result, undefined);
  assert.equal(event.defaultPrevented, false);
  assert.equal(requests.length, 0);
});
