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

  def test_duplicate_html_sibling_keys_are_rendered_unkeyed
    fragment = render(<<~'RBX')
      def self.view
        <main><div key="dup">A</div><span key="dup">B</span><p key="unique">C</p><i>D</i></main>
      end
    RBX

    assert_equal "<main><div>A</div><span>B</span><p data-ruby-key=\"unique\">C</p><i>D</i></main>",
                 fragment.markup
  end

  def test_duplicate_keys_are_scoped_to_each_parent
    fragment = render(<<~'RBX')
      def self.view
        <main>
          <section><p key="same">A</p></section>
          <section><p key="same">B</p></section>
        </main>
      end
    RBX

    assert_equal '<main><section><p data-ruby-key="same">A</p></section>' \
                 '<section><p data-ruby-key="same">B</p></section></main>',
                 fragment.markup
  end

  def test_duplicate_component_keys_omit_every_root_marker_for_duplicates
    fragment = render(<<~'RBX')
      module Pair
        def self.render(text:)
          [item("#{text}-1"), item("#{text}-2")]
        end

        def self.item(text)
          <p>{text}</p>
        end
      end

      module Single
        def self.render(text:)
          <span>{text}</span>
        end
      end

      def self.view
        <main>
          <Pair key="dup" text="A" />
          <Single key="dup" text="B" />
          <Pair key="unique" text="C" />
        </main>
      end
    RBX

    assert_equal '<main><p>A-1</p><p>A-2</p><span>B</span>' \
                 '<p data-ruby-key="unique">C-1</p><p data-ruby-key="unique">C-2</p></main>',
                 fragment.markup
  end

  def test_duplicate_keys_from_expression_loops_are_unkeyed
    fragment = render(<<~'RBX')
      def self.row(id, name)
        <li key={id}>{name}</li>
      end

      def self.view
        values = [[1, "One"], [2, "Two"], [2, "Again"], [3, "Three"]]
        <ul>{values.map { |id, name| row(id, name) }}</ul>
      end
    RBX

    assert_equal '<ul><li data-ruby-key="1">One</li><li>Two</li><li>Again</li>' \
                 '<li data-ruby-key="3">Three</li></ul>',
                 fragment.markup
  end

  def test_duplicate_markers_are_evaluated_on_every_render
    namespace = evaluate(compile(<<~'RBX'))
      def self.row(item)
        <li key={item[:id]}>{item[:name]}</li>
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    duplicate = namespace.view([{id: 1, name: "A"}, {id: 1, name: "B"}, {id: 2, name: "C"}])
    assert_equal "<ul><li>A</li><li>B</li><li data-ruby-key=\"2\">C</li></ul>", duplicate.markup

    unique = namespace.view([{id: 1, name: "A"}, {id: 2, name: "C"}])
    assert_equal '<ul><li data-ruby-key="1">A</li><li data-ruby-key="2">C</li></ul>', unique.markup

    newly_duplicate = namespace.view([{id: 1, name: "A"}, {id: 2, name: "C"}, {id: 2, name: "D"}])
    assert_equal "<ul><li data-ruby-key=\"1\">A</li><li>C</li><li>D</li></ul>", newly_duplicate.markup
  end

  def test_development_render_warns_once_per_parent_with_duplicate_keys
    source = <<~'RBX'
      def self.view
        <main>
          <div>
            <p key="dup">A</p>
            <p key="dup">B</p>
            <span key="other">C</span>
            <span key="other">D</span>
          </div>
        </main>
      end
    RBX
    namespace = evaluate(compile(source, development: true))

    _out, err = capture_io { namespace.view }
    warnings = err.lines.grep(/duplicate sibling keys/)
    assert_equal 1, warnings.length, err
    assert_includes warnings.first, "dup"
    assert_includes warnings.first, "other"
    assert warnings.first.start_with?("Facet warning:"), warnings.first

    _out, err = capture_io { namespace.view }
    assert_equal 1, err.lines.grep(/duplicate sibling keys/).length, err
  end

  def test_production_render_does_not_warn_about_duplicate_keys
    source = <<~'RBX'
      def self.view
        <main><p key="dup">A</p><p key="dup">B</p></main>
      end
    RBX
    namespace = evaluate(compile(source))

    _out, err = capture_io { namespace.view }
    assert_empty err
  end

  def test_development_warnings_work_for_client_component_compilation
    source = <<~'RBX'
      class WarningCounter
        def render
          <div><p key="dup">A</p><p key="dup">B</p><p key="ok">C</p></div>
        end
      end
    RBX
    compiled = RBX.new(source, "warning_counter.client.rbx").compile(client: "warning_counter", development: true)
    namespace = Module.new
    namespace.module_eval(compiled.server_source, "warning_counter.client.rbx", 1)
    instance = namespace.const_get(:WarningCounter).new

    _out, err = capture_io { instance.render }
    assert_includes err, "Facet warning:"
    assert_includes err, "duplicate sibling keys"
    assert_includes err, "dup"
  end

  def test_keyed_root_remains_a_fragment_with_metadata_and_script_provenance
    namespace = evaluate(compile(<<~'RBX'))
      def self.view
        <section key="root"><Metadata title="Keyed root" /><script>ok()</script></section>
      end
    RBX
    fragment = namespace.view

    assert_kind_of HTML::Fragment, fragment
    assert_equal({ "title" => "Keyed root" }, fragment.metadata)
    assert_includes fragment.script_location, "literal script is not allowed in mail views"
    assert_equal '<section data-ruby-key="root"><script>ok()</script></section>', fragment.markup
  end

  def test_duplicate_keyed_client_components_omit_markers
    client = <<~'RBX'
      class Child
        def render
          <button>Child</button>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        <section><Child key="dup" /><Child key="dup" /><Child key="unique" /></section>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "child.client.rbx").compile(client: "child").server_source)
    namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source)
    markup = namespace.page.markup

    refute_includes markup, 'data-ruby-key="dup"'
    assert_equal 1, markup.scan('data-ruby-key="unique"').length
  end

  def test_mixed_case_explicit_data_ruby_key_is_rejected_at_compile_time
    sources = [
      '<div DATA-RUBY-KEY="x"></div>',
      '<div data-ruby-key="a" DATA-RUBY-KEY="b"></div>',
      '<Card DATA-RUBY-KEY="x" />',
      '<.Card Data-Ruby-Key="x" />',
      '<Link DATA-RUBY-KEY="x" to="/">Home</Link>',
      '<Metadata Data-Ruby-Key="x" />',
      '<FacetRuntime DATA-RUBY-KEY="x" />',
      '<JavaScriptImportMap dAtA-rUbY-kEy="x" />'
    ]

    sources.each do |source|
      error = assert_raises(RuntimeError) { compile(source) }
      assert_match(/\Afixture\.rbx:1: .*data-ruby-key/i, error.message)
    end
  end

  def test_builtins_reject_mixed_case_key_at_compile_time
    sources = {
      "Link" => ['<Link KEY="x" to="/">Home</Link>', '<Link Key="x" to="/">Home</Link>'],
      "Metadata" => ['<Metadata KEY="x" />', '<Metadata Key="x" />'],
      "FacetRuntime" => ['<FacetRuntime Key="x" />'],
      "JavaScriptImportMap" => ['<JavaScriptImportMap KEY="x" />']
    }

    sources.each do |name, variants|
      variants.each do |source|
        error = assert_raises(RuntimeError) { compile(source) }
        assert_match(/\Afixture\.rbx:1: #{Regexp.escape(name)}.*does not accept key/, error.message)
      end
    end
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

  def test_mixed_case_html_key_is_keyed_and_never_emitted_as_an_attribute
    fragment = render(<<~'RBX')
      def self.view
        <main><div KEY="upper" class="row">A</div><span Key={:mixed}>B</span></main>
      end
    RBX

    assert_equal '<main><div class="row" data-ruby-key="upper">A</div>' \
                 '<span data-ruby-key="mixed">B</span></main>',
                 fragment.markup
    refute_match(/(?<![-\w])key=/i, fragment.markup)
  end

  def test_mixed_case_component_key_is_identity_not_a_prop
    fragment = render(<<~'RBX')
      module Card
        def self.render(text:)
          <article>{text}</article>
        end
      end

      def self.local_card(text:)
        <article>{text}</article>
      end

      def self.view
        <main><Card KEY="upper" text="A" /><.LocalCard Key={:mixed} text="B" /></main>
      end
    RBX

    assert_equal '<main><article data-ruby-key="upper">A</article>' \
                 '<article data-ruby-key="mixed">B</article></main>',
                 fragment.markup
  end

  def test_mixed_case_non_key_component_props_remain_invalid
    error = assert_raises(RuntimeError) do
      compile('<Card Other="x" />')
    end

    assert_includes error.message, "invalid component prop Other"
  end

  private

  def compile(source, client: nil, development: false)
    RBX.new(source, "fixture.rbx").compile(client: client, development: development).server_source
  end

  def evaluate(compiled)
    namespace = Module.new
    namespace.module_eval(compiled, "fixture.rbx", 1)
    namespace
  end

  def render(source, development: false)
    require_source = compile(source, development: development)
    raise "expected compiled source to be loadable" if require_source.nil?

    evaluate(require_source).view
  end
end
