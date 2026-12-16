require "minitest/autorun"
require "cgi"
require "json"
require_relative "../../framework/rbx"
require_relative "../../framework/html"

class RBXKeysTest < Minitest::Test
  def test_html_tags_emit_marker_for_key_and_never_a_key_attribute
    fragment = render(<<~'RBX')
      def self.view
        <main><div key={:item} class="row">A</div><span key="literal">B</span></main>
      end
    RBX

    assert_equal '<main><div class="row" data-ruby-key="item">A</div><span data-ruby-key="literal">B</span></main>',
                 fragment.markup
    refute_match(/(?<![-\w])key=/, fragment.markup)
  end

  def test_nil_and_missing_html_keys_are_unkeyed
    fragment = render(<<~'RBX')
      def self.view
        <main><div key={nil}>A</div><span>B</span></main>
      end
    RBX

    assert_equal "<main><div>A</div><span>B</span></main>", fragment.markup
  end

  def test_html_key_values_normalize_to_escaped_strings
    fragment = render(<<~'RBX')
      def self.keyed(value)
        <i key={value}></i>
      end

      def self.view
        values = ["text", :sym, 42, 3.5, true, false]
        <main>{values.map { |value| keyed(value) }}</main>
      end
    RBX

    assert_equal '<main><i data-ruby-key="text"></i><i data-ruby-key="sym"></i><i data-ruby-key="42"></i>' \
                 '<i data-ruby-key="3.5"></i><i data-ruby-key="true"></i><i data-ruby-key="false"></i></main>',
                 fragment.markup

    escaped = render(<<~'RBX')
      def self.view
        <div key={'a"<&'}></div>
      end
    RBX
    assert_equal '<div data-ruby-key="a&quot;&lt;&amp;"></div>', escaped.markup
  end

  def test_invalid_html_key_values_raise_at_render_time
    source = <<~'RBX'
      def self.view
        value = [1, 2]
        <div key={value}></div>
      end
    RBX

    compiled = compile(source)
    error = assert_raises(RuntimeError) { evaluate(compiled).view }
    assert_includes error.message, "div"
    assert_includes error.message, "[1, 2]"
  end

  def test_keyed_module_and_local_components_mark_roots_without_receiving_key_prop
    fragment = render(<<~'RBX')
      module Card
        def self.render(title:)
          <article>{title}</article>
        end
      end

      def self.label(text:)
        <span>{text}</span>
      end

      def self.view
        <main><Card key="card" title="Hello" /><.Label key={:label} text="World" /></main>
      end
    RBX

    assert_equal '<main><article data-ruby-key="card">Hello</article><span data-ruby-key="label">World</span></main>',
                 fragment.markup
  end

  def test_keyed_component_marks_every_top_level_element_and_none_when_empty
    fragment = render(<<~'RBX')
      module Pair
        def self.render
          [item("One"), item("Two")]
        end

        def self.item(text)
          <p>{text}</p>
        end
      end

      module Blank
        def self.render
          "plain"
        end
      end

      module Nothing
        def self.render
          nil
        end
      end

      def self.view
        <main><Pair key="pair" /><Blank key="blank" /><Nothing key="nothing" /></main>
      end
    RBX

    assert_equal '<main><p data-ruby-key="pair">One</p><p data-ruby-key="pair">Two</p>plain</main>',
                 fragment.markup
  end

  def test_keyed_component_marks_multiple_roots_in_one_fragment_and_only_its_own_root
    fragment = render(<<~'RBX')
      module Group
        def self.render
          HTML::Fragment.new("<p>One</p><p>Two</p>")
        end
      end

      def self.card(children:)
        <article><span>{children}</span></article>
      end

      def self.view
        <main><Group key="group" /><.Card key="card"><b>Nested</b></.Card></main>
      end
    RBX

    assert_equal '<main><p data-ruby-key="group">One</p><p data-ruby-key="group">Two</p>' \
                 '<article data-ruby-key="card"><span><b>Nested</b></span></article></main>',
                 fragment.markup
  end

  def test_invalid_component_key_values_raise_at_render_time
    source = <<~'RBX'
      module Bad
        def self.render
          <p>Bad</p>
        end
      end

      def self.view
        value = {a: 1}
        <Bad key={value} />
      end
    RBX

    compiled = compile(source)
    error = assert_raises(RuntimeError) { evaluate(compiled).view }
    assert_includes error.message, "Bad"
    assert_includes error.message, "{a: 1}"
  end

  def test_keyed_client_component_marker_survives_mount_serialization
    client = <<~'RBX'
      class Child
        def render
          <button>Child</button>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        <section><Child key="child" /></section>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "child.client.rbx").compile(client: "child").server_source)
    namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source)
    markup = namespace.page.markup

    root = markup[/<button[^>]*>/]
    assert_includes root, 'data-ruby-key="child"'
    assert_includes root, 'data-ruby-component="child"'
    props = CGI.unescapeHTML(markup[/\bdata-ruby-props="([^"]+)"/, 1])
    refute JSON.parse(props).key?("key")
  end

  def test_keyed_client_component_marker_survives_nested_tree_serialization
    client = <<~'RBX'
      class Child
        def render
          <button>Child</button>
        end
      end
    RBX
    # The nested case is covered by a client wrapper that renders its children.
    wrapper = <<~'RBX'
      class Wrapper
        def render(children:)
          <section>{children}</section>
        end
      end
    RBX
    nested_page = <<~'RBX'
      def self.page
        <Wrapper><Child key="nested" /></Wrapper>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "child.client.rbx").compile(client: "child").server_source)
    namespace.module_eval(RBX.new(wrapper, "wrapper.client.rbx").compile(client: "wrapper").server_source)
    namespace.module_eval(RBX.new(nested_page, "nested_page.rbx").compile.server_source)
    markup = namespace.page.markup

    assert_match(/<button[^>]*data-ruby-key="nested"/, markup)
  end

  def test_builtins_reject_key_at_compile_time
    sources = {
      "Link" => '<Link key="x" to="/">Home</Link>',
      "Metadata" => '<Metadata key="x" />',
      "FacetRuntime" => '<FacetRuntime key="x" />',
      "JavaScriptImportMap" => '<JavaScriptImportMap key="x" />'
    }

    sources.each do |name, source|
      error = assert_raises(RuntimeError) { compile(source) }
      assert_match(/\Afixture\.rbx:1: #{Regexp.escape(name)}.*key/, error.message)
    end
  end

  def test_explicit_data_ruby_key_is_rejected_at_compile_time
    sources = [
      '<div data-ruby-key="x"></div>',
      '<Card data-ruby-key="x" />',
      '<.Card data-ruby-key="x" />',
      '<Link data-ruby-key="x" to="/">Home</Link>'
    ]

    sources.each do |source|
      error = assert_raises(RuntimeError) { compile(source) }
      assert_match(/\Afixture\.rbx:1: .*data-ruby-key/, error.message)
    end
  end

  private

  def compile(source, client: nil)
    RBX.new(source, "fixture.rbx").compile(client: client).server_source
  end

  def evaluate(compiled)
    namespace = Module.new
    namespace.module_eval(compiled, "fixture.rbx", 1)
    namespace
  end

  def render(source)
    require_source = compile(source)
    raise "expected compiled source to be loadable" if require_source.nil?

    evaluate(require_source).view
  end
end
