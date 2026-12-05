import { jsonResponse } from "./component_request.mjs";

const pendingForms = new WeakMap();

export function enhancedForm({ signal, owns, start, deliver }) {
  return function handleSubmit(event, isReady) {
    if (event.type !== "submit") return;
    const form = event.target;
    if (!(form instanceof HTMLFormElement) || !owns(form)) return;
    if (pendingForms.has(form)) {
      event.preventDefault();
      return null;
    }
    if (!isReady || event.defaultPrevented) return;

    const handler = form.getAttribute("data-ruby-on-response");
    if (!handler) return;
    const submitter = event.submitter;
    const document = form.ownerDocument;
    const action = submitter?.getAttribute("formaction") ?? form.getAttribute("action");
    const url = new URL(action || document.location.href, document.baseURI);
    const method = submitter?.getAttribute("formmethod") ?? form.getAttribute("method");
    const enctype = submitter?.getAttribute("formenctype") ?? form.getAttribute("enctype");
    const target = submitter?.getAttribute("formtarget") ?? form.getAttribute("target") ?? document.querySelector("base[target]")?.target;
    if (url.origin !== document.location.origin || method?.toLowerCase() !== "post" ||
        (enctype && enctype.toLowerCase() !== "application/x-www-form-urlencoded") ||
        (target && target.toLowerCase() !== "_self")) return;

    const data = new FormData(form, submitter);
    for (const value of data.values()) if (typeof value !== "string") return;
    const body = new URLSearchParams(data);
    const startHandler = form.getAttribute("data-ruby-form-request-start");
    event.preventDefault();
    return submit({ form, handler, startHandler, url, body });
  };

  async function submit({ form, handler, startHandler, url, body }) {
    const reservation = {};
    const preventRepeat = event => { if (event.target === form) event.preventDefault(); };
    EventTarget.prototype.addEventListener.call(form, "submit", preventRepeat, { capture: true });
    pendingForms.set(form, reservation);
    const release = () => {
      EventTarget.prototype.removeEventListener.call(form, "submit", preventRepeat, { capture: true });
      if (pendingForms.get(form) === reservation) pendingForms.delete(form);
    };
    signal.addEventListener("abort", release, { once: true });
    try {
      if (startHandler) start(startHandler);
      const [status, responseBody] = await jsonResponse(
        () => ({ url, options: { method: "POST", body } }), signal,
      );
      if (!signal.aborted) deliver(handler, status, responseBody);
    } finally {
      signal.removeEventListener("abort", release);
      release();
    }
  }
}
