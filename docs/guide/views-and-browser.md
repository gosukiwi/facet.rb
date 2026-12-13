# Views, CSS, and browser components

## Server views and state

Ordinary `.rbx` views render on the server from their arguments, fresh reads, and local variables. Server component props use Ruby keywords as a convention, both when calling a component from Ruby and when passing props from an RBX tag:

```rbx
<PostLink post={post} />
```

```ruby
PostLink.render(post: post)
```

Assigning a Ruby variable on the server leaves already delivered HTML alone. A variable stored on a module or class can survive a request and be visible to another request in the same process. Stateless server views are a convention today; put durable data behind repositories or sessions.

Local function components call a helper on the current receiver. `<.UserAvatar user={user} />` calls `user_avatar(user: user)`, including private methods. Names start with an uppercase ASCII letter and contain only ASCII letters and digits. Acronym boundaries are preserved. `<.HTTP2Server />` calls `http2_server`. Names that map to Ruby keywords are rejected. `<.Return />` is invalid. Tags must be self-closing and their attributes become keyword arguments. Helpers can return fragments, strings, arrays, or nil. Nested values use the usual escaping. Local components work in server and mail views and in client components. They share the component instance's state. Client `render` still needs a literal HTML root. RBX import rules still apply to `import_css` and `require_relative`. Choose other helper names.

RBX escapes interpolated text and attribute values. It preserves whitespace inside `<pre>` and escapes Ruby expressions there as it does in ordinary HTML. The bodies of `<script>` and `<style>` are literal source. For example, `<script>if (ready) { boot(); }</script>` keeps the JavaScript braces. Pass dynamic values through escaped HTML attributes and read them from JavaScript.

## Stylesheets and CSS Modules

Put shared styles in `assets/global.css` and link `Facet.asset_path("global.css")` from the layout head. Facet copies the file as written. Changes to CSS files trigger the same rebuild and reload in `facet dev` as changes to RBX.

For styles scoped to a view or component, put a `.module.css` file next to the RBX file and import it with a top-level declaration:

```ruby
import_css "./search.module.css", as: SearchStyles

module Search
  def self.render
    <form class={SearchStyles.search_field} />
  end
end
```

Give Lightning CSS exports names that are valid Ruby method identifiers, such as `search_field`. Each RBX reference returns a scoped identifier string. Use a class selector such as `.search_field` for the HTML `class` attribute and an ID selector such as `#search_form` for the HTML `id` attribute. Each alias belongs to its importing RBX file. Initial HTML and later browser renders use the same identifiers. A class that uses local `composes` expands to a space-separated class list.

Link `Facet.asset_path("modules.css")` in the layout head for pages using module styles. Facet combines the imported modules into this stylesheet. Use standalone stylesheets with local composition. The build rejects `@import`, `@namespace`, and cross-file `composes` in CSS Modules. Asset URLs are resolved by the browser relative to the combined stylesheet.

The packaged CLI includes Lightning CSS. CSS Modules use ordinary CSS and require no Tailwind dependency. Builds that only use global CSS can run without the CSS compiler.

## Client components

An imported `.client.rbx` file opts into the browser build. Use a class with an instance `render` method that ends with one HTML root tag. The server creates a temporary instance for the initial HTML. An optional `value:` prop goes to `initialize`, and other keyword props go to `render`. When `value:` is omitted or `nil`, the constructor is called without arguments.

For a client component, the initial HTML carries the mount marker, the event bindings, and the starting props. The page's script loads one Wasm instance per component type in the document. Each mounted copy gets its own Ruby object. Props sent to the browser should contain only data the browser can see.

## Browser events and lifecycle

Declare an event on an HTML element with a Ruby method symbol. The compiler generates calls to the named methods. Handlers can take an event or no arguments:

```ruby
def change_text(event)
  @text = event.value
end

def render
  <p>
    <input value={@text} on_input={:change_text} />
    <output>{@text.length}</output>
  </p>
end
```

The event object exposes `type` (the browser event name), `value` (the target field's value or an empty string), `checked` (a boolean), and `key` (the key name or an empty string). Call `event.prevent_default` in a native event handler to cancel the browser's default action when the event is cancelable and the component is ready. Events received while the component is mounting are delivered after it is ready, too late to cancel their default action. Adapter emissions also receive an event object, but cannot cancel a DOM event.

- `mounted` is optional. It runs in the browser after the Ruby object is created and before its first browser render.
- `unmounted` is optional. It runs when a mounted component is removed or replaced within the document, before the bridge releases the Ruby object. Page navigation and tab closure can tear down the document directly.

A declared handler can change instance variables directly. The browser calls `render` after the handler finishes. The bridge compares the new HTML with the previous rendered HTML and skips patching when they match. For changed HTML, `morphdom` updates the existing DOM and can skip individual subtrees when they match.

### Element refs and focus

Use `ref={:title}` on a native HTML element in a client component, then call `ref(:title).focus` from `mounted`, an event handler, or a response handler. The name must be a literal simple Ruby symbol. Focus runs after the component's next render and DOM update, including when the markup did not change. Multiple focus requests in one update keep only the last. The component can target its root or its own descendants; elements inside nested components belong to those components. A missing, ambiguous, detached, or non-focusable target is ignored, and the request is discarded rather than retried on a later render. Each mounted instance has its own requests. To call other methods or read and write properties on an element ref, use [JS interop](#js-interop).

### Console logging

Use `puts` in a client component to log to the browser console. The Wasm loader forwards standard output to `console.log` and standard error to `console.error`:

```ruby
puts "type=#{event.type} value=#{event.value.inspect} checked=#{event.checked} key=#{event.key.inspect}"
```

## Form responses

Add `on_response={:submitted}` to a client component's `<form method="post">` to enhance its submission. Once that component is ready, the browser bridge sends the URL-encoded fields to the form's same-origin action URL with `Accept: application/json`. A form without the binding or with an unavailable client component submits normally.

Optionally add `on_request_start={:saving}` beside `on_response` on the form. The literal symbol names an instance method with no parameters. It runs once when an eligible submission is accepted, after the browser captures the fields and submitter overrides. Repeated submissions of the pending form are ignored. Use the hook to set per-instance pending state and clear it in the response handler. The response goes to the submitting component instance even if its form is removed, replaced, or moved. Unmounting the instance suppresses it.

A `route.rb` POST handler receives one `request`. Use `Facet::FormResponse.redirect(request, location)` for a 303 native redirect or a 200 JSON response containing `location`. For validation failures, use `Facet::FormResponse.invalid(request, errors: errors) { fragment }`, where `errors` maps field names to arrays of messages. It returns 422 JSON for an enhanced form or renders the block as 422 HTML for a native form. The block is only evaluated for HTML. Add `.no_store` when the response contains private data. Both paths can use the same operation.

The client handler receives `response.status` and `response.body`, including JSON bodies on `422`. Status `0` indicates the bridge could not obtain a JSON response. Call `response.navigate(path)` to navigate within the same site after handling the response.

Read submitted fields from `request.form`, a `Facet::FormData` hash. For a submission such as `tag=ruby&tag=wasm`, `form["tag"]` and `form.fetch("tag")` return `"wasm"`. Use `form.get_all("tag")` for all submitted values in order, including duplicates and empty strings. A missing name returns an empty array from `get_all`.

## Component requests

In a client component, call `request.get("/api/search", query: {"q" => text}, as: :json, on_response: :received)` from an event handler or from `mounted`. The browser encodes the optional query hash and fetches JSON from the same origin. Define the named callback as an instance method taking a response. Its `status` and `body` follow the form response convention, including status zero and a `nil` body for failures. The component renders again after the callback.

For a write, call `request.post("/api/posts/42", fields: {"action" => "publish"}, on_response: :published)` from a mounted component. The browser sends the fields as an `application/x-www-form-urlencoded` body using `URLSearchParams` and asks for JSON. The named instance method receives the same response interface as `GET`. For parsed JSON, the response retains the HTTP status, including `422`. The component renders again after the callback. Use `response.navigate(path)` for same-origin navigation after success. Keep a native form action and submit button in initial HTML when a request needs to work without Wasm.

Each mounted instance has independent request slots for `GET` and `POST`. Pass a runtime Ruby symbol such as `slot: :search` to name a slot; omitting `slot:` (or passing `nil`) uses the unnamed slot, which is distinct from `slot: :default`. A new `GET` replaces the active `GET` in the same slot and suppresses its callback. A pending `POST` keeps its slot until it completes; further `POST`s in that slot are skipped and logged with a console warning. Other slots and methods continue independently. Track pending state to disable the control and clear it in the callback. The bridge sends each accepted write once.

Call `request.cancel(method: :get, slot: :search)` or use `method: :post` to cancel one slot; omit `slot:` to cancel the unnamed slot. Cancellation also discards work queued in the current turn. Unmounting cancels all requests and prevents their callbacks. Aborting a `POST` cannot roll back a write the server has already received. Use initial server props for data already present in the page.

## Browser JavaScript packages

Run these commands from the app directory to manage a browser dependency:

```sh
facet js pin markdown-it '^15.0.0' --path dist/browser/markdown-it.esm.min.mjs
facet js update markdown-it
facet js unpin markdown-it
```

Choose a published, self-contained ESM file relative to the package root (browse `https://cdn.jsdelivr.net/npm/<package>/` or check the package's `package.json` to find the entry path). Supply an exact npm version or a quoted range. `pin` creates or replaces the entry. `update` resolves the recorded version or range and downloads the same module path. Commit `config/javascript.json` with the app. It records each requested version or range, its exact resolution, the jsDelivr URL, and the module's SHA-384 integrity hash.

Place `<JavaScriptImportMap />` followed by `<FacetRuntime />` once in the shared layout's `<head>`, before other module scripts. Both tags are self-closing, accept no props, and are available in server views.

When the app imports at least one client component, each use of `<FacetRuntime />` emits one module script for the browser runtime, including on pages without a mounted component. With no compiled client components, it emits nothing. Its asset URL respects `FACET_BASE_PATH` at render time.

Component browser tests receive the same import map before the bridge loads. Once pinned, you can load the package by name with `js.import("markdown-it")` in [JS interop](#js-interop) or `import("markdown-it")` in a [JavaScript adapter](#javascript-adapters). The browser fetches the module when the import runs. Builds and tests read the recorded pins. Only `pin` and `update` contact jsDelivr from the CLI.

## JS interop

Use JS interop when a client component needs to call browser APIs, import ES modules, instantiate JavaScript classes, or run methods and read properties on an element ref. Keep RBX `on_*` attributes for native element events that need synchronous `event.value` or `event.prevent_default`, and keep `request` for same-origin JSON HTTP calls with slot cancellation.

All `js` and `ref` interop commands run in order after the browser finishes patching the DOM. Results and errors return asynchronously through `on_result:` and `on_error:` callbacks, which can name any instance method on the component that takes zero or one positional argument.

### Global calls, imports, and handles

Call global functions by dotted path with `js.call`, import ES modules with `js.import`, and construct classes with `js.new`:

```ruby
def copy_text
  js.call("navigator.clipboard.writeText", @text, on_result: :copied, on_error: :copy_failed)
end

def mounted
  mod = js.import("markdown-it")
  @renderer = mod.new("default")
  @renderer.call("render", @source, on_result: :rendered)
end

def unmounted
  @renderer&.dispose
end
```

When you omit `on_result:`, `js.import`, `js.new`, `js.call`, and handle `.call` or `.get` calls return a pipelined `FacetClientJsObject` handle immediately. You can chain further `.call`, `.new`, `.get`, `.set`, and `.dispose` calls on that handle within the same turn, and the browser executes each step in sequence. Unmounting the component clears all remaining handles automatically.

### Element ref calls and properties

Pass `ref(:name)` as an argument to any `js` call to resolve it to the component's live `HTMLElement`, or invoke `.call`, `.get`, and `.set` directly on `ref(:name)`:

```ruby
def measure_panel
  ref(:panel).set("scrollTop", 0)
  ref(:panel).call("getBoundingClientRect", on_result: :measured, on_error: :measure_failed)
end

def measured(rect)
  @panel_width = rect["width"]
end
```

If a target element is missing, detached, or ambiguous, or if a handle was already disposed, the browser delivers the error message string to `on_error:` when provided, or logs a warning and skips the operation.

### Passing Ruby callbacks to JavaScript

Pass `js.callback(:handler)` as an argument when a JavaScript API expects a callback function, such as `window.addEventListener` or `IntersectionObserver`:

```ruby
def mounted
  js.call("window.addEventListener", "resize", js.callback(:window_resized))
end

def window_resized(event)
  event.get("type", on_result: :recorded_type)
  event.dispose
end

def unmounted
  js.call("window.removeEventListener", "resize", js.callback(:window_resized))
end
```

The browser caches one wrapper function per component and handler name, so `removeEventListener` receives the same function reference. When JavaScript invokes the callback, JS objects arrive as `FacetClientJsObject` handles and primitive values arrive directly. Call `.dispose` on short-lived event handles in long-lived components to release them before unmount. Unmounting the component suppresses any further callback deliveries.

## JavaScript adapters

Use a JavaScript adapter as a last resort when a third-party library needs to own and mutate a DOM container's descendants across renders without `morphdom` patching inside it. For calling browser APIs or driving a library through method calls, prefer [JS interop](#js-interop).

Declare the adapter on an HTML element with a literal name that starts with a lowercase letter and contains only lowercase letters, digits, and underscores:

```ruby
def render
  <div js_adapter="markdown_preview" options={{"source" => @body}} on_copied={:preview_copied}></div>
end

def preview_copied(event)
  @copied = event.detail.fetch("copied")
end
```

Put the ES module in `assets/adapters/markdown_preview.js` in the app. Facet copies the module into each build and serves it from the app's origin. The browser loads it when its container is rendered in a mounted client component.

Export a `mount(container, options, emit)` function that initializes the container and returns an object with `update(options)` and `destroy()` methods. Use `update` to react to changes in the JSON-serialized options and `destroy` to release listeners and other resources. The default options are an empty object. Ruby can patch the container's attributes while it is mounted. Keep markup that Ruby needs to update outside the container.

Call `emit("copied", { copied: true })` to deliver a JSON payload to a handler declared on that same container. Bindings on an adapter container listen for adapter emissions. Native event bindings belong on other elements. Use a hyphenated JavaScript event name for an underscored RBX binding, such as `emit("item-picked", payload)` with `on_item_picked={:picked}`.

Facet destroys the adapter when the container disappears, the adapter name changes, or the owning component unmounts. Use the container passed to `mount` to scope DOM changes to that adapter instance.

