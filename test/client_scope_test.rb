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
        handle = FacetClient.mount(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal server_id, browser[/<div[^>]*\bid="([^"]+)"/, 1]
      browser_label = browser[/<label[^>]*>/]
      assert_includes browser_label, %(for="#{server_id}")
      assert_includes browser_label, %(aria-labelledby="#{server_id}")
      assert_equal server_label[/\bdata-uid="([^"]+)"/, 1], browser_label[/\bdata-uid="([^"]+)"/, 1]

      other_scope = "_otherscope"
      other = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount(#{props.dump}, #{other_scope.dump})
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
        handle = FacetClient.mount(#{props.dump}, #{scope.dump})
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
        handle = FacetClient.mount(#{props.dump}, #{scope.dump})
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
        first = FacetClient.mount(#{entries["a"][:props].dump}, #{entries["a"][:scope].dump})
        second = FacetClient.mount(#{entries["b"][:props].dump}, #{entries["b"][:scope].dump})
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

  def test_reused_keyed_client_siblings_under_separate_parent_groups_keep_created_mount_scopes
    source = <<~'RBX'
      class SharedCounter
        def render(caption:)
          <button id={uid(:btn)} data-uid={uid(:btn)}>{caption}</button>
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
      assert_equal 2, records.map { |record| record["id"] }.uniq.length, markup
      assert_equal 2, records.map { |record| record["scope"] }.uniq.length, markup
      assert_equal records[0], records[2], markup
      assert_equal records[1], records[3], markup
      refute_equal records[0]["id"], records[1]["id"], markup
      refute_equal records[0]["scope"], records[1]["scope"], markup
      refute_includes markup, 'data-ruby-key="dup"'
      records.each do |record|
        assert_equal record["id"], record["uid"], markup
        refute_nil record["scope"], markup
        refute_nil record["props"], markup
      end

      entries = records.map { |record| [record["props"], record["scope"]] }
      rendered = run_client(compiled.browser_component, <<~RUBY)
        entries = #{entries.inspect}
        puts JSON.generate(entries.map { |props, scope| FacetClient.value(FacetClient.mount(props, scope)) })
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
        handle = FacetClient.mount(#{props.dump}, #{scope.dump})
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
        handle = FacetClient.mount(#{explicit_props.dump}, #{explicit_scope.dump})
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
        handle = FacetClient.mount(#{props.dump}, #{scope.dump})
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
      _children, records = JSON.parse(CGI.unescapeHTML(markup[/\bdata-ruby-tree="([^"]+)"/, 1]))
      inner_props = records[0][2]
      inner_scope = records[0][4]
      server_inner_id = markup[/<button[^>]*\bid="([^"]+)"/, 1]
      server_inner_uid = markup[/<button[^>]*\bdata-uid="([^"]+)"/, 1]
      refute_equal "inner", server_inner_id
      assert_equal server_inner_id, server_inner_uid

      browser = run_client(inner.browser_component, <<~RUBY)
        handle = FacetClient.mount(#{inner_props.dump}, #{inner_scope.dump})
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
          <button id={uid(:inner)} data-uid={uid(:inner)}>Inner</button>
        end
      end
    RBX
    outer_source = <<~'RBX'
      class Outer
        def render(children:)
          <section id={uid(:outer)} data-uid={uid(:outer)}>{children}</section>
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
        handle = FacetClient.mount(#{inner_props.dump}, #{inner_scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      assert_equal inner_server_id, browser[/<button[^>]*\bid="([^"]+)"/, 1]
      refute_equal "inner", inner_server_id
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
        handle = FacetClient.mount(#{props.dump}, #{scope.dump})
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

  def test_client_component_nested_hash_and_array_props_serialize_as_plain_json
    source = <<~'RBX'
      class PropPanel
        def render(details:)
          <div data-details={details.inspect}></div>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        details = {"list" => [:one, ["nested", :two]], "map" => {"key" => :three}, "text" => "plain"}
        <PropPanel details={details} />
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "prop_panel.client.rbx")
                          .compile(client: "prop_panel", browser_output: File.join(directory, "prop_panel.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "prop_panel.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source, "page.rbx", 1)
      markup = namespace.page.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      props = client_props(markup)
      server_details = CGI.unescapeHTML(markup[/<div[^>]*\bdata-details="([^"]*)"/, 1])
      assert_includes server_details, '"list" => [:one, ["nested", :two]]'
      assert_includes server_details, '"map" => {"key" => :three}'
      assert_includes props, '"list":["one",["nested","two"]]'

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      browser_details = CGI.unescapeHTML(browser[/<div[^>]*\bdata-details="([^"]*)"/, 1])
      assert_includes browser_details, '"list" => ["one", ["nested", "two"]]'
      assert_includes browser_details, '"map" => {"key" => "three"}'
      assert_includes browser_details, '"text" => "plain"'
    end
  end

  def test_client_props_are_plain_json_without_symbol_wrapper_helpers
    refute_respond_to HTML, :encode_client_props
    refute_respond_to HTML, :revive_client_props

    source = <<~'RBX'
      class LiteralPanel
        def render(details:)
          <div data-details={details.inspect}></div>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        details = {
          "literal_hash" => {"__facet_client_symbol" => "literal"},
          "symbol" => :value
        }
        <LiteralPanel details={details} />
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "literal_panel.client.rbx")
                          .compile(client: "literal_panel", browser_output: File.join(directory, "literal_panel.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "literal_panel.client.rbx", 1)
      namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source, "page.rbx", 1)
      markup = namespace.page.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      props = client_props(markup)
      assert_includes props, '"__facet_client_symbol":"literal"'
      assert_includes props, '"symbol":"value"'

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      browser_details = CGI.unescapeHTML(browser[/<div[^>]*\bdata-details="([^"]*)"/, 1])
      assert_includes browser_details, '"__facet_client_symbol" => "literal"'
      assert_includes browser_details, '"symbol" => "value"'
    end
  end

  def test_nested_client_tree_records_preserve_plain_props_and_scope
    inner_source = <<~'RBX'
      class Inner
        def render(field:)
          <button id={uid(:inner)} data-prop={field} data-uid={uid(:inner)}>Inner</button>
        end
      end
    RBX
    outer_source = <<~'RBX'
      class Outer
        def render(children:)
          <section id={uid(:outer)}>{children}</section>
        end
      end
    RBX
    page_source = <<~'RBX'
      def self.page
        <Outer><Inner field={uid(:inner)} /></Outer>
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
        handle = FacetClient.mount(#{inner_props.dump}, #{inner_scope.dump})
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
          <div id={uid(:field)} data-uid={uid(:field)}></div>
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
        uid = HTML::Scope.with_root_scope("browser.rb:1") { HTML.uid(:field) }
        again = HTML::Scope.with_root_scope("browser.rb:1") { HTML.uid(:field) }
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
    assert_match(/\Arbx_/, uid)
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
end
