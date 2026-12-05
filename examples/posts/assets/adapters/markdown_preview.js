const library = await import("https://cdn.jsdelivr.net/npm/markdown-it@15.0.3/dist/browser/markdown-it.esm.min.mjs")
  .catch((error) => console.error(error));
const markdown = library?.default({ html: false });

export function mount(container, options, emit) {
  const rendered = document.createElement("div");
  const copy = document.createElement("button");
  copy.type = "button";
  copy.className = "button_secondary";
  copy.textContent = "Copy preview";
  const controller = new AbortController();
  let revision = 0;

  function update({ source }) {
    revision += 1;
    if (markdown) rendered.innerHTML = markdown.render(source);
  }

  if (markdown) {
    container.replaceChildren(rendered, copy);
    copy.addEventListener("click", async () => {
      const copiedRevision = revision;
      try {
        await navigator.clipboard.writeText(rendered.innerText);
        if (copiedRevision === revision && !controller.signal.aborted) {
          emit("copied", { copied: true });
        }
      } catch (error) {
        console.error(error);
      }
    }, { signal: controller.signal });
    update(options);
  } else {
    rendered.textContent = "The Markdown preview could not load.";
    container.replaceChildren(rendered);
  }

  return {
    update,
    destroy() {
      controller.abort();
      container.replaceChildren();
    },
  };
}
