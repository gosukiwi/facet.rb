require "minitest/autorun"
require_relative "../../framework/rbx"
require_relative "../../framework/html"

class RBXScopesTest < Minitest::Test
  REFERENCE_ATTRIBUTES = %w[
    id for form list headers popovertarget commandfor
    aria-labelledby aria-describedby aria-controls aria-owns
    aria-flowto aria-details aria-errormessage aria-activedescendant
  ].freeze

  def test_symbol_id_attribute_matches_uid_and_literal_id_stays_literal
    fragment = render(<<~'RBX')
      def self.view
        <div id={:field} data-uid={uid(:field)}></div>
      end
    RBX

    id = fragment.markup[/\bid="([^"]+)"/, 1]
    assert_equal fragment.markup[/\bdata-uid="([^"]+)"/, 1], id
    refute_equal "field", id

    literal = render(<<~'RBX')
      def self.view
        <div id="field"></div>
      end
    RBX
    assert_equal '<div id="field"></div>', literal.markup
  end

  def test_symbol_reference_attributes_resolve_case_insensitively_and_strings_stay_literal
    REFERENCE_ATTRIBUTES.each do |name|
      mixed = name.chars.each_with_index.map do |char, index|
        char.match?(/[a-z]/) && index.even? ? char.upcase : char
      end.join
      fragment = render(<<~RBX)
        def self.view
          <div #{mixed}={:target} data-uid={uid(:target)}></div>
        end
      RBX
      expected = fragment.markup[/\bdata-uid="([^"]+)"/, 1]
      actual = fragment.markup[/\b#{Regexp.escape(name)}="([^"]*)"/i, 1]
      assert_equal expected, actual, name
      refute_equal "target", actual, name

      literal = render(<<~RBX)
        def self.view
          <div #{mixed}="target"></div>
        end
      RBX
      assert_equal "<div #{mixed}=\"target\"></div>", literal.markup, name
    end
  end

  def test_symbol_values_on_other_attributes_keep_their_string_rendering
    fragment = render(<<~'RBX')
      def self.view
        <div title={:name} data-value={:other}></div>
      end
    RBX

    assert_equal '<div title="name" data-value="other"></div>', fragment.markup
  end

  def test_symbol_component_props_stay_symbols
    fragment = render(<<~'RBX')
      module Card
        def self.render(text:)
          <span>{text.inspect}</span>
        end
      end

      def self.view
        <main><Card text={:name} /></main>
      end
    RBX

    assert_equal "<main><span>:name</span></main>", fragment.markup
  end

  def test_uid_accepts_strings_and_symbols_and_rejects_invalid_arguments
    fragment = render(<<~'RBX')
      def self.view
        <div id={:name} data-symbol={uid(:name)} data-string={uid("name")}></div>
      end
    RBX

    id = fragment.markup[/\bid="([^"]+)"/, 1]
    assert_equal id, fragment.markup[/\bdata-symbol="([^"]+)"/, 1]
    assert_equal id, fragment.markup[/\bdata-string="([^"]+)"/, 1]

    error = assert_raises(ArgumentError) do
      render(<<~'RBX')
        def self.view
          <p>{uid(123)}</p>
        end
      RBX
    end
    assert_includes error.message, "String or Symbol"
  end

  def test_uid_outside_a_render_scope_raises
    namespace = evaluate(compile(<<~'RBX'))
      def self.outside
        uid(:field)
      end
    RBX

    error = assert_raises(RuntimeError) { namespace.outside }
    assert_includes error.message, "uid requires an active render scope"
  end

  def test_uid_works_in_helpers_local_components_and_mail_views
    source = <<~'RBX'
      module Message
        def self.helper
          uid(:field)
        end

        def self.label(text:)
          <label id={:field}>{text}</label>
        end

        def self.render
          <div id={:field} data-helper={helper}><.Label text="Mail" /></div>
        end
      end
    RBX
    namespace = evaluate(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    markup = namespace.const_get(:Message).render.markup

    id = markup[/<div id="([^"]+)"/, 1]
    refute_equal "field", id
    assert_equal id, markup[/data-helper="([^"]+)"/, 1]
    assert_equal id, markup[/<label id="([^"]+)"/, 1]
  end

  def test_uid_works_in_client_component_render
    source = <<~'RBX'
      class Counter
        def render
          <div id={:field} data-uid={uid(:field)}></div>
        end
      end
    RBX
    namespace = evaluate(RBX.new(source, "counter.client.rbx").compile(client: "counter").server_source)
    markup = namespace.const_get(:Counter).render.markup

    id = markup[/\bid="([^"]+)"/, 1]
    refute_equal "field", id
    assert_equal id, markup[/\bdata-uid="([^"]+)"/, 1]
  end

  def test_symbol_ids_in_mail_views_are_scoped_like_server_views
    source = <<~'RBX'
      module Message
        def self.render
          <p id={:field} for={:field}>{uid(:field)}</p>
        end
      end
    RBX
    namespace = evaluate(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    markup = namespace.const_get(:Message).render.markup

    id = markup[/<p id="([^"]+)"/, 1]
    refute_equal "field", id
    assert_equal id, markup[/for="([^"]+)"/, 1]
    assert_equal id, markup[/>([^<]+)</, 1]
  end

  def test_method_scopes_preserve_return_values_and_ensure_clauses
    namespace = evaluate(compile(<<~'RBX'))
      class Probe
        attr_reader :ensured

        def render
          <div id={:field} data-uid={uid(:field)}></div>
        ensure
          @ensured = true
        end

        def answer
          <span>ignored</span>
          return 42
        end
      end
    RBX
    probe = namespace.const_get(:Probe).new
    markup = probe.render.markup

    assert_equal markup[/\bid="([^"]+)"/, 1], markup[/\bdata-uid="([^"]+)"/, 1]
    assert probe.ensured
    assert_equal 42, probe.answer
  end

  def test_mail_render_defaults_and_endless_methods_keep_working
    source = <<~'RBX'
      module Message
        def self.render(name: "World")
          <p id={:field}>Hello {name} {uid(:field)}</p>
        end
      end
    RBX
    namespace = evaluate(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    message = namespace.const_get(:Message)
    markup = message.render.markup

    id = markup[/<p id="([^"]+)"/, 1]
    assert_includes markup, ">Hello World #{id}</p>"
    assert_includes message.render(name: "Ada").markup, ">Hello Ada "

    endless = evaluate(RBX.new(<<~'RBX', "mail.rbx").compile(mail: :template).server_source)
      module Quick
        def self.render = "plain"
      end
    RBX
    assert_equal "plain", endless.const_get(:Quick).render
  end

  def test_scope_helpers_expose_opaque_segments_paths_and_scope_wrappers
    token = HTML::Scope.segment(:method, "fixture.rbx:1", nil)
    assert_match(/\A[0-9a-f]{16}\z/, token)
    assert_equal token, HTML::Scope.segment(:method, "fixture.rbx:1", nil)
    refute_equal token, HTML::Scope.segment(:method, "fixture.rbx:2", nil)

    outer = nil
    path = nil
    HTML::Scope.with_root_scope("fixture.rbx:1") do
      path = HTML::Scope.current_path
      assert_match(/\A_[0-9a-f]{16}\z/, path)
      outer = HTML.uid(:field)
      HTML.with_scope_path(path) do
        assert_equal path, HTML::Scope.current_path
        assert_equal outer, HTML.uid(:field)
      end
      assert_equal outer, HTML.uid(:field)
    end
    assert_nil HTML::Scope.current_path

    assert_equal outer, HTML.with_root_scope("fixture.rbx:1") { HTML.uid(:field) }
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
    evaluate(compile(source)).view
  end
end
