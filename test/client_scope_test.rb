require_relative "client_test_helper"

class ClientScopeTest < Minitest::Test
  include FacetClientTestHelper

  def test_client_scope_serializes_and_matches_browser_scoped_ids
    source = <<~'RBX'
      class Field
        def render
          <div id={uid(:field)}><label for={uid(:field)} aria-labelledby={uid(:field)} data-uid={uid(:name)}>Name</label></div>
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
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal server_id, browser[/<div[^>]*\bid="([^"]+)"/, 1]
      browser_label = browser[/<label[^>]*>/]
      assert_includes browser_label, %(for="#{server_id}")
      assert_includes browser_label, %(aria-labelledby="#{server_id}")
      assert_equal server_label[/\bdata-uid="([^"]+)"/, 1], browser_label[/\bdata-uid="([^"]+)"/, 1]

      other_scope = "_otherscope"
      other = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{props.dump}, #{other_scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      refute_equal server_id, other[/<div[^>]*\bid="([^"]+)"/, 1]

      plain = run_client(compiled.browser_component, <<~RUBY)
        begin
          handle = FacetClient.mount(#{props.dump})
          puts JSON.generate("rendered:" + FacetClient.value(handle))
        rescue RuntimeError => error
          puts JSON.generate("error:" + error.message)
        end
      RUBY
      assert_equal "error:uid requires an active render scope", plain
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
          <div id={uid(:counter)}><label for={uid(:counter)} aria-labelledby={uid(:counter)}>{@count}</label><button on_click={:increment}>+</button></div>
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
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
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
          <div id={uid(:widget)} data-uid={uid(:widget)}><label for={uid(:widget)}>{@count}</label><button on_click={:increment}>+</button></div>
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
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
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
          <article id={uid(:card)} data-uid={uid(:card)} data-caption={caption}><label for={uid(:card)}>{@count}</label>{children}</article>
        end
      end
    RBX
    page = <<~'RBX'
      def self.child_label(text)
        <span id={uid(:label)} data-uid={uid(:label)}>{text}</span>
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
        first = FacetClient.mount_scoped(#{entries["a"][:props].dump}, #{entries["a"][:scope].dump})
        second = FacetClient.mount_scoped(#{entries["b"][:props].dump}, #{entries["b"][:scope].dump})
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
          <div id={uid(:field)} data-uid={uid(:field)} data-count={count}><label for={uid(:field)}>{@count}</label><button on_click={:increment}>+</button></div>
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
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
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
        handle = FacetClient.mount_scoped(#{explicit_props.dump}, #{explicit_scope.dump})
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
          <div id={field} data-uid={uid(:field)} data-count={count}><span id={uid(:extra)} data-uid={uid(:extra)}></span></div>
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
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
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
          <button id={uid(:inner)} data-uid={uid(:inner)}>{label}</button>
        end
      end
    RBX
    outer_source = <<~'RBX'
      class OuterDefault
        def render(children:, heading: "Default outer")
          <section id={uid(:outer)} data-uid={uid(:outer)}><h1>{heading}</h1>{children}</section>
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
      tree = JSON.parse(CGI.unescapeHTML(markup[/\bdata-ruby-tree="([^"]+)"/, 1]))
      record = tree.fetch("records").first
      inner_props = record.fetch("props")
      inner_scope = record.fetch("scope")
      server_inner_id = markup[/<button[^>]*\bid="([^"]+)"/, 1]
      server_inner_uid = markup[/<button[^>]*\bdata-uid="([^"]+)"/, 1]
      refute_equal "inner", server_inner_id
      assert_equal server_inner_id, server_inner_uid

      browser = run_client(inner.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{inner_props.dump}, #{inner_scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal server_inner_id, browser[/<button[^>]*\bid="([^"]+)"/, 1]
      assert_equal server_inner_uid, browser[/<button[^>]*\bdata-uid="([^"]+)"/, 1]
      assert_includes browser, ">Default inner</button>"
    end
  end
  def test_client_component_explicit_uid_props_match_browser_scoped_ids
    source = <<~'RBX'
      class Field
        def render(field:)
          <div id={field}><label for={field} aria-labelledby={field} data-uid={uid(:label)}>Name</label></div>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        <Field field={uid(:email)} />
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
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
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

  def test_unparenthesized_required_keyword_prop_matches_browser_scoped_ids
    source = <<~'RBX'
      class Field
        def render field:
          <div id={uid(:field)}>{field.inspect}</div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "field.client.rbx")
                          .compile(client: "field", browser_output: File.join(directory, "field.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "field.client.rbx", 1)
      markup = namespace.const_get(:Field).render(field: "x").markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_id = markup[/<div[^>]*\bid="([^"]+)"/, 1]
      refute_equal "field", server_id
      assert_includes markup, "x"

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal server_id, browser[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_includes browser, "x"
    end
  end

  def test_unparenthesized_optional_keyword_default_matches_browser_scopes_and_updates
    source = <<~'RBX'
      class DefaultCounter
        def initialize(value = 0)
          @count = value
        end

        def increment
          @count += 1
        end

        def render count: 7
          <div id={uid(:field)} data-uid={uid(:field)} data-count={count}><label for={uid(:field)}>{@count}</label><button on_click={:increment}>+</button></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "default_counter.client.rbx")
                          .compile(client: "default_counter", browser_output: File.join(directory, "default_counter.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "default_counter.client.rbx", 1)
      markup = namespace.const_get(:DefaultCounter).render.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_id = markup[/<div[^>]*\bid="([^"]+)"/, 1]
      server_uid = markup[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
      refute_equal "field", server_id
      assert_equal server_id, server_uid
      assert_includes markup, 'data-count="7"'

      initial, updated = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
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
      assert_includes updated, %(<label for="#{server_id}">1</label>)
      assert_includes updated, 'data-count="7"'

      explicit = namespace.const_get(:DefaultCounter).render(count: 2).markup
      assert_includes explicit, 'data-count="2"'
      explicit_scope = explicit[/\bdata-ruby-scope="([^"]+)"/, 1]
      explicit_props = client_props(explicit)
      explicit_id = explicit[/<div[^>]*\bid="([^"]+)"/, 1]
      browser_explicit = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{explicit_props.dump}, #{explicit_scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal explicit_id, browser_explicit[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_includes browser_explicit, 'data-count="2"'
    end
  end

  def test_unparenthesized_keyword_default_using_uid_matches_browser_scoped_ids
    source = <<~'RBX'
      class DerivedDefault
        def render field: uid(:field)
          <div id={field} data-uid={uid(:field)}></div>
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
      server_id = markup[/<div[^>]*\bid="([^"]+)"/, 1]
      server_uid = markup[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
      refute_equal "field", server_id
      assert_equal server_id, server_uid

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal server_id, browser[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_equal server_uid, browser[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
    end
  end

  def test_unparenthesized_multiple_keyword_props_match_browser_scoped_ids
    source = <<~'RBX'
      class Field
        def render name:, field: uid(:field), count: 7
          <div id={field} data-uid={uid(:field)} data-count={count}>{name}</div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "field.client.rbx")
                          .compile(client: "field", browser_output: File.join(directory, "field.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "field.client.rbx", 1)
      markup = namespace.const_get(:Field).render(name: "x").markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_id = markup[/<div[^>]*\bid="([^"]+)"/, 1]
      server_uid = markup[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
      refute_equal "field", server_id
      assert_equal server_id, server_uid
      assert_includes markup, 'data-count="7"'
      assert_includes markup, ">x</div>"

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal server_id, browser[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_equal server_uid, browser[/<div[^>]*\bdata-uid="([^"]+)"/, 1]
      assert_includes browser, 'data-count="7"'
      assert_includes browser, ">x</div>"
    end
  end


  def test_direct_instance_render_uses_default_uid_scope_for_parenthesized_keyword_props
    source = <<~'RBX'
      class Derived
        def render(field: uid(:field), count: 3)
          <div id={field} data-uid={uid(:field)} data-count={count}></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "derived.client.rbx")
                          .compile(client: "derived", browser_output: File.join(directory, "derived.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "derived.client.rbx", 1)

      markup = namespace.const_get(:Derived).new.render.markup
      div = markup[/<div[^>]*>/]
      default_id = div[/\bid="([^"]+)"/, 1]
      default_uid = div[/\bdata-uid="([^"]+)"/, 1]
      refute_nil default_id, markup
      refute_equal "field", default_id
      assert_equal default_uid, default_id
      assert_includes div, 'data-count="3"'

      explicit = namespace.const_get(:Derived).new.render(field: "explicit", count: 9).markup
      explicit_div = explicit[/<div[^>]*>/]
      assert_includes explicit_div, 'id="explicit"'
      assert_equal default_uid, explicit_div[/\bdata-uid="([^"]+)"/, 1]
      assert_includes explicit_div, 'data-count="9"'
    end
  end

  def test_direct_instance_render_uses_default_uid_scope_for_unparenthesized_keyword_props
    source = <<~'RBX'
      class Derived
        def render field: uid(:field), count: 3
          <div id={field} data-uid={uid(:field)} data-count={count}></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "derived.client.rbx")
                          .compile(client: "derived", browser_output: File.join(directory, "derived.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "derived.client.rbx", 1)

      markup = namespace.const_get(:Derived).new.render.markup
      div = markup[/<div[^>]*>/]
      default_id = div[/\bid="([^"]+)"/, 1]
      default_uid = div[/\bdata-uid="([^"]+)"/, 1]
      refute_nil default_id, markup
      refute_equal "field", default_id
      assert_equal default_uid, default_id
      assert_includes div, 'data-count="3"'

      explicit = namespace.const_get(:Derived).new.render(field: "explicit", count: 9).markup
      explicit_div = explicit[/<div[^>]*>/]
      assert_includes explicit_div, 'id="explicit"'
      assert_equal default_uid, explicit_div[/\bdata-uid="([^"]+)"/, 1]
      assert_includes explicit_div, 'data-count="9"'
    end
  end

  def test_client_root_wrapper_and_direct_render_match_ids_with_markup_helper_method
    source = <<~'RBX'
      class HelperClient
        def helper
          <span id={uid(:helper)}></span>
        end

        def render
          <div id={uid(:field)}></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "helper_client.client.rbx")
                          .compile(client: "helper_client", browser_output: File.join(directory, "helper_client.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "helper_client.client.rbx", 1)
      owner = namespace.const_get(:HelperClient)
      wrapper_id = owner.render.markup[/<div[^>]*\bid="([^"]+)"/, 1]
      direct_id = owner.new.render.markup[/<div[^>]*\bid="([^"]+)"/, 1]
      refute_equal "field", wrapper_id
      refute_equal "field", direct_id
      assert_equal wrapper_id, direct_id
    end
  end

  def test_unscoped_client_mount_without_uid_renders_from_direct_props_and_envelope
    source = <<~'RBX'
      class Plain
        def initialize(value = nil)
          @value = value
        end

        def render
          <output data-value={@value}>{@value}</output>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "plain.client.rbx")
                          .compile(client: "plain", browser_output: File.join(directory, "plain.rb"))
      direct, scoped = run_client(compiled.browser_component, <<~RUBY)
        first = FacetClient.mount('{"value":"direct"}')
        second = FacetClient.mount_scoped('{"value":"scoped"}', "_scope")
        puts JSON.generate([FacetClient.value(first), FacetClient.value(second)])
      RUBY
      assert_includes direct, 'data-value="direct">direct</output>'
      assert_includes scoped, 'data-value="scoped">scoped</output>'
    end
  end

  def test_client_mount_envelope_preserves_scope_and_large_numeric_props
    source = <<~'RBX'
      class EnvelopeProbe
        def render(number:)
          <output id={uid(:out)} data-number={number}>{number}</output>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "envelope_probe.client.rbx")
                          .compile(client: "envelope_probe", browser_output: File.join(directory, "envelope_probe.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "envelope_probe.client.rbx", 1)
      markup = namespace.const_get(:EnvelopeProbe).render(number: 9_007_199_254_740_993).markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      props = client_props(markup)
      server_id = markup[/<output[^>]*\bid="([^"]+)"/, 1]
      refute_nil scope, markup
      refute_nil server_id, markup

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal server_id, browser[/<output[^>]*\bid="([^"]+)"/, 1]
      assert_includes browser, 'data-number="9007199254740993">9007199254740993</output>'
    end
  end

  def test_scope_path_without_a_scope_disables_uid_but_allows_nested_invocation_scopes
    assert_nil HTML.with_scope_path(nil) { HTML::Scope.current_path }

    error = assert_raises(RuntimeError) { HTML.with_scope_path(nil) { HTML.uid(:field) } }
    assert_includes error.message, "uid requires an active render scope"

    nested = HTML.with_scope_path(nil) do
      HTML::Scope.with_invocation("nested.rb:1", nil) do
        HTML::Scope.with_invocation("nested.rb:2", "row") { HTML.uid(:field) }
      end
    end
    assert_match(/\Arbx_/, nested)
    refute_equal "rbx__", nested
  end

  def test_browser_components_do_not_depend_on_fiber_render_scopes
    Dir.mktmpdir do |directory|
      browser_output = File.join(directory, "field.browser.rb")
      RBX.new(<<~'RBX', "field.client.rbx")
        class Field
          def render
            <div id={uid(:field)}></div>
          end
        end
      RBX
         .compile(client: "field", browser_output: browser_output)
      assert File.file?(browser_output)
    end

    framework = File.expand_path("../framework", __dir__)
    output, error, status = Open3.capture3(
      RbConfig.ruby, "-I", framework, "-e", <<~RUBY
        require "json"
        require "facet/browser"
        abort "fiber storage loaded" if $LOADED_FEATURES.any? { |path| path.end_with?("html_scope_fiber.rb") }
        uid = HTML::Scope.with_root_scope("browser.rb:1") { HTML.uid(:field) }
        again = HTML::Scope.with_root_scope("browser.rb:1") { HTML.uid(:field) }
        puts JSON.generate({"uid" => uid, "repeat" => again})
      RUBY
    )
    assert status.success?, [output, error].join
    result = JSON.parse(output)
    uid = result.fetch("uid")
    refute_equal "field", uid
    assert_equal uid, result.fetch("repeat")
  end
end
