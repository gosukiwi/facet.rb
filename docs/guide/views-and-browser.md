# Views, CSS, and browser components

## Server views and state

A server view returns HTML for the current request. Keep request data in
arguments and local variables. A class or module variable can expose one
user's data to another request. Use a [repository](repositories.md) or session to store durable data.

Import views with literal `require_relative` paths including the `.rbx`
extension. RBX attributes become Ruby keyword arguments. These two calls
render the same component.

```rbx
<PostLink post={post} />
```

```ruby
PostLink.render(post: post)
```

### Local function components

Use a tag with a leading dot to call a helper in the same
view. For example, `<.UserAvatar user={user} />` calls
`user_avatar(user: user)`. The helper can be private.

- Start the name with an uppercase ASCII letter and use only ASCII letters and digits. Facet keeps acronyms together, so `<.HTTP2Server />` calls `http2_server`.
- Avoid Ruby keywords such as `return` and the reserved RBX imports `import_css` and `require_relative`.
- Return a fragment, string, array or `nil`. Facet escapes nested values as usual.

Local helpers work in server views, mail views and client components.
In a client component they share the instance's state. The outer `render`
method still needs a literal HTML root.

### Component children

Place content between opening and closing module or local component tags to
pass it as the `children:` keyword. The component can insert the rendered
fragment using `{children}`.

```rbx
def panel(children: nil)
  <section class="panel">{children}</section>
end

<.Panel><h2>{title}</h2><p>{description}</p></.Panel>
```

An empty pair such as `<.Panel></.Panel>` passes an empty fragment. A
self-closing call such as `<.Panel />` can use the helper's keyword default or
pass `children:` explicitly, as in `<.Panel children={description} />`.
Paired tags reserve the `children:` keyword for the content between the tags.

### Sibling keys

Use `key` on an HTML or component tag to give a direct sibling a stable identity across renders. Pass `key={value}` or a literal value such as `key="row-1"`. The key is not a prop or an HTML attribute.

```rbx
def row(item)
  <li key={item[:id]}>{item[:name]}</li>
end

def render
  <main>
    <ul>{@items.map { |item| row(item) }}</ul>
    <Editor key={@editing} post={post} />
  </main>
end
```

- Keys accept strings, symbols, numbers, and booleans, which coerce to strings. `nil` is unkeyed. Other values fail the render with an error naming the value.
- Keys are sibling-local. Reordering keyed siblings preserves their DOM nodes, focus, input state, and client component state. Changing a key replaces the subtree and starts fresh state. When a keyed component renders several top-level elements, they move together.
- Unkeyed siblings match by position. Switching a sibling between keyed and unkeyed replaces it. Duplicate sibling keys are treated as unkeyed and warn in development builds (`facet dev`), not production builds.
- Built-in tags (`Link`, `Metadata`, `FacetRuntime`, and `JavaScriptImportMap`) do not accept `key`. Component markup never receives a `key` prop, and no HTML `key` attribute is emitted. The explicit `data-ruby-key` attribute is reserved and rejected at build time. Key names and reserved attributes are matched case-insensitively.

### Scoped IDs

Generate scoped IDs explicitly with `uid(name)` in any HTML attribute expression. Use it on `id` and ID-reference attributes such as `for`, `form`, `list`, `headers`, `popovertarget`, `commandfor`, and the ARIA ID-reference attributes (`aria-labelledby`, `aria-describedby`, `aria-controls`, `aria-owns`, `aria-flowto`, `aria-details`, `aria-errormessage`, and `aria-activedescendant`):

```rbx
<form>
  <label for={uid(:email)}>Email</label>
  <input id={uid(:email)} aria-describedby={uid(:hint)} />
  <p id={uid(:hint)}>We only use this address for receipts.</p>
</form>
```

Literal strings stay literal. Symbol values on attributes are ordinary values and render as strings: `id={:field}` renders `id="field"`, `title={:name}` renders `title="name"`, and `id="email"` stays `email`. The attribute name does not scope its value.

Component props are ordinary values. Pass `uid(...)` as a prop when a component or client component needs a scoped ID string:

```rbx
<Row id={uid("row-#{index}")} item={item} />
```

Server components receive symbol props as ordinary Ruby symbols. For client components, Facet sends props as plain JSON, so symbols and symbol hash keys become strings like other JSON values.

`uid` accepts a Symbol or String, and `uid(:name)` equals `uid("name")` in the same scope. It works in server views, mail views, client components, local components, and RBX helper methods, including helpers called during a render. In plain Ruby helper files compiled by Spinel, call `HTML.uid` directly. This applies to module singleton helpers. Calling `uid` outside an active render scope raises an error. Each call returns an opaque string immediately; do not depend on its format.

View and markup-bearing methods, component and local component tags, keyed HTML elements, keyed component or local tags with a non-nil key, and client component roots create render scopes.

- Repeated component or local component tags get distinct IDs, including tags inside loops.
- Component and local component tag props, children, and keys always evaluate in the caller scope, even when the tag has a non-nil key. Caller-supplied prop and child IDs stay in the caller scope. Pre-rendered fragments, variables, and client mounts keep the scope where they were created.
- A component or local component tag with a non-nil key uses a keyed invocation scope for the target's own render body and the descendants it renders there. Reordering unique keys preserves those body IDs. Changing a key creates new body IDs. Keyed HTML elements use a keyed scope for their own opening attributes and contents; unkeyed HTML elements do not.
- Direct Ruby calls in RBX or plain Ruby files, such as a component's `.render` or another helper call, do not create component or local invocation scopes. They inherit the active render scope, so calls at the same site need explicit unique `uid` names when distinct IDs are required.
- Duplicate sibling keys omit key markers and warn in development. IDs are final when rendered. Toggling a key between unique and duplicate does not rewrite IDs, and reused pre-rendered content keeps its creation IDs and scopes.
- Component tags at other call sites do not shift IDs.
- Initial server and browser renders with the same state produce matching IDs.
- Client mounts include their scope in the JSON mount payload. A direct mount without a scope disables scoped IDs. `uid` raises `uid requires an active render scope`, while components that do not use `uid` still render.

### Escaping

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

To run Ruby in the browser, [build the WebAssembly runtime](getting-started.md#add-browser-components)
and import a `.client.rbx` file. Define a class whose `render` method ends
with a single HTML element.

The server creates a temporary instance to render the initial HTML.
Facet passes the `value:` prop as a positional argument to `initialize(value)`.
It passes the remaining props as keyword arguments to `render`.
If you omit `value:` or pass `nil`, Facet calls `initialize` without arguments.

When a server view uses a paired client component tag, Facet renders its
children into one HTML fragment before calling the component. The browser
receives that same rendered markup as a fragment. The component can show,
hide, or move it as its state changes. Any interpolated text remains escaped
and the server view's Ruby expressions run only on the server.

Paired children can contain other client components. Visible children appear
in the initial HTML, and each nested component mounts separately when shown.
Re-rendering the wrapper keeps the state of children that stay in place.
Removing a child and showing it again mounts a fresh instance.

The HTML includes the mount marker, event bindings and starting props.
Send only data the user can see. The browser loads one WebAssembly instance
per component type. Each copy on the page has its own Ruby object.

### Portals

Use `<Portal>` to render content somewhere else in the document, such as a modal root or a drawer element. It is a paired tag available only in client components (`*.client.rbx`), including local helpers in the same file. Using it in a server view, server component or mail view fails to compile. The tag accepts only an optional `to` attribute. A self-closing tag, `key` or any other attribute fails the build.

The `to` attribute chooses the portal target:

- Omit `to` or pass `to={nil}` to use `document.body`.
- Pass a non-empty string CSS selector to use the first matching element in document order.
- Pass a symbol such as `to={:drawer}` to use the scoped ID from `uid(:drawer)` in the enclosing scope. Declare the target explicitly with `uid`, as in `<aside id={uid(:drawer)}>`, not an implicit symbol ID.

Other values, including an empty string, raise an error when the component renders. A malformed selector raises a clear error in the browser.

Put the target element in the page or layout, for example `<div id="modal-root"></div>`. Then use portals inside a client component:

```rbx
class Modal
  def render
    <div>
      <aside id={uid(:drawer)}>Drawer</aside>
      <button on_click={:open}>Open</button>

      <Portal>
        <p>Default body portal</p>
      </Portal>

      <Portal to="#modal-root">
        <section role="dialog">Dialog content</section>
      </Portal>

      <Portal to={:drawer}>
        <p>Drawer content</p>
      </Portal>
    </div>
  end
end
```

- On the server, `<Portal>` emits an inert `<template>` placeholder. Portal content is not live until the browser mounts the component.
- When mounted, portal content becomes direct children of the target between two invisible comment anchors. Facet adds no wrapper element. Later browser renders patch the content in place.
- Facet resolves the target on each render. When the target changes, old content unmounts and new content mounts fresh. Removing a mounted target also unmounts the content and its nested components. Later renders retry.
- Portal content keeps the owner component's state, event handlers, refs, focus behavior, component requests and JS interop. Nested client components keep their own state and lifecycle. Native events propagate through the real DOM position. A nested `<Portal>` works and unmounts with its outer portal.
- If the target is missing, nothing mounts. Development builds (`facet dev`) warn once for that portal while it is missing; production builds stay silent. The next render retries. A successful mount or a change to `to` resets the warning.
- Facet does not position portal content, add modal behavior or trap focus. Applications handle those with CSS and their own code. Attribute spreads and keys are not supported on `<Portal>`. Portals work only in client components; there are no server-only portals.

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

Add `ref={:title}` to an element and call `ref(:title).focus` in `mounted`,
an event handler or a response handler. Use a literal Ruby symbol for the
name. Each component can target its own root and descendants. Elements in
a nested component belong to that component.

Facet applies the last focus request after the next render, even if the
markup stays the same. It discards the request if the element is missing,
ambiguous, detached or cannot receive focus. For other element methods
and properties, see [JS interop](#js-interop).

### Console logging

Use `puts` in a client component to log to the browser console. The Wasm loader forwards standard output to `console.log` and standard error to `console.error`. Framework development warnings, such as duplicate sibling keys, go to `console.warn`; other standard error output still goes to `console.error`:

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

### Cancel or replace requests

Each component instance tracks requests by HTTP method and slot. Pass a
symbol such as `slot: :search` to name a slot. Omitting `slot:` or passing
`nil` uses the unnamed slot, which is distinct from `slot: :default`.

- A new GET replaces the active GET in the same slot. The old callback never runs.
- A pending POST keeps its slot until completion. Facet skips another POST in that slot and logs a warning. Disable the control until the callback runs. Facet sends each accepted write once.
- Other slots and methods work independently.

Call `request.cancel(method: :get, slot: :search)` to cancel a search.
Use `method: :post` for writes. Omit `slot:` to cancel the unnamed slot.
Cancellation also discards work queued in the current turn. Unmounting
cancels all requests and suppresses their callbacks. Canceling a POST
cannot undo a write the server already received.

## Browser JavaScript packages

Run these commands from the app directory to manage a browser dependency:

```sh
facet js pin markdown-it '^15.0.0' --path dist/browser/markdown-it.esm.min.mjs
facet js update markdown-it
facet js unpin markdown-it
```

Choose a self-contained ES module. Look up its path relative to the package root in `package.json` or at `https://cdn.jsdelivr.net/npm/<package>/`. Supply an exact npm version or a quoted range. `pin` creates or replaces the entry. `update` resolves the recorded version or range and downloads the same module path. Commit `config/javascript.json` with the app. It records each requested version or range, its exact resolution, the jsDelivr URL, and the module's SHA-384 integrity hash.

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

Use an adapter when a library needs to manage the contents of an element
across renders. Facet leaves that element's children alone when it updates
the page. To call a browser API or a library method, use [JS interop](#js-interop).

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

