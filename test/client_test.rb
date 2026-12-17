require "minitest/autorun"
require "cgi"
require "json"
require "open3"
require "tmpdir"
require_relative "../framework/rbx"
require_relative "../framework/build/client"
require_relative "../framework/browser/client_request"

class ClientTest < Minitest::Test
  def test_paired_client_wrapper_response_grows_with_the_number_of_wrappers
    source = <<~'RBX'
      class GrowthPanel
        def render(children:)
          <section><header>Panel</header>{children}</section>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(source, "growth_panel.client.rbx").compile(client: "growth_panel").server_source)
    responses = [4, 8, 12].map do |depth|
      markup = '<GrowthPanel>' * depth + '<p>{text}</p>' + '</GrowthPanel>' * depth
      namespace.module_eval(RBX.new("def self.page(text)\n#{markup}\nend", "growth_page.rbx").compile.server_source)
      response = namespace.page('é <em>text</em>').markup
      assert_equal depth, response.scan('<header>Panel</header>').length
      assert_equal 1, response.scan('<p>é &lt;em&gt;text&lt;/em&gt;</p>').length
      response.bytesize
    end

    assert_operator responses[2] - responses[1], :<=, (responses[1] - responses[0]) * 1.5,
                    "response sizes at depths 4, 8, and 12: #{responses.inspect}"
  end

  def test_browser_mount_preserves_ordinary_props_at_every_level_of_a_client_tree
    source = <<~'RBX'
      class PrecisionPanel
        def render(number:, details:, children:)
          <section>{children}</section>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page(number, details)
        <PrecisionPanel number={number} details={details}>
          <PrecisionPanel number={number} details={details}>
            <PrecisionPanel number={number} details={details} children={[true, details]} />
          </PrecisionPanel>
        </PrecisionPanel>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(source, "precision.client.rbx").compile(client: "precision").server_source)
    namespace.module_eval(RBX.new(page, "precision_page.rbx").compile.server_source)
    number = 9_007_199_254_740_993
    details = { "numbers" => [-number, number], "text" => 'é "<&' }
    html = namespace.page(number, details).markup
    root = { rubyProps: client_props(html), rubyTree: CGI.unescapeHTML(html[/\bdata-ruby-tree="([^"]+)"/, 1]) }
    children = html.scan(/\bdata-ruby-mount="([^"]+)"/).flatten
    props = browser_mount_props(root, children)

    expected = { "value" => nil, "number" => number, "details" => details }
    mounted = props.map { |json| JSON.parse(json) }
    assert_equal [expected] * 3, mounted.map { |data| data.reject { |key, _| key == "children" } }
    assert_equal [false, [true, details]], mounted.last.fetch("children")
    assert_includes mounted.first.fetch("children").last, 'data-ruby-component="precision"'
    assert_includes mounted[1].fetch("children").last, 'data-ruby-component="precision"'
  end

  def test_initial_render_retains_fragment_data_for_included_children
    source = <<~'RBX'
      class Details
        def render(children:, show:)
          <article class={"details"}><section>{children if show}</section></article>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page(show)
        <Details show={show}><Metadata title="Details" /><script type="application/json">{}</script><h1>Details</h1></Details>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(source, "details.client.rbx").compile(client: "details").server_source)
    namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source)

    rendered_children = '<script type="application/json">{}</script><h1>Details</h1>'
    shown = namespace.page(true)
    assert_includes shown.markup, %(<section>#{rendered_children}</section>)
    assert_equal({ "title" => "Details" }, shown.metadata)
    assert_match(/page\.rbx:2: literal script/, shown.script_location)
    assert_equal [true, rendered_children], JSON.parse(client_props(shown.markup)).fetch("children")

    hidden = namespace.page(false)
    assert_includes hidden.markup, "<section></section>"
    assert_nil hidden.metadata
    assert_nil hidden.script_location
  end

  def test_server_rendered_children_survive_browser_renders
    source = <<~'RBX'
      class Reveal
        def toggle
          @hidden = !@hidden
        end

        def render(children:)
          <section>
            <button on_click={:toggle}>Toggle</button>
            <output>{@hidden ? nil : children}</output>
          </section>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page(text)
        <Reveal><strong>{text}</strong><span>Details</span></Reveal>
      end
    RBX

    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "reveal.client.rbx").compile(client: "reveal", browser_output: File.join(directory, "reveal.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "reveal.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source, "page.rbx", 1)
      initial = namespace.page('<img src="bad"> & text').markup
      children = '<output><strong>&lt;img src=&quot;bad&quot;&gt; &amp; text</strong><span>Details</span></output>'
      assert_includes initial, children

      shown, hidden, restored = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount(#{client_props(initial).dump})
        click = '{"type":"click","handler":"toggle"}'
        shown = FacetClient.value(handle)
        hidden = JSON.parse(FacetClient.update(handle, click)).fetch("markup")
        restored = JSON.parse(FacetClient.update(handle, click)).fetch("markup")
        puts JSON.generate([shown, hidden, restored])
      RUBY
      assert_includes shown, children
      assert_includes hidden, "<output></output>"
      assert_equal shown, restored
    end
  end

  def test_mount_props_capture_values_before_server_render
    source = <<~'RBX'
      class SnapshotPanel
        def render(data:)
          data << "Rendered"
          <p>{data.length}</p>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(source, "snapshot.client.rbx").compile(client: "snapshot").server_source)
    markup = namespace.const_get(:SnapshotPanel).render(data: []).markup

    assert_match(/>1<\/p>\z/, markup)
    assert_empty JSON.parse(client_props(markup)).fetch("data")
  end

  def test_browser_render_preserves_child_defaults_and_escapes_explicit_values
    source = <<~'RBX'
      class ChildLabel
        def render(children: "Default <label>", caption: nil)
          <div><span>{children}</span><p>{caption}</p></div>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page(text)
        <main>
          <ChildLabel />
          <ChildLabel></ChildLabel>
          <ChildLabel children={text} />
          <ChildLabel children={[true, text]} caption={[true, text]} />
        </main>
      end
    RBX

    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "label.client.rbx").compile(client: "label", browser_output: File.join(directory, "label.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "label.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source, "page.rbx", 1)
      markup = namespace.page('<mark>Untrusted</mark>').markup
      serialized_props = markup.scan(CLIENT_PROPS).flatten.map { |attribute| CGI.unescapeHTML(attribute) }

      default, empty, explicit, tagged = run_client(compiled.browser_component, <<~RUBY)
        markup = #{serialized_props.inspect}.map { |props| FacetClient.value(FacetClient.mount(props)) }
        puts JSON.generate(markup)
      RUBY
      assert_includes default, "<span>Default &lt;label&gt;</span><p></p>"
      assert_includes empty, "<span></span><p></p>"
      assert_includes explicit, "<span>&lt;mark&gt;Untrusted&lt;/mark&gt;</span><p></p>"
      assert_includes tagged, "<span>true&lt;mark&gt;Untrusted&lt;/mark&gt;</span><p>true&lt;mark&gt;Untrusted&lt;/mark&gt;</p>"
    end
  end

  def test_event_handler_updates_only_its_instance_and_renders_after_each_event
    source = <<~'RBX'
      module CounterDefaults
        def self.start
          0
        end
      end

      class Counter
        def initialize(value = CounterDefaults.start)
          @count = value
        end

        def mounted
          @count += 1
        end

        def increment
          @count += 1
        end

        def inspect_key(event)
          @last_key = event.key
        end

        def render
          <button on_click={:increment} on_keydown={:inspect_key}>{@count}</button>
        end
      end
    RBX
    Dir.mktmpdir("facet-event") do |directory|
      browser_output = File.join(directory, "counter.browser.rb")
      compiled = RBX.new(source, "counter.client.rbx").compile(client: "counter", browser_output: browser_output)
      result = run_client(compiled.browser_component, <<~RUBY)
        first = FacetClient.mount(JSON.generate({"value" => 4}))
        second = FacetClient.mount(JSON.generate({"value" => nil}))
        initial = FacetClient.value(first)
        payload = {"type" => "click", "handler" => "increment", "value" => "", "key" => "", "checked" => false}
        updated = JSON.parse(FacetClient.update(first, JSON.generate(payload))).fetch("markup")
        same = JSON.parse(FacetClient.update(first, JSON.generate(payload.merge("handler" => "inspect_key", "key" => "Tab")))).fetch("markup")
        puts JSON.generate([initial.end_with?("5</button>"), updated.end_with?("6</button>"),
                           same == updated, FacetClient.value(second).end_with?("1</button>")])
      RUBY

      assert_equal [true, true, true, true], result
    end
  end

  def test_native_event_prevent_default_is_local_to_each_dispatch
    source = <<~'RBX'
      class CancelEvent
        def clicked(event)
          event.prevent_default if event.key == "Escape"
          @key = event.key
        end
        def render
          <button on_click={:clicked}>{@key}</button>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "cancel.client.rbx").compile(client: "cancel", browser_output: File.join(directory, "cancel.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount('{"value":null}')
        payload = {"type" => "click", "handler" => "clicked", "key" => "Escape"}
        cancelled = JSON.parse(FacetClient.update(handle, JSON.generate(payload)))
        ordinary = JSON.parse(FacetClient.update(handle, JSON.generate(payload.merge("key" => "Enter"))))
        puts JSON.generate([cancelled.fetch("prevent_default"), cancelled.fetch("markup").include?("Escape"), ordinary.fetch("prevent_default"), ordinary.fetch("markup").include?("Enter")])
      RUBY
      assert_equal [true, true, false, true], result
    end
  end

  def test_adapter_event_delivers_json_detail_and_renders
    source = <<~'RBX'
      class Preview
        def copied(event)
          event.prevent_default
          @message = event.type + ": " + event.detail.fetch("text").to_s
        end

        def render
          <div><div js_adapter="preview" on_response={:copied}></div><output>{@message}</output></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "preview.client.rbx").compile(client: "preview", browser_output: File.join(directory, "preview.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount('{"value":null}')
        puts JSON.generate(JSON.parse(FacetClient.update(handle, '{"type":"response","handler":"copied","detail":{"text":"Copied"}}')).fetch("markup"))
      RUBY

      assert_includes result, "<output>response: Copied</output>"
    end
  end

  def test_eventless_browser_view_uses_the_class_that_owns_render
    source = <<~'RBX'
      module LabelText
        def self.format(text)
          "Label: " + text
        end
      end

      class Label
        UNMOUNTED = []

        def initialize(text = "")
          @text = text
        end

        def unmounted
          UNMOUNTED << @text
        end

        def label
          LabelText.format(@text)
        end

        def render
          <output>{label}</output>
        end
      end
    RBX
    Dir.mktmpdir("facet-label") do |directory|
      browser_output = File.join(directory, "label.browser.rb")
      compiled = RBX.new(source, "label.client.rbx").compile(client: "label", browser_output: browser_output)
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount(JSON.generate({"value" => "First"}))
        markup = FacetClient.value(handle)
        FacetClient.unmount(handle)
        puts JSON.generate([markup, Label::UNMOUNTED])
      RUBY

      assert_includes result.first, "Label: First"
      assert_equal ["First"], result.last
    end
  end

  def test_form_request_start_and_response_update_only_the_submitting_instance
    source = <<~'RBX'
      class Form
        def initialize
          @pending = false
          @message = ""
        end
        def saving
          @pending = true
        end
        def submitted(response)
          @pending = false
          @message = response.status.to_s
        end
        def render
          <form method="post" on_request_start={:saving} on_response={:submitted}><button disabled={@pending}>{@pending ? "Saving" : "Save"}</button><p>{@message}</p></form>
        end
      end
    RBX
    Dir.mktmpdir("facet-form-start") do |directory|
      compiled = RBX.new(source, "form.client.rbx").compile(client: "form", browser_output: File.join(directory, "form.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        first = FacetClient.mount(JSON.generate({"value" => nil}))
        second = FacetClient.mount(JSON.generate({"value" => nil}))
        started = JSON.parse(FacetClient.update(first, '{"handler":"saving","type":"request-start"}'))
        untouched = FacetClient.value(second)
        finished = JSON.parse(FacetClient.update(first, '{"kind":"response","handler":"submitted","status":422,"body":null}'))
        puts JSON.generate([started.fetch("markup"), untouched, finished.fetch("markup")])
      RUBY
      assert_includes result[0], '<button disabled>Saving</button>'
      assert_includes result[1], '<button>Save</button>'
      assert_includes result[2], '<button>Save</button><p>422</p>'
    end
  end

  def test_on_response_passes_status_and_json_to_the_component
    source = <<~'RBX'
      class Form
        def initialize(_value = nil)
          @error = ""
        end

        def submitted(response)
          if response.status == 422
            @error = response.body.first
            ref(:error).focus
          else
            response.navigate("/posts/#{response.body.fetch('id')}")
          end
        end

        def render
          <form method="post" action="/posts" on_response={:submitted}><p ref={:error}>{@error}</p></form>
        end
      end
    RBX
    Dir.mktmpdir("facet-response") do |directory|
      browser_output = File.join(directory, "form.browser.rb")
      compiled = RBX.new(source, "form.client.rbx").compile(client: "form", browser_output: browser_output)
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount(JSON.generate({"value" => nil}))
        payload = {"kind" => "response", "handler" => "submitted"}
        rejected = payload.merge("status" => 422, "body" => ["Try again"])
        saved = payload.merge("status" => 201, "body" => {"id" => 42})
        invalid = JSON.parse(FacetClient.update(handle, JSON.generate(rejected)))
        first_focus = FacetClient.focus(handle)
        repeated = JSON.parse(FacetClient.update(handle, JSON.generate(rejected)))
        repeated_focus = FacetClient.focus(handle)
        created = JSON.parse(FacetClient.update(handle, JSON.generate(saved)))
        puts JSON.generate([invalid.fetch("markup").include?('data-ruby-ref="error">Try again</p>'),
                            repeated.fetch("markup") == invalid.fetch("markup"),
                            first_focus, repeated_focus, FacetClient.focus(handle),
                            invalid.fetch("location"), created.fetch("location")])
      RUBY

      assert_equal [true, true, "error", "error", "", "", "/posts/42"], result
    end
  end

  def test_request_get_from_mounted_and_click_delivers_response_to_its_owner
    source = <<~'RBX'
      class Lookup
        def mounted
          @label = "waiting"
          request.get("/initial", as: :json, on_response: :loaded)
        end

        def clicked
          request.get("/clicked", query: {"q" => "ruby"}, as: :json, on_response: :loaded)
        end

        def loaded(response)
          @label = response.body.fetch("label").to_s
        end

        def render
          <button on_click={:clicked}>{@label}</button>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "lookup.client.rbx").compile(client: "lookup", browser_output: File.join(directory, "lookup.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        first = FacetClient.mount('{"value":null}')
        other = FacetClient.mount('{"value":null}')
        initial = JSON.parse(FacetClient.request(first))
        FacetClient.update(first, '{"type":"click","handler":"clicked","value":"","checked":false,"key":""}')
        clicked = JSON.parse(FacetClient.request(first))
        response = FacetClient.update(first, '{"kind":"response","handler":"loaded","status":200,"body":{"label":"ready"}}')
        puts JSON.generate([initial, clicked, FacetClient.request(first), JSON.parse(response)["markup"].include?("ready"), FacetClient.value(other).include?("waiting")])
      RUBY
      assert_equal [[{"type" => "get", "url" => "/initial", "handler" => "loaded", "query" => {}}], [{"type" => "get", "url" => "/clicked", "handler" => "loaded", "query" => {"q" => "ruby"}}], "", true, true], result
    end
  end

  def test_request_get_rejects_invalid_options_and_missing_callbacks
    [
      'request.get("/", as: :text, on_response: :loaded)',
      'request.get("/", as: :json, on_response: callback)',
      'request.get("/", as: :json, on_response: :missing)',
      'request.get("/", as: :json, on_response: :loaded, headers: {})',
      'request.get("/", on_response: :loaded)',
      'request.get("/", as: :json)'
    ].each do |call|
      source = "class Lookup\n def loaded(response); end\n def mounted; #{call}; end\n def render\n  <p>ok</p>\n end\nend"
      Dir.mktmpdir do |directory|
        assert_raises(RuntimeError, call) do
          RBX.new(source, "lookup.client.rbx").compile(client: "lookup", browser_output: File.join(directory, "lookup.rb"))
        end
      end
    end
  end

  def test_request_post_rejects_invalid_options_and_missing_callbacks
    [
      'request.post("/", fields: {}, on_response: callback)',
      'request.post("/", fields: {}, on_response: :missing)',
      'request.post("/", on_response: :loaded)',
      'request.post("/", fields: {}, on_response: :loaded, headers: {})'
    ].each do |call|
      source = "class Lookup\n def loaded(response); end\n def mounted; #{call}; end\n def render\n  <p>ok</p>\n end\nend"
      Dir.mktmpdir do |directory|
        assert_raises(RuntimeError, call) do
          RBX.new(source, "lookup.client.rbx").compile(client: "lookup", browser_output: File.join(directory, "lookup.rb"))
        end
      end
    end
  end

  def test_request_cancel_is_per_instance
    source = <<~'RBX'
      class Lookup
        def mounted
          request.get("/initial", as: :json, on_response: :loaded)
        end
        def stop
          request.cancel(method: :get)
        end
        def loaded(response); end
        def render
          <button on_click={:stop}>Stop</button>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "lookup.client.rbx").compile(client: "lookup", browser_output: File.join(directory, "lookup.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        first = FacetClient.mount('{"value":null}')
        second = FacetClient.mount('{"value":null}')
        FacetClient.update(first, '{"type":"click","handler":"stop","value":"","checked":false,"key":""}')
        puts JSON.generate([JSON.parse(FacetClient.request(first)).map { |command| command["type"] }, JSON.parse(FacetClient.request(second))[0]["url"], FacetClient.request(first)])
      RUBY
      assert_equal [["get", "cancel"], "/initial", ""], result
    end
  end

  def test_requests_are_drained_in_call_order_with_named_slots
    source = <<~'RBX'
      class Lookup
        def mounted
          request.post("/save", fields: {"name" => "ruby"}, on_response: :saved, slot: :save)
          request.post("/again", fields: {}, on_response: :saved, slot: :save)
          request.post("/third", fields: {}, on_response: :saved, slot: :save)
          request.get("/search", as: :json, on_response: :saved)
        end
        def saved(response); end
        def render
          <p>ok</p>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "lookup.client.rbx").compile(client: "lookup", browser_output: File.join(directory, "lookup.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount('{"value":null}')
        puts JSON.generate([JSON.parse(FacetClient.request(handle)), FacetClient.request(handle)])
      RUBY
      assert_equal [[{"type" => "post", "url" => "/save", "handler" => "saved", "fields" => {"name" => "ruby"}, "slot" => "save"}, {"type" => "post", "url" => "/again", "handler" => "saved", "fields" => {}, "slot" => "save"}, {"type" => "post", "url" => "/third", "handler" => "saved", "fields" => {}, "slot" => "save"}, {"type" => "get", "url" => "/search", "handler" => "saved", "query" => {}}], ""], result
    end
  end

  def test_request_slots_validate_runtime_values_and_distinguish_default
    request = FacetClientRequest.new
    request.get("/", as: :json, on_response: :done, slot: :default)
    request.get("/", as: :json, on_response: :done, slot: nil)
    request.cancel(method: :post, slot: :default)
    commands = JSON.parse(request.take_command)
    assert_equal ["default", nil, "default"], commands.map { |command| command["slot"] }
    assert_equal "post", commands.last["method"]
    ["save", 1, false].each do |slot|
      assert_raises(ArgumentError) { request.get("/", as: :json, on_response: :done, slot: slot) }
      assert_raises(ArgumentError) { request.post("/", fields: {}, on_response: :done, slot: slot) }
      assert_raises(ArgumentError) { request.cancel(method: :get, slot: slot) }
    end
    [nil, :put, "get"].each { |method| assert_raises(ArgumentError) { request.cancel(method: method) } }
  end

  def test_publish_post_preserves_fallback_and_handles_pending_and_responses
    path = File.expand_path("../examples/posts/components/publish_post.client.rbx", __dir__)
    Dir.mktmpdir("facet-publish") do |directory|
      compiled = RBX.new(File.read(path), path).compile(client: "publish_post", browser_output: File.join(directory, "publish.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, path, 1)
      initial = namespace.const_get(:PublishPost).render(value: {"path" => "/my-app/posts/42", "publish_url" => "/my-app/api/posts/42"}).markup
      assert_includes initial, 'method="post" action="/my-app/posts/42"'
      assert_includes initial, 'name="action" value="publish" type="submit"'
      refute_includes initial, 'data-ruby-on-click'

      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount('{"value":{"path":"/my-app/posts/42","publish_url":"/my-app/api/posts/42"}}')
        mounted = FacetClient.value(handle)
        click = '{"type":"click","handler":"publish","value":"","checked":false,"key":""}'
        pending = JSON.parse(FacetClient.update(handle, click)).fetch("markup")
        first = JSON.parse(FacetClient.request(handle))
        FacetClient.update(handle, click)
        duplicate = FacetClient.request(handle)
        failure = JSON.parse(FacetClient.update(handle, '{"kind":"response","handler":"published","status":0,"body":null}'))
        FacetClient.update(handle, click)
        FacetClient.request(handle)
        rejected = JSON.parse(FacetClient.update(handle, '{"kind":"response","handler":"published","status":422,"body":{"error":"Cannot publish"}}'))
        FacetClient.update(handle, click)
        FacetClient.request(handle)
        success = JSON.parse(FacetClient.update(handle, '{"kind":"response","handler":"published","status":200,"body":{"id":42}}'))
        puts JSON.generate([mounted, pending, first, duplicate, failure, rejected, success])
      RUBY
      mounted, pending, requests, duplicate, failure, rejected, success = result
      assert_includes mounted, 'type="button"'
      assert_includes mounted, 'data-ruby-on-click="publish"'
      assert_includes pending, 'disabled'
      assert_equal [{"type" => "post", "url" => "/my-app/api/posts/42", "handler" => "published", "fields" => {"action" => "publish"}}], requests
      assert_equal "", duplicate
      assert_includes failure.fetch("markup"), "Could not publish"
      refute_includes failure.fetch("markup"), 'disabled'
      assert_includes rejected.fetch("markup"), "Cannot publish"
      assert_equal "/my-app/posts/42", success.fetch("location")
    end
  end

  def test_request_captures_query_and_fields_when_called
    source = <<~'RBX'
      class Lookup
        def mounted
          query = {"q" => "old"}
          fields = {"name" => "old"}
          request.get("/search", query: query, as: :json, on_response: :received)
          request.post("/save", fields: fields, on_response: :received)
          query["q"] = "new"
          fields["name"] = "new"
        end
        def received(response); end
        def render
          <p>ok</p>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "lookup.client.rbx").compile(client: "lookup", browser_output: File.join(directory, "lookup.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount('{"value":null}')
        puts FacetClient.request(handle)
      RUBY
      assert_equal ["old", "old"], [result[0]["query"]["q"], result[1]["fields"]["name"]]
    end
  end

  def test_refs_are_owned_one_shot_commands
    source = <<~'RBX'
      class RefForm
        def mounted
          ref(:first).focus
          ref(:title).focus
        end
        def clicked
          ref(:title).focus
        end
        def render
          <form on_click={:clicked}><input ref={:title} /></form>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "ref_form.client.rbx").compile(client: "ref_form", browser_output: File.join(directory, "ref_form.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        first = FacetClient.mount('{"value":null}')
        second = FacetClient.mount('{"value":null}')
        markup = FacetClient.value(first)
        commands = [FacetClient.focus(first), FacetClient.focus(first), FacetClient.focus(second)]
        FacetClient.update(first, '{"type":"click","handler":"clicked","value":"","checked":false,"key":""}')
        puts JSON.generate([markup.include?('data-ruby-ref="title"'), commands, FacetClient.focus(first)])
      RUBY
      assert_equal [true, ["title", "", "title"], "title"], result
    end
  end

  def test_retained_ref_handles_keep_their_own_name
    source = <<~'RBX'
      class RefForm
        def clicked
          title = ref(:title)
          body = ref(:body)
          title.focus
        end
        def render
          <button on_click={:clicked}>Focus</button>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "ref_form.client.rbx").compile(client: "ref_form", browser_output: File.join(directory, "ref_form.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount('{"value":null}')
        FacetClient.update(handle, '{"type":"click","handler":"clicked","value":"","checked":false,"key":""}')
        puts JSON.generate(FacetClient.focus(handle))
      RUBY
      assert_equal "title", result
    end
  end

  def test_native_refs_require_literal_name_symbols
    [ '"title"', '{name}', '{:"bad-name"}', '{:Title}' ].each do |value|
      source = "class Form\n def render\n <input ref=#{value} />\n end\nend"
      assert_raises(RuntimeError, value) { RBX.new(source, "form.client.rbx").compile(client: "form") }
    end
  end

  def test_js_interop_commands_and_callbacks_compile_and_dispatch_per_instance
    source = <<~'RBX'
      class Interop
        def initialize
          @status = "idle"
          @handler = :dynamic_done
        end

        def mounted
          mod = js.import("chart.js")
          mod.call("init", ref(:canvas), js.callback(:on_tick))
          js.call("navigator.clipboard.writeText", "hello", on_result: :copied, on_error: :failed)
          ref(:canvas).call("focus", on_result: @handler)
        end

        def copied
          @status = "copied"
        end

        def failed(error)
          @status = "error: #{error}"
        end

        def on_tick(value)
          @status = "tick: #{value}"
        end

        def dynamic_done(result)
          @status = "dynamic: #{result}"
        end

        def render
          <div><canvas ref={:canvas}></canvas><output>{@status}</output></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "interop.client.rbx").compile(client: "interop", browser_output: File.join(directory, "interop.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount('{"value":null}')
        commands = JSON.parse(FacetClient.js(handle))
        drained = FacetClient.js(handle)
        after_copied = JSON.parse(FacetClient.update(handle, JSON.generate({"kind" => "js", "handler" => "copied"})))
        after_error = JSON.parse(FacetClient.update(handle, JSON.generate({"kind" => "js", "handler" => "failed", "value" => "denied"})))
        after_tick = JSON.parse(FacetClient.update(handle, JSON.generate({"kind" => "js", "handler" => "on_tick", "value" => 42})))
        after_dynamic = JSON.parse(FacetClient.update(handle, JSON.generate({"kind" => "js", "handler" => "dynamic_done", "value" => "ok"})))
        puts JSON.generate([commands, drained, after_copied["markup"], after_error["markup"], after_tick["markup"], after_dynamic["markup"]])
      RUBY
      commands, drained, after_copied, after_error, after_tick, after_dynamic = result
      assert_equal 4, commands.length
      assert_equal "import", commands[0]["op"]
      assert_equal "call_target", commands[1]["op"]
      assert_equal [{ "__facet_ref" => "canvas" }, { "__facet_js_cb" => "on_tick" }], commands[1]["args"]
      assert_equal "call", commands[2]["op"]
      assert_equal "copied", commands[2]["on_result"]
      assert_equal "failed", commands[2]["on_error"]
      assert_equal "call_target", commands[3]["op"]
      assert_equal "dynamic_done", commands[3]["on_result"]
      assert_equal "", drained
      assert_includes after_copied, "<output>copied</output>"
      assert_includes after_error, "<output>error: denied</output>"
      assert_includes after_tick, "<output>tick: 42</output>"
      assert_includes after_dynamic, "<output>dynamic: ok</output>"
    end
  end

  def test_js_interop_delivers_object_handle_for_facet_js_ref
    source = <<~'RBX'
      class InteropHandle
        def initialize
          @is_handle = false
        end

        def on_event(obj)
          @is_handle = obj.is_a?(FacetClientJsObject)
          obj.call("preventDefault")
          obj.dispose
        end

        def render
          <output>{@is_handle}</output>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "interop_handle.client.rbx").compile(client: "interop_handle", browser_output: File.join(directory, "interop_handle.rb"))
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount('{"value":null}')
        updated = JSON.parse(FacetClient.update(handle, JSON.generate({"kind" => "js", "handler" => "on_event", "value" => {"__facet_js_ref" => -1}})))
        commands = JSON.parse(FacetClient.js(handle))
        puts JSON.generate([updated["markup"], commands])
      RUBY
      markup, commands = result
      assert_includes markup, ">true</output>"
      assert_equal [
        { "op" => "call_target", "target" => { "__facet_js_ref" => -1 }, "method" => "preventDefault", "args" => [], "id" => 1 },
        { "op" => "dispose", "target" => -1 }
      ], commands
    end
  end

  def test_js_interop_rejects_unknown_or_invalid_callback_symbols
    [
      'js.call("foo", on_result: :missing)',
      'js.call("foo", on_error: :missing)',
      'self.js.callback(:missing)',
      'js.callback(:missing)',
      'js.call("foo", on_result: :too_many)',
      'js.call("foo", on_error: :req_kw)',
      'js.call("foo", on_result: :rest_args)',
      'js.call("foo", on_result: :opt_kw)',
      'js.call("foo", on_result: :kw_rest)',
      'js.call("foo", on_result: :with_block)',
      'js.callback(:too_many)'
    ].each do |call|
      source = <<~RBX
        class BadInterop
          def too_many(a, b); end
          def req_kw(key:); end
          def rest_args(*args); end
          def opt_kw(debug: false); end
          def kw_rest(**opts); end
          def with_block(&blk); end
          def mounted
            #{call}
          end
          def render
            <p>ok</p>
          end
        end
      RBX
      Dir.mktmpdir do |directory|
        assert_raises(RuntimeError, call) do
          RBX.new(source, "bad_interop.client.rbx").compile(client: "bad_interop", browser_output: File.join(directory, "bad_interop.rb"))
        end
      end
    end
  end

  def test_client_scope_serializes_and_matches_browser_scoped_ids
    source = <<~'RBX'
      class Field
        def render
          <div id={:field}><label for={:field} aria-labelledby={:field} data-uid={uid(:name)}>Name</label></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "field.client.rbx")
                          .compile(client: "field", browser_output: File.join(directory, "field.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "field.client.rbx", 1)
      markup = namespace.const_get(:Field).render.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_root = markup[/<div[^>]*>/]
      server_label = markup[/<label[^>]*>/]
      server_id = server_root[/\bid="([^"]+)"/, 1]
      refute_equal "field", server_id
      assert_includes server_label, %(for="#{server_id}")
      assert_includes server_label, %(aria-labelledby="#{server_id}")
      assert_includes server_label, 'data-uid="'
      refute_includes server_label, "data-uid=\"#{server_id}\""

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal server_id, browser[/<div[^>]*\bid="([^"]+)"/, 1]
      browser_label = browser[/<label[^>]*>/]
      assert_includes browser_label, %(for="#{server_id}")
      assert_includes browser_label, %(aria-labelledby="#{server_id}")
      assert_equal server_label[/\bdata-uid="([^"]+)"/, 1], browser_label[/\bdata-uid="([^"]+)"/, 1]

      other_scope = "_otherscope"
      other = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{props.dump}, #{other_scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      refute_equal server_id, other[/<div[^>]*\bid="([^"]+)"/, 1]

      plain = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount(#{props.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_includes plain, 'data-ruby-component="field"'
    end
  end

  def test_browser_updates_keep_scoped_ids_stable
    source = <<~'RBX'
      class ScopedCounter
        def initialize(value = 0)
          @count = value
        end

        def increment
          @count += 1
        end

        def render
          <div id={:counter}><label for={:counter} aria-labelledby={:counter}>{@count}</label><button on_click={:increment}>+</button></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "scoped_counter.client.rbx")
                          .compile(client: "scoped_counter", browser_output: File.join(directory, "scoped_counter.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "scoped_counter.client.rbx", 1)
      markup = namespace.const_get(:ScopedCounter).render(value: 0).markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      props = client_props(markup)

      initial, updated, second = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{props.dump}, #{scope.dump})
        initial = FacetClient.value(handle)
        payload = {"type" => "click", "handler" => "increment", "value" => "", "checked" => false, "key" => ""}
        updated = JSON.parse(FacetClient.update(handle, JSON.generate(payload))).fetch("markup")
        second = JSON.parse(FacetClient.update(handle, JSON.generate(payload))).fetch("markup")
        puts JSON.generate([initial, updated, second])
      RUBY

      id = initial[/<div[^>]*\bid="([^"]+)"/, 1]
      refute_equal "counter", id
      assert_equal id, updated[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_equal id, second[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_includes updated, %(<label for="#{id}" aria-labelledby="#{id}">1</label>)
      assert_includes second, %(<label for="#{id}" aria-labelledby="#{id}">2</label>)
    end
  end

  def test_client_component_rendered_from_plain_ruby_helper_matches_browser_scopes_and_updates
    source = <<~'RBX'
      class HelperWidget
        def initialize(value = 0)
          @count = value
        end

        def increment
          @count += 1
        end

        def render
          <div id={:widget} data-uid={uid(:widget)}><label for={:widget}>{@count}</label><button on_click={:increment}>+</button></div>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        <main>{PlainHelper.render_widget}</main>
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "helper_widget.client.rbx")
                          .compile(client: "helper_widget", browser_output: File.join(directory, "helper_widget.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "helper_widget.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "helper_page.rbx").compile.server_source, "helper_page.rbx", 1)
      namespace.module_eval(<<~'RUBY', "plain_helper.rb", 1)
        module PlainHelper
          def self.render_widget
            HelperWidget.render(value: 0)
          end
        end
      RUBY

      markup = namespace.page.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_div = markup[/<div[^>]*>/]
      server_id = server_div[/\bid="([^"]+)"/, 1]
      server_uid = server_div[/\bdata-uid="([^"]+)"/, 1]
      refute_equal "widget", server_id
      assert_equal server_id, server_uid

      initial, updated = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{props.dump}, #{scope.dump})
        initial = FacetClient.value(handle)
        payload = {"type" => "click", "handler" => "increment", "value" => "", "checked" => false, "key" => ""}
        updated = JSON.parse(FacetClient.update(handle, JSON.generate(payload))).fetch("markup")
        puts JSON.generate([initial, updated])
      RUBY

      assert_equal server_id, initial[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_equal server_uid, initial[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
      assert_includes initial, %(<label for="#{server_id}">0</label>)
      assert_equal server_id, updated[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_equal server_uid, updated[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
      assert_includes updated, %(<label for="#{server_id}">1</label>)
    end
  end

  def test_reused_prerendered_client_fragment_under_keyed_sections_keeps_caller_scope_and_matches_browser
    source = <<~'RBX'
      class SharedCounter
        def initialize(value = 0)
          @count = value
        end

        def increment
          @count += 1
        end

        def render(caption:, children:)
          <article id={:card} data-uid={uid(:card)} data-caption={caption}><label for={:card}>{@count}</label>{children}</article>
        end
      end
    RBX
    page = <<~'RBX'
      def self.child_label(text)
        <span id={:label} data-uid={uid(:label)}>{text}</span>
      end

      def self.card(text)
        caption = uid(:caption)
        <SharedCounter caption={caption}>{child_label(text)}</SharedCounter>
      end

      def self.view
        content = card("Same")
        <main>
          <section key={:a}>{content}</section>
          <section key={:b}>{content}</section>
        </main>
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "shared_counter.client.rbx")
                          .compile(client: "shared_counter", browser_output: File.join(directory, "shared_counter.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "shared_counter.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "shared_page.rbx").compile.server_source, "shared_page.rbx", 1)
      markup = namespace.view.markup
      entries = markup.scan(/<section\b[^>]*\bdata-ruby-key="([^"]*)"[^>]*>(.*?)<\/section>/m).to_h do |key, body|
        [key, {
          scope: body[/\bdata-ruby-scope="([^"]+)"/, 1],
          props: CGI.unescapeHTML(body[/\bdata-ruby-props="([^"]+)"/, 1]),
          id: body[/<article[^>]*\bid="([^"]+)"/, 1],
          child_id: body[/<span[^>]*\bid="([^"]+)"/, 1]
        }]
      end
      assert_equal %w[a b], entries.keys, markup
      assert_equal entries["a"], entries["b"], markup
      refute_match(/_k[0-9a-f]{16}v/, entries["a"][:scope], markup)
      %i[scope props id child_id].each do |field|
        refute_nil entries["a"][field], field.to_s
      end

      initial_a, initial_b, updated_a, updated_b = run_client(compiled.browser_component, <<~RUBY)
        first = FacetClient.mount_with_scope(#{entries["a"][:props].dump}, #{entries["a"][:scope].dump})
        second = FacetClient.mount_with_scope(#{entries["b"][:props].dump}, #{entries["b"][:scope].dump})
        initial_a = FacetClient.value(first)
        initial_b = FacetClient.value(second)
        payload = {"type" => "click", "handler" => "increment", "value" => "", "checked" => false, "key" => ""}
        updated_a = JSON.parse(FacetClient.update(first, JSON.generate(payload))).fetch("markup")
        updated_b = JSON.parse(FacetClient.update(second, JSON.generate(payload))).fetch("markup")
        puts JSON.generate([initial_a, initial_b, updated_a, updated_b])
      RUBY

      assert_equal entries["a"][:id], initial_a[/<article[^>]*\bid="([^"]+)"/, 1]
      assert_equal entries["b"][:id], initial_b[/<article[^>]*\bid="([^"]+)"/, 1]
      assert_equal entries["a"][:child_id], initial_a[/<span[^>]*\bid="([^"]+)"/, 1]
      assert_equal entries["b"][:child_id], initial_b[/<span[^>]*\bid="([^"]+)"/, 1]
      assert_includes initial_a, %(<label for="#{entries["a"][:id]}">0</label>)
      assert_includes initial_b, %(<label for="#{entries["b"][:id]}">0</label>)
      assert_equal entries["a"][:id], updated_a[/<article[^>]*\bid="([^"]+)"/, 1]
      assert_equal entries["b"][:id], updated_b[/<article[^>]*\bid="([^"]+)"/, 1]
      assert_includes updated_a, %(<label for="#{entries["a"][:id]}">1</label>)
      assert_includes updated_b, %(<label for="#{entries["b"][:id]}">1</label>)
    end
  end

  def test_reused_keyed_client_siblings_under_separate_parent_groups_get_independent_mount_scopes
    source = <<~'RBX'
      class SharedCounter
        def render(caption:)
          <button id={:btn} data-uid={uid(:btn)}>{caption}</button>
        end
      end
    RBX
    page = <<~'RBX'
      def self.row(caption)
        <div key="dup"><SharedCounter caption={caption} /></div>
      end

      def self.page
        rows = [row("A"), row("B")]
        <main><section>{rows}</section><section>{rows}</section></main>
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "shared_counter.client.rbx")
                      .compile(client: "shared_counter", browser_output: File.join(directory, "shared_counter.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "shared_counter.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "reused_page.rbx").compile.server_source, "reused_page.rbx", 1)

      markup = namespace.page.markup
      refute_includes markup, "__facet_scoped_"
      buttons = markup.scan(/<button([^>]*)>([^<]+)<\/button>/)
      assert_equal 4, buttons.length, markup
      records = buttons.map do |attributes, caption|
        {
          "caption" => caption,
          "id" => attributes[/\bid="([^"]+)"/, 1],
          "uid" => attributes[/\bdata-uid="([^"]+)"/, 1],
          "scope" => attributes[/\bdata-ruby-scope="([^"]+)"/, 1],
          "props" => CGI.unescapeHTML(attributes[/\bdata-ruby-props="([^"]+)"/, 1])
        }
      end
      assert_equal %w[A B A B], records.map { |record| record["caption"] }, markup
      assert_equal 4, records.map { |record| record["id"] }.uniq.length, markup
      assert_equal 4, records.map { |record| record["scope"] }.uniq.length, markup
      records.each do |record|
        assert_equal record["id"], record["uid"], markup
        refute_nil record["scope"], markup
        refute_nil record["props"], markup
      end

      entries = records.map { |record| [record["props"], record["scope"]] }
      rendered = run_client(compiled.browser_component, <<~RUBY)
        entries = #{entries.inspect}
        puts JSON.generate(entries.map { |props, scope| FacetClient.value(FacetClient.mount_with_scope(props, scope)) })
      RUBY
      assert_equal 4, rendered.length
      rendered.each_with_index do |html, index|
        button = html[/<button[^>]*>/]
        assert_equal records[index]["id"], button[/\bid="([^"]+)"/, 1], html
        assert_equal records[index]["id"], button[/\bdata-uid="([^"]+)"/, 1], html
      end
    end
  end

  def test_client_component_keyword_defaults_match_browser_scoped_ids_and_updates
    source = <<~'RBX'
      class DefaultCounter
        def initialize(value = 0)
          @count = value
        end

        def increment
          @count += 1
        end

        def render(count: 7)
          <div id={:field} data-uid={uid(:field)} data-count={count}><label for={:field}>{@count}</label><button on_click={:increment}>+</button></div>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page(count = nil)
        if count.nil?
          <DefaultCounter />
        else
          <DefaultCounter count={count} />
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "default_counter.client.rbx")
                          .compile(client: "default_counter", browser_output: File.join(directory, "default_counter.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "default_counter.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "default_page.rbx").compile.server_source, "default_page.rbx", 1)
      markup = namespace.page.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_id = markup[/<div[^>]*\bid="([^"]+)"/, 1]
      server_uid = markup[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
      refute_equal "field", server_id
      assert_equal server_id, server_uid
      assert_includes markup, 'data-count="7"'

      initial, updated = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{props.dump}, #{scope.dump})
        initial = FacetClient.value(handle)
        payload = {"type" => "click", "handler" => "increment", "value" => "", "checked" => false, "key" => ""}
        updated = JSON.parse(FacetClient.update(handle, JSON.generate(payload))).fetch("markup")
        puts JSON.generate([initial, updated])
      RUBY
      assert_equal server_id, initial[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_equal server_uid, initial[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
      assert_includes initial, 'data-count="7"'
      assert_equal server_id, updated[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_equal server_uid, updated[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
      assert_includes updated, 'data-count="7"'

      explicit = namespace.page(2).markup
      assert_includes explicit, 'data-count="2"'
      explicit_scope = explicit[/\bdata-ruby-scope="([^"]+)"/, 1]
      explicit_props = client_props(explicit)
      explicit_id = explicit[/<div[^>]*\bid="([^"]+)"/, 1]
      browser_explicit = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{explicit_props.dump}, #{explicit_scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal explicit_id, browser_explicit[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_includes browser_explicit, 'data-count="2"'
    end
  end

  def test_client_component_defaults_using_uid_and_helpers_match_browser_scopes
    source = <<~'RBX'
      module DefaultValues
        def self.count
          3
        end

        def self.field_id
          uid(:field)
        end
      end

      class DerivedDefault
        def render(count: DefaultValues.count, field: DefaultValues.field_id)
          <div id={field} data-uid={uid(:field)} data-count={count}><span id={:extra} data-uid={uid(:extra)}></span></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "derived_default.client.rbx")
                          .compile(client: "derived_default", browser_output: File.join(directory, "derived_default.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "derived_default.client.rbx", 1)
      markup = namespace.const_get(:DerivedDefault).render.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_div = markup[/<div[^>]*>/]
      server_span = markup[/<span[^>]*>/]
      server_uid = server_div[/\bdata-uid="([^"]+)"/, 1]
      server_field_id = server_div[/\bid="([^"]+)"/, 1]
      assert_equal server_uid, server_field_id
      assert_includes server_div, 'data-count="3"'

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      browser_div = browser[/<div[^>]*>/]
      browser_span = browser[/<span[^>]*>/]
      assert_equal server_field_id, browser_div[/\bid="([^"]+)"/, 1]
      assert_equal server_uid, browser_div[/\bdata-uid="([^"]+)"/, 1]
      assert_includes browser_div, 'data-count="3"'
      assert_equal server_span[/\bid="([^"]+)"/, 1], browser_span[/\bid="([^"]+)"/, 1]
      assert_equal server_span[/\bdata-uid="([^"]+)"/, 1], browser_span[/\bdata-uid="([^"]+)"/, 1]
    end
  end

  def test_nested_client_component_defaults_match_browser_scopes
    inner_source = <<~'RBX'
      class InnerDefault
        def render(label: "Default inner")
          <button id={:inner} data-uid={uid(:inner)}>{label}</button>
        end
      end
    RBX
    outer_source = <<~'RBX'
      class OuterDefault
        def render(children:, heading: "Default outer")
          <section id={:outer} data-uid={uid(:outer)}><h1>{heading}</h1>{children}</section>
        end
      end
    RBX
    page_source = <<~'RBX'
      def self.page
        <OuterDefault><InnerDefault /></OuterDefault>
      end
    RBX
    Dir.mktmpdir do |directory|
      inner = RBX.new(inner_source, "inner_default.client.rbx")
                 .compile(client: "inner_default", browser_output: File.join(directory, "inner_default.rb"))
      outer = RBX.new(outer_source, "outer_default.client.rbx")
                  .compile(client: "outer_default", browser_output: File.join(directory, "outer_default.rb"))
      namespace = Module.new
      namespace.module_eval(inner.server_source, "inner_default.client.rbx", 1)
      namespace.module_eval(outer.server_source, "outer_default.client.rbx", 1)
      namespace.module_eval(RBX.new(page_source, "default_nested_page.rbx").compile.server_source, "default_nested_page.rbx", 1)
      markup = namespace.page.markup
      assert_includes markup, "<h1>Default outer</h1>"
      _children, records = JSON.parse(CGI.unescapeHTML(markup[/\bdata-ruby-tree="([^"]+)"/, 1]))
      inner_props = records[0][2]
      inner_scope = records[0][4]
      server_inner_id = markup[/<button[^>]*\bid="([^"]+)"/, 1]
      server_inner_uid = markup[/<button[^>]*\bdata-uid="([^"]+)"/, 1]
      refute_equal "inner", server_inner_id
      assert_equal server_inner_id, server_inner_uid

      browser = run_client(inner.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{inner_props.dump}, #{inner_scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal server_inner_id, browser[/<button[^>]*\bid="([^"]+)"/, 1]
      assert_equal server_inner_uid, browser[/<button[^>]*\bdata-uid="([^"]+)"/, 1]
      assert_includes browser, ">Default inner</button>"
    end
  end

  def test_nested_client_tree_records_preserve_each_mount_scope
    inner_source = <<~'RBX'
      class Inner
        def render
          <button id={:inner} data-uid={uid(:inner)}>Inner</button>
        end
      end
    RBX
    outer_source = <<~'RBX'
      class Outer
        def render(children:)
          <section id={:outer} data-uid={uid(:outer)}>{children}</section>
        end
      end
    RBX
    page_source = <<~'RBX'
      def self.page
        <Outer><Inner /></Outer>
      end
    RBX
    Dir.mktmpdir do |directory|
      inner = RBX.new(inner_source, "inner.client.rbx")
               .compile(client: "inner", browser_output: File.join(directory, "inner.rb"))
      outer = RBX.new(outer_source, "outer.client.rbx")
               .compile(client: "outer", browser_output: File.join(directory, "outer.rb"))
      namespace = Module.new
      namespace.module_eval(inner.server_source, "inner.client.rbx", 1)
      namespace.module_eval(outer.server_source, "outer.client.rbx", 1)
      namespace.module_eval(RBX.new(page_source, "page.rbx").compile.server_source, "page.rbx", 1)

      markup = namespace.page.markup
      outer_scope = markup[/<section[^>]*\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil outer_scope
      _children, records = JSON.parse(CGI.unescapeHTML(markup[/\bdata-ruby-tree="([^"]+)"/, 1]))
      assert_equal 1, records.length
      inner_props = records[0][2]
      inner_scope = records[0][4]
      refute_nil inner_scope
      refute_equal outer_scope, inner_scope
      assert_includes markup, 'data-ruby-mount="0"'

      inner_server_id = markup[/<button[^>]*\bid="([^"]+)"/, 1]
      browser = run_client(inner.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{inner_props.dump}, #{inner_scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal inner_server_id, browser[/<button[^>]*\bid="([^"]+)"/, 1]
      refute_equal "inner", inner_server_id
    end
  end

  def test_client_component_symbol_props_revive_on_browser_and_match_scoped_server_ids
    source = <<~'RBX'
      class Field
        def render(field:)
          <div id={field}><label for={field} aria-labelledby={field} data-uid={uid(:label)}>Name</label></div>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        <Field field={:email} />
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "field.client.rbx")
                          .compile(client: "field", browser_output: File.join(directory, "field.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "field.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source, "page.rbx", 1)
      markup = namespace.page.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_div = markup[/<div[^>]*>/]
      server_id = server_div[/\bid="([^"]+)"/, 1]
      refute_equal "email", server_id
      server_label = markup[/<label[^>]*>/]
      assert_includes server_label, %(for="#{server_id}")
      assert_includes server_label, %(aria-labelledby="#{server_id}")

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      browser_div = browser[/<div[^>]*>/]
      assert_equal server_id, browser_div[/\bid="([^"]+)"/, 1]
      browser_label = browser[/<label[^>]*>/]
      assert_includes browser_label, %(for="#{server_id}")
      assert_includes browser_label, %(aria-labelledby="#{server_id}")
      assert_equal server_label[/\bdata-uid="([^"]+)"/, 1], browser_label[/\bdata-uid="([^"]+)"/, 1]
    end
  end

  def test_client_component_nested_hash_and_array_symbol_props_revive_on_browser
    source = <<~'RBX'
      class SymbolPanel
        def render(details:)
          <div data-details={details.inspect}></div>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        details = {"list" => [:one, ["nested", :two]], "map" => {"key" => :three}, "text" => "plain"}
        <SymbolPanel details={details} />
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "symbol_panel.client.rbx")
                          .compile(client: "symbol_panel", browser_output: File.join(directory, "symbol_panel.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "symbol_panel.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source, "page.rbx", 1)
      markup = namespace.page.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      props = client_props(markup)
      server_details = CGI.unescapeHTML(markup[/<div[^>]*\bdata-details="([^"]*)"/, 1])
      assert_includes server_details, ":three"
      assert_includes server_details, ":two"

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      browser_details = CGI.unescapeHTML(browser[/<div[^>]*\bdata-details="([^"]*)"/, 1])
      assert_equal server_details, browser_details
    end
  end

  def test_client_props_preserve_hashes_that_resemble_symbol_and_hash_sentinels
    source = <<~'RBX'
      class SentinelPanel
        def render(details:)
          <div data-details={details.inspect}></div>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        details = {
          "collision_symbol" => {"__facet_client_symbol" => "literal"},
          "collision_hash" => {"__facet_client_hash" => [["a", "b"]]},
          "symbol" => :value
        }
        <SentinelPanel details={details} />
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "sentinel_panel.client.rbx")
                          .compile(client: "sentinel_panel", browser_output: File.join(directory, "sentinel_panel.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "sentinel_panel.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source, "page.rbx", 1)
      markup = namespace.page.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      props = client_props(markup)
      server_details = CGI.unescapeHTML(markup[/<div[^>]*\bdata-details="([^"]*)"/, 1])

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      browser_details = CGI.unescapeHTML(browser[/<div[^>]*\bdata-details="([^"]*)"/, 1])
      assert_equal server_details, browser_details
      assert_includes browser_details, '"__facet_client_symbol" => "literal"'
      assert_includes browser_details, '"__facet_client_hash" => [["a", "b"]]'
      assert_includes browser_details, ":value"
    end
  end

  def test_nested_client_tree_records_revive_symbol_props
    inner_source = <<~'RBX'
      class Inner
        def render(field:)
          <button id={field} data-uid={uid(field)}>Inner</button>
        end
      end
    RBX
    outer_source = <<~'RBX'
      class Outer
        def render(children:)
          <section id={:outer}>{children}</section>
        end
      end
    RBX
    page_source = <<~'RBX'
      def self.page
        <Outer><Inner field={:inner} /></Outer>
      end
    RBX
    Dir.mktmpdir do |directory|
      inner = RBX.new(inner_source, "inner.client.rbx")
                  .compile(client: "inner", browser_output: File.join(directory, "inner.rb"))
      outer = RBX.new(outer_source, "outer.client.rbx")
                  .compile(client: "outer", browser_output: File.join(directory, "outer.rb"))
      namespace = Module.new
      namespace.module_eval(inner.server_source, "inner.client.rbx", 1)
      namespace.module_eval(outer.server_source, "outer.client.rbx", 1)
      namespace.module_eval(RBX.new(page_source, "page.rbx").compile.server_source, "page.rbx", 1)

      markup = namespace.page.markup
      _children, records = JSON.parse(CGI.unescapeHTML(markup[/\bdata-ruby-tree="([^"]+)"/, 1]))
      inner_props = records[0][2]
      inner_scope = records[0][4]
      server_id = markup[/<button[^>]*\bid="([^"]+)"/, 1]
      refute_equal "inner", server_id

      browser = run_client(inner.browser_component, <<~RUBY)
        handle = FacetClient.mount_with_scope(#{inner_props.dump}, #{inner_scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      browser_button = browser[/<button[^>]*>/]
      assert_equal server_id, browser_button[/\bid="([^"]+)"/, 1]
      assert_equal server_id, browser_button[/\bdata-uid="([^"]+)"/, 1]
    end
  end

  def test_browser_components_do_not_depend_on_fiber_render_scopes
    source = <<~'RBX'
      class Field
        def render
          <div id={:field} data-uid={uid(:field)}></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      browser_output = File.join(directory, "field.browser.rb")
      RBX.new(source, "field.client.rbx")
         .compile(client: "field", browser_output: browser_output)
      browser_source = File.read(browser_output)
      refute_match(/\bFiber\b/, browser_source)
      assert_includes browser_source, "::HTML::Scope.push_method_scope"
      assert_includes browser_source, "::HTML::Scope.restore_scope"
    end

    framework = File.expand_path("../framework", __dir__)
    output, error, status = Open3.capture3(
      RbConfig.ruby, "-I", framework, "-e", <<~RUBY
        require "json"
        require "facet/browser"
        abort "fiber storage loaded" if $LOADED_FEATURES.any? { |path| path.end_with?("html_scope_fiber.rb") }
        uid = HTML::Scope.resolve_ids(HTML::Scope.with_root_scope("browser.rb:1") { HTML.uid(:field) })
        again = HTML::Scope.resolve_ids(HTML::Scope.with_root_scope("browser.rb:1") { HTML.uid(:field) })
        prefix = #{framework.dump} + File::SEPARATOR
        files = $LOADED_FEATURES.filter_map do |path|
          next unless path.end_with?(".rb")
          absolute = File.expand_path(path)
          absolute if absolute.start_with?(prefix)
        end.uniq.sort
        puts JSON.generate({"uid" => uid, "repeat" => again, "files" => files})
      RUBY
    )
    assert status.success?, [output, error].join
    result = JSON.parse(output)
    uid = result.fetch("uid")
    refute_empty uid
    refute_equal "field", uid
    assert_equal uid, result.fetch("repeat")

    files = result.fetch("files")
    required = %w[
      html.rb html_scopes.rb html_client_tree.rb html_keys.rb
      facet/browser.rb browser/event.rb browser/form_response.rb
      browser/client_request.rb browser/client_js.rb browser/client_ref.rb
    ]
    required.each do |relative|
      assert_includes files, File.join(framework, relative), "missing browser-loaded framework Ruby file"
    end

    fiber_references = files.filter_map do |path|
      source = File.read(path)
      next unless source.match?(/\bFiber\b/)
      "#{path.delete_prefix("#{framework}/")}: #{source[/^.*\bFiber\b.*$/]}"
    end
    assert_empty fiber_references, "browser-loaded framework Ruby must not reference Fiber:\n#{fiber_references.join("\n")}"
  end

  private

  CLIENT_PROPS = /\bdata-ruby-props="([^"]+)"/

  def client_props(markup)
    CGI.unescapeHTML(markup[CLIENT_PROPS, 1])
  end

  def browser_mount_props(root, children)
    bridge = File.expand_path("../framework/browser/client_tree.mjs", __dir__)
    script = <<~JS
      import { mountProps } from #{bridge.to_json};
      const [dataset, children] = JSON.parse(process.argv[1]);
      const roots = [{ dataset }];
      for (const rubyMount of children) roots.push({ dataset: { rubyMount }, parentElement: roots.at(-1) });
      console.log(JSON.stringify(roots.map(mountProps)));
    JS
    output, status = Open3.capture2e("node", "--input-type=module", "-e", script, JSON.generate([root, children]))
    assert status.success?, output
    JSON.parse(output)
  end

  def run_client(descriptor, script)
    Dir.mktmpdir("facet-client") do |directory|
      entry = File.join(directory, "entry.rb")
      Facet::BuildClient.write(descriptor, entry)

      output, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), "-rjson", "-r", entry, "-e", script)
      assert status.success?, output
      JSON.parse(output)
    end
  end
end
