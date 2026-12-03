import { ConsoleStdout, File, OpenFile, WASI } from "./wasi/index.js";

async function mount(root) {
  const output = root.querySelector("output");
  const input = document.getElementById(output?.htmlFor.value);
  if (!output || !input) throw new Error("Ruby client components require an output linked to an input");

  const wasi = new WASI([], ["SPINEL_GC_SLAB=0"], [
    new OpenFile(new File([])),
    ConsoleStdout.lineBuffered((line) => console.log(line)),
    ConsoleStdout.lineBuffered((line) => console.error(line)),
  ]);
  const component = encodeURIComponent(root.dataset.rubyComponent);
  const { instance } = await WebAssembly.instantiateStreaming(
    fetch(`/assets/client/${component}.wasm`),
    { wasi_snapshot_preview1: wasi.wasiImport },
  );

  wasi.initialize(instance);
  const ruby = instance.exports;
  ruby.init();
  const encoder = new TextEncoder();

  function render() {
    const text = encoder.encode(input.value);
    if (text.length > ruby.input_capacity()) {
      output.textContent = "Input is too long.";
      return;
    }

    new Uint8Array(ruby.memory.buffer, ruby.input_buffer(), text.length).set(text);
    const result = ruby.update(text.length);
    const unit = result === 1 ? output.dataset.singular : output.dataset.plural;
    output.textContent = unit ? `${result} ${unit}` : String(result);
  }

  render();
  input.addEventListener("input", render);
}

for (const root of document.querySelectorAll("[data-ruby-component]")) {
  mount(root).catch((error) => {
    const output = root.querySelector("output");
    if (output) output.textContent = "Live output unavailable.";
    console.error(error);
  });
}
