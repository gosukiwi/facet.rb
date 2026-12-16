require "minitest/autorun"
require_relative "../../framework/rbx"
require_relative "../../framework/html"
require_relative "../../framework/response"

class RBXAttributeSpreadsTest < Minitest::Test
  def test_bare_boolean_html_attribute_is_replaced_by_later_spread
    fragment = render(<<~'RBX')
      def self.view
        <input disabled {**{disabled: false}} />
      end
    RBX

    assert_equal '<input>', fragment.markup
  end

  def test_bare_boolean_html_attributes_are_true_and_case_insensitive
    fragment = render(<<~'RBX')
      def self.view
        <input disabled CHECKED title="x" {**{checked: false}} />
      end
    RBX

    assert_equal '<input disabled title="x">', fragment.markup
  end

  def test_bare_boolean_html_attribute_replaces_earlier_spread
    fragment = render(<<~'RBX')
      def self.view
        <input {**{disabled: false, checked: true}} disabled />
      end
    RBX

    assert_equal '<input disabled checked>', fragment.markup
  end

  def test_bare_attributes_require_boolean_html_names_and_values_elsewhere
    ['<div title>', '<Box disabled />', '<Metadata disabled />'].each do |markup|
      source = "def self.view\n  #{markup}\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }

      assert_match(/fixture\.rbx:2:/, error.message)
    end
  end

  def test_renders_attribute_spreads_with_explicit_attributes_and_whitespace
    fragment = render(<<~'RBX')
      def self.view
        attrs = {"id" => "post", class: "card", disabled: true}
        more = {:title => "Second"}
        <div { **attrs } data-kind="entry" {** more }>Body</div>
      end
    RBX

    assert_equal '<div id="post" class="card" disabled data-kind="entry" title="Second">Body</div>', fragment.markup
  end

  def test_rejects_malformed_attribute_spreads_at_compile_time
    [
      "{key: value}",
      "{**attrs, id: \"x\"}",
      "{**attrs,}",
      "{**attrs # comment\n}",
      "{# comment\n**attrs}",
      "{**attrs;}",
      "{**; attrs}",
      "{}",
      "{**}"
    ].each do |spread|
      source = "def self.view\n  attrs = {}\n  <div #{spread}></div>\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }

      assert_match(/fixture\.rbx:3:/, error.message, spread)
    end
  end

  def test_attribute_spread_accepts_only_a_hash_or_nil
    fragment = render("def self.view\n  attrs = nil\n  <div title=\"x\" {**attrs}></div>\nend\n")
    assert_equal '<div title="x"></div>', fragment.markup

    error = assert_raises(RuntimeError) { render("def self.view\n  <div {**42}></div>\nend\n") }
    assert_match(/div/, error.message)
    assert_match(/42/, error.message)

    error = assert_raises(RuntimeError) do
      render(<<~'RBX')
        def self.view
          value = Object.new
          def value.to_hash; {"id" => "wrong"}; end
          <div {**value}></div>
        end
      RBX
    end
    assert_match(/div/, error.message)
    assert_match(/#<Object/, error.message)
  end

  def test_attribute_spread_validates_keys_and_attribute_names
    fragment = render(<<~'RBX')
      def self.view
        attrs = {"aria-label" => "x", _custom: "y", "xml:lang" => "z"}
        <div {**attrs}></div>
      end
    RBX
    assert_equal '<div aria-label="x" _custom="y" xml:lang="z"></div>', fragment.markup

    [1, nil, :"bad key", "1bad", "bad name", "bad=name", "café"].each do |key|
      source = "def self.view\n  attrs = {#{key.inspect} => \"x\"}\n  <div {**attrs}></div>\nend\n"
      error = assert_raises(RuntimeError) { render(source) }
      assert_match(/div/, error.message, key.inspect)
      assert_includes error.message, key.to_s, key.inspect
    end
  end

  def test_attribute_spreads_merge_case_insensitively_and_keep_first_position
    fragment = render(<<~'RBX')
      def self.view
        first = {"ID" => "old", "class" => "one", "data-x" => 1}
        second = {"id" => "new", "CLASS" => "two"}
        <div {**first} data-x="explicit" {**second} title="t"></div>
      end
    RBX
    assert_equal '<div id="new" CLASS="two" data-x="explicit" title="t"></div>', fragment.markup

    fragment = render(<<~'RBX')
      def self.view
        <div ID="old" {**{"id" => "new", "ID" => "latest"}}></div>
      end
    RBX
    assert_equal '<div ID="latest"></div>', fragment.markup
  end

  def test_attribute_spreads_replace_values_without_merging_class_or_style
    fragment = render(<<~'RBX')
      def self.view
        spread = {"class" => "spread", "style" => "color:red", "title" => "old", "id" => "x"}
        empty = {}
        <div style="display:block" {**spread} {**empty} title={nil} class="final"></div>
      end
    RBX
    assert_equal '<div style="color:red" class="final" title="" id="x"></div>', fragment.markup
  end

  def test_attribute_spreads_use_html_attribute_rendering_rules
    fragment = render(<<~'RBX')
      def self.view
        attrs = {
          "title" => "<a & \"b\" 'c'>",
          "data-nil" => nil,
          "CHECKED" => true,
          "disabled" => false,
          "required" => nil,
          "open" => "",
          "autofocus" => 0,
          "data-false" => false
        }
        <div {**attrs}></div>
      end
    RBX
    assert_equal '<div title="&lt;a &amp; &quot;b&quot; &#39;c&#39;&gt;" data-nil="" CHECKED open="" autofocus="0" data-false="false"></div>', fragment.markup
  end

  def test_attribute_spreads_reject_reserved_and_handler_names
    %w[on ONLOAD on_click once key KEY ref REF js_adapter JS_ADAPTER options OPTIONS
       data-ruby-component DATA-RUBY-x Data-Ruby-foo].each do |name|
      source = "def self.view\n  attrs = {#{name.dump} => \"x\"}\n  <div {**attrs}></div>\nend\n"
      error = assert_raises(RuntimeError) { render(source) }
      assert_match(/div/, error.message, name)
      assert_includes error.message, name, name
    end
  end

  def test_rejects_duplicate_html_attributes_case_insensitively_across_spreads
    ['<input name="one" NAME="two" />', '<input id="a" {**attrs} ID="b" />'].each do |markup|
      source = "def self.view\n  attrs = {}\n  #{markup}\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }
      assert_match(/fixture\.rbx:3: duplicate attribute/, error.message)
    end
  end

  def test_builtin_tags_reject_attribute_spreads_at_compile_time
    {
      'Link' => '<Link to="/" {**attrs}>Home</Link>',
      'Metadata' => '<Metadata {**attrs} />',
      'FacetRuntime' => '<FacetRuntime {**attrs} />',
      'JavaScriptImportMap' => '<JavaScriptImportMap {**attrs} />'
    }.each do |tag, markup|
      source = "def self.view\n  attrs = {}\n  #{markup}\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }
      assert_match(/fixture\.rbx:3:/, error.message, tag)
      assert_match(/#{tag}/, error.message, tag)
    end
  end

  def test_attribute_spreads_evaluate_once_in_source_order
    source = <<~'RBX'
      def self.view
        $spread_calls = []
        value = ->(label, result) { $spread_calls << label; result }
        <div id={value.call(:id, "a")} {**value.call(:one, {"class" => "c"})} title={value.call(:title, "t")} {**value.call(:two, {"id" => "b"})}></div>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)
    fragment = namespace.view

    assert_equal '<div id="b" class="c" title="t"></div>', fragment.markup
    assert_equal %i[id one title two], $spread_calls
  end

  def test_attribute_spread_raises_at_invalid_entry_and_skips_later_expressions
    source = <<~'RBX'
      def self.view
        $spread_calls = []
        value = ->(label, result) { $spread_calls << label; result }
        <div {**value.call(:first, {"id" => "1"})} title={value.call(:explicit, "t")} {**value.call(:bad, {1 => "x"})} hidden={value.call(:after, true)}></div>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)
    error = assert_raises(RuntimeError) { namespace.view }

    assert_match(/div/, error.message)
    assert_equal %i[first explicit bad], $spread_calls
  end

  def test_mail_views_escape_attribute_spread_values
    source = <<~'RBX'
      module Message
        def self.render
          attrs = {"title" => '<script>alert("x")</script> & "q"'}
          <div {**attrs} disabled={false}></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    result = namespace.const_get(:Message).render

    assert_equal '<div title="&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &amp; &quot;q&quot;"></div>', result.markup
  end

  def test_component_spreads_merge_module_and_local_props_in_source_order
    fragment = render(<<~'RBX')
      module Card
        def self.render(title:, **props)
          <section class={props[:class]} style={props[:style]} data-title={title}></section>
        end
      end

      def self.field(label:, hint: nil)
        <label data-label={label}>{hint}</label>
      end

      def self.view
        first = {"class" => "spread", "style" => "color:red", "title" => "old"}
        second = {:style => "display:block", "title" => "new"}
        <div>
          <Card title="explicit" {**first} {**second} />
          <Card {**first} class="final" />
          <.Field {**{label: "old"}} label="explicit" {**{hint: "hint"}} />
        </div>
      end
    RBX

    assert_equal '<div><section class="spread" style="display:block" data-title="new"></section>' \
                 '<section class="final" style="color:red" data-title="old"></section>' \
                 '<label data-label="explicit">hint</label></div>',
                 fragment.markup
  end

  def test_component_spreads_use_exact_prop_names_and_symbol_keys
    fragment = render(<<~'RBX')
      module Exact
        def self.render(fooBar:, foobar:, title: "default", count: 0)
          <p data-camel={fooBar} data-lower={foobar} data-title={title.nil? ? "nil" : title} data-count={count}>{fooBar}/{foobar}</p>
        end
      end

      def self.view
        <main>
          <Exact fooBar="A" foobar="b" />
          <Exact {**{"fooBar" => "one", :fooBar => "two", "foobar" => "lower", "title" => "first", :title => "second", "count" => 1}} {**{"count" => 2}} {**{"title" => nil}} />
        </main>
      end
    RBX

    assert_equal '<main><p data-camel="A" data-lower="b" data-title="default" data-count="0">A/b</p>' \
                 '<p data-camel="two" data-lower="lower" data-title="nil" data-count="2">two/lower</p></main>',
                 fragment.markup
  end

  def test_explicit_component_props_compare_exactly_at_compile_time
    error = assert_raises(RuntimeError) { compile('<Card title="a" title="b" />') }
    assert_match(/fixture\.rbx:1: duplicate attribute title/, error.message)

    fragment = render(<<~'RBX')
      module Exact
        def self.render(fooBar:, foobar:)
          <p>{fooBar}/{foobar}</p>
        end
      end

      def self.view
        <Exact fooBar="camel" foobar="lower" />
      end
    RBX
    assert_equal '<p>camel/lower</p>', fragment.markup
  end

  def test_component_spread_accepts_only_a_hash_or_nil
    fragment = render(<<~'RBX')
      module Card
        def self.render(title: nil)
          <p>{title}</p>
        end
      end

      def self.view
        attrs = nil
        <Card title="ok" {**attrs} />
      end
    RBX
    assert_equal '<p>ok</p>', fragment.markup

    error = assert_raises(RuntimeError) do
      render(<<~'RBX')
        module Card
          def self.render(**props)
            <p>ok</p>
          end
        end

        def self.view
          <Card {**42} />
        end
      RBX
    end
    assert_match(/Card/, error.message)
    assert_match(/42/, error.message)

    error = assert_raises(RuntimeError) do
      render(<<~'RBX')
        module Card
          def self.render(**props)
            <p>ok</p>
          end
        end

        def self.view
          value = Object.new
          def value.to_hash; {"title" => "wrong"}; end
          <Card {**value} />
        end
      RBX
    end
    assert_match(/Card/, error.message)
    assert_match(/#<Object/, error.message)
  end

  def test_component_spread_validates_keys_and_prop_names
    fragment = render(<<~'RBX')
      module Card
        def self.render(fooBar:, _custom: nil)
          <p data-camel={fooBar} data-custom={_custom}></p>
        end
      end

      def self.view
        <Card {**{"fooBar" => "value", "_custom" => "ok"}} />
      end
    RBX
    assert_equal '<p data-camel="value" data-custom="ok"></p>', fragment.markup

    [1, nil, :"bad key", "Upper", "1bad", "bad-name", "bad name", "café"].each do |key|
      source = <<~RBX
        module Card
          def self.render(**props)
            <p>ok</p>
          end
        end
        def self.view
          attrs = {#{key.inspect} => "x"}
          <Card {**attrs} />
        end
      RBX
      error = assert_raises(RuntimeError, key.inspect) { render(source) }
      assert_match(/Card/, error.message, key.inspect)
      assert_includes error.message, key.to_s, key.inspect
    end

    ["key", :key].each do |key|
      source = <<~RBX
        module Card
          def self.render(**props)
            <p>ok</p>
          end
        end
        def self.view
          attrs = {#{key.inspect} => "x"}
          <Card {**attrs} />
        end
      RBX
      error = assert_raises(RuntimeError, key.inspect) { render(source) }
      assert_match(/Card/, error.message, key.inspect)
      assert_includes error.message, "key", key.inspect
    end
  end

  def test_component_spread_evaluates_once_left_to_right_and_stops_on_invalid_entry
    source = <<~'RBX'
      module Card
        def self.render(**props)
          $spread_component_calls << props
          <p>{props[:title]}</p>
        end
      end

      def self.view
        $spread_calls = []
        $spread_component_calls = []
        value = ->(label, result) { $spread_calls << label; result }
        <Card title={value.call(:explicit, "t")} {**value.call(:one, {"id" => 1})} {**value.call(:two, {"title" => "final"})} />
      end

      def self.bad_view
        $spread_calls = []
        $spread_component_calls = []
        value = ->(label, result) { $spread_calls << label; result }
        <Card title={value.call(:explicit, "t")} {**value.call(:first, {"id" => 1})} {**value.call(:bad, {1 => "x"})} id={value.call(:after, "no")} />
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)

    assert_equal '<p>final</p>', namespace.view.markup
    assert_equal %i[explicit one two], $spread_calls
    assert_equal [{ title: "final", id: 1 }], $spread_component_calls

    error = assert_raises(RuntimeError) { namespace.bad_view }
    assert_match(/Card/, error.message)
    assert_includes error.message, "1"
    assert_equal %i[explicit first bad], $spread_calls
    assert_empty $spread_component_calls
  end

  def test_paired_components_supply_spread_props_before_children
    source = <<~'RBX'
      module Box
        def self.render(title:, children:)
          <section data-title={title}>{children}</section>
        end
      end

      def self.wrap(title:, children:)
        <article data-title={title}>{children}</article>
      end

      def self.view
        $paired_order = []
        value = ->(label, result) { $paired_order << label; result }
        <main>
          <Box title={value.call(:explicit, "a")} {**value.call(:spread, {"title" => "b"})}>{value.call(:child, "kid")}</Box>
          <.Wrap {**value.call(:local_spread, {"title" => "local"})}>{value.call(:local_child, "<b>")}</.Wrap>
        </main>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)

    assert_equal '<main><section data-title="b">kid</section><article data-title="local">&lt;b&gt;</article></main>',
                 namespace.view.markup
    assert_equal %i[explicit spread child local_spread local_child], $paired_order
  end

  def test_paired_component_children_from_spread_fail_at_render_time
    ['{"children" => nil}', '{children: "x"}', '{"children" => "x"}'].each do |spread|
      source = <<~RBX
        module Box
          def self.render(children: nil)
            $paired_component_calls << children
            <section>{children}</section>
          end
        end

        def self.view
          $paired_calls = []
          $paired_component_calls = []
          value = ->(label, result) { $paired_calls << label; result }
          <Box {**value.call(:first, {"title" => "x"})} {**value.call(:spread, #{spread})} {**value.call(:after, {"id" => 1})}>{value.call(:child, "kid")}</Box>
        end
      RBX
      namespace = Module.new
      namespace.module_eval(compile(source), "fixture.rbx", 1)

      error = assert_raises(RuntimeError) { namespace.view }
      assert_match(/Box/, error.message)
      assert_includes error.message, "children"
      assert_equal %i[first spread], $paired_calls
      assert_empty $paired_component_calls
    end
  end

  def test_paired_component_explicit_children_still_rejected_with_spreads
    source = "def self.view\n  attrs = {}\n  <Box {**attrs} children={1}></Box>\nend\n"
    error = assert_raises(RuntimeError) { compile(source) }
    assert_match(/fixture\.rbx:3: paired components cannot specify children/, error.message)
  end

  def test_self_closing_component_accepts_children_from_spread
    fragment = render(<<~'RBX')
      module Box
        def self.render(children: "default")
          <div>{children}</div>
        end
      end

      def self.view
        <main><Box {**{children: "<&"}} /><Box children="explicit" /></main>
      end
    RBX

    assert_equal "<main><div>&lt;&amp;</div><div>explicit</div></main>", fragment.markup
  end

  def test_component_tags_use_the_same_spread_syntax_validation
    ["{**attrs, title: \"x\"}", "{**attrs,}", "{**attrs;}", "{**}"].each do |spread|
      source = "def self.view\n  attrs = {}\n  <Card #{spread} />\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }

      assert_match(/fixture\.rbx:3:/, error.message, spread)
    end
  end

  def test_mail_views_support_component_spreads_and_keep_client_restrictions
    source = <<~'RBX'
      module Box
        def self.render(title:, children: nil)
          <section title={title}>{children}</section>
        end
      end

      module Message
        def self.label(text:)
          <strong>{text}</strong>
        end

        def self.render
          box_attrs = {"title" => "Hello"}
          label_attrs = {"text" => "<&"}
          <div><Box {**box_attrs}>Body</Box><.Label {**label_attrs} /></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    result = namespace.const_get(:Message).render
    assert_equal '<div><section title="Hello">Body</section><strong>&lt;&amp;</strong></div>', result.markup

    client = <<~'RBX'
      class Client
        def render
          <button>Client</button>
        end
      end
    RBX
    mail = <<~'RBX'
      module Message
        def self.render
          attrs = {}
          <div><Client {**attrs} /></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(client, client: "client"))
    namespace.module_eval(RBX.new(mail, "mail.rbx").compile(mail: :template).server_source)
    error = assert_raises(RuntimeError) { namespace.const_get(:Message).render }
    assert_match(/mail\.rbx:4: client component <Client> is not allowed in mail views/, error.message)
  end

  private

  def compile(source, client: nil)
    RBX.new(source, "fixture.rbx").compile(client: client).server_source
  end

  def render(source)
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)
    namespace.view
  end
end
