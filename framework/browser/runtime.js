import { ConsoleStdout, File, OpenFile, WASI } from "./wasi/index.js";

const components = new Map();
const encoder = new TextEncoder();
const decoder = new TextDecoder();

async function loadComponent(name) {
  const wasi = new WASI([], ["SPINEL_GC_SLAB=0"], [
    new OpenFile(new File([])),
    ConsoleStdout.lineBuffered((line) => console.log(line)),
    ConsoleStdout.lineBuffered((line) => console.error(line)),
  ]);
  const { instance } = await WebAssembly.instantiateStreaming(
    fetch(`/assets/client/${encodeURIComponent(name)}.wasm`),
    { wasi_snapshot_preview1: wasi.wasiImport },
  );

  wasi.initialize(instance);
  instance.exports.init();
  return instance.exports;
}

function outputFor(root) {
  return root.matches("output") ? root : root.querySelector("output");
}

async function mount(root) {
  const output = outputFor(root);
  const inputId = output?.htmlFor.value;
  const input = inputId ? document.getElementById(inputId) : root.querySelector("input, textarea");
  if (!output || !input) throw new Error("Ruby client components require a text field and output");

  const component = root.dataset.rubyComponent;
  if (!components.has(component)) components.set(component, loadComponent(component));
  const ruby = await components.get(component);
  let handle;

  function render() {
    const text = encoder.encode(input.value);
    if (text.length > ruby.input_capacity()) {
      output.textContent = "Input is too long.";
      return;
    }

    new Uint8Array(ruby.memory.buffer, ruby.input_buffer(), text.length).set(text);
    let label;
    if (handle === undefined) {
      handle = ruby.mount(text.length);
      label = ruby.value(handle);
    } else {
      label = ruby.update(handle, text.length);
    }

    const display = decoder.decode(new Uint8Array(ruby.memory.buffer, label, ruby.output_length()));
    if (output.textContent !== display) output.textContent = display;
  }

  render();
  input.addEventListener("input", render);
}

for (const root of document.querySelectorAll("[data-ruby-component]")) {
  mount(root).catch((error) => {
    const output = outputFor(root);
    if (output) output.textContent = "Live output unavailable.";
    console.error(error);
  });
}
