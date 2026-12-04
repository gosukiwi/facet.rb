export function componentRequest(root, lifetime, deliver) {
  let pending;
  lifetime.addEventListener("abort", () => pending?.abort(), { once: true });

  return async function dispatch(request) {
    pending?.abort();
    if (!request || lifetime.aborted) return;
    const controller = new AbortController();
    pending = controller;
    let status = 0;
    let body = null;
    try {
      const url = new URL(request.url, root.baseURI);
      for (const [key, value] of Object.entries(request.query)) url.searchParams.set(key, value);
      if (url.origin === root.ownerDocument.location.origin && /^https?:$/.test(url.protocol)) {
        const response = await fetch(url, {
          headers: { Accept: "application/json" }, redirect: "error", signal: controller.signal,
        });
        if (response.headers.get("Content-Type")?.split(";")[0].trim().toLowerCase() === "application/json") {
          body = await response.json();
          status = response.status;
        }
      }
    } catch (error) {
      if (!controller.signal.aborted) console.error(error);
    }
    if (controller.signal.aborted || !root.isConnected) return;
    pending = undefined;
    deliver(request.handler, status, body);
  };
}
