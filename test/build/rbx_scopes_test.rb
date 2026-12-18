require_relative "rbx_scope_test_helper"

class RBXScopesTest < Minitest::Test
  include RBXScopeTestHelper

  def test_explicit_uid_id_attribute_matches_uid_and_literal_or_symbol_ids_stay_literal
    fragment = render(<<~'RBX')
      def self.view
        <div id={uid(:field)} data-uid={uid(:field)}></div>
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

    symbol = render(<<~'RBX')
      def self.view
        <div id={:field}></div>
      end
    RBX
    assert_equal '<div id="field"></div>', symbol.markup
  end
  def test_uid_accepts_strings_and_symbols_and_rejects_invalid_arguments
    fragment = render(<<~'RBX')
      def self.view
        <div id={uid(:name)} data-symbol={uid(:name)} data-string={uid("name")}></div>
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
  def test_uid_works_in_markupless_render_methods
    namespace = evaluate(compile(<<~'RBX'))
      module Plain
        def self.render
          uid(:field)
        end
      end
    RBX
    plain = namespace.const_get(:Plain).render
    assert_match(/\Arbx_/, plain)
    refute_equal "field", plain
    assert_equal plain, namespace.const_get(:Plain).render

    mail = evaluate(RBX.new(<<~'RBX', "mail.rbx").compile(mail: :template).server_source)
      module PlainMail
        def self.render
          uid(:field)
        end
      end
    RBX
    mail_id = mail.const_get(:PlainMail).render
    assert_match(/\Arbx_/, mail_id)
    refute_equal "field", mail_id
    assert_equal mail_id, mail.const_get(:PlainMail).render
  end
  def test_render_default_arguments_use_uid_in_server_and_mail_views
    namespace = evaluate(compile(<<~'RBX'))
      module ServerMessage
        def self.render(field: uid(:field))
          <p id={uid(:field)}>{field}</p>
        end
      end
    RBX
    server = namespace.const_get(:ServerMessage)
    markup = server.render.markup
    id = markup[/<p id="([^"]+)"/, 1]
    assert_equal id, markup[/<p[^>]*>([^<]+)</, 1]
    literal_markup = server.render(field: "literal").markup
    assert_equal id, literal_markup[/<p id="([^"]+)"/, 1]
    assert_includes literal_markup, ">literal</p>"

    mail = evaluate(RBX.new(<<~'RBX', "mail.rbx").compile(mail: :template).server_source)
      module MailMessage
        def self.render(field: uid(:field))
          <p id={uid(:field)}>{field}</p>
        end
      end
    RBX
    mail_markup = mail.const_get(:MailMessage).render.markup
    assert_equal mail_markup[/<p id="([^"]+)"/, 1], mail_markup[/<p[^>]*>([^<]+)</, 1]
  end
  def test_render_methods_with_unparenthesized_default_arguments_compile_and_render
    namespace = evaluate(compile(<<~'RBX'))
      module ServerDefaults
        def self.render title = "Hi"
          <p>{title}</p>
        end
      end

      module ServerFieldDefaults
        def self.render field = uid(:field)
          <p id={uid(:field)}>{field}</p>
        end
      end

      module ServerKeywordDefaults
        def self.render title: "Hi"
          <p>{title}</p>
        end
      end
    RBX

    assert_equal "<p>Hi</p>", namespace.const_get(:ServerDefaults).render.markup
    field = namespace.const_get(:ServerFieldDefaults).render.markup
    assert_equal field[/<p id="([^"]+)"/, 1], field[/<p[^>]*>([^<]+)</, 1]
    assert_equal "<p>Hi</p>", namespace.const_get(:ServerKeywordDefaults).render.markup

    mail = evaluate(RBX.new(<<~'RBX', "mail.rbx").compile(mail: :template).server_source)
      module MailDefaults
        def self.render title = "Hi"
          <p id={uid(:field)}>{title} {uid(:field)}</p>
        end
      end
    RBX
    mail_markup = mail.const_get(:MailDefaults).render.markup
    assert_equal mail_markup[/<p id="([^"]+)"/, 1], mail_markup[/<p[^>]*>Hi ([^<]+)</, 1]
  end
  def test_uid_works_in_helpers_local_components_and_mail_views
    source = <<~'RBX'
      module Message
        def self.helper
          uid(:field)
        end

        def self.label(text:)
          <label id={uid(:field)}>{text}</label>
        end

        def self.render
          <div id={uid(:field)} data-helper={helper}><.Label text="Mail" /></div>
        end
      end
    RBX
    namespace = evaluate(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    markup = namespace.const_get(:Message).render.markup

    id = markup[/<div id="([^"]+)"/, 1]
    refute_equal "field", id
    assert_equal id, markup[/data-helper="([^"]+)"/, 1]
    label_id = markup[/<label id="([^"]+)"/, 1]
    refute_equal "field", label_id
    refute_equal id, label_id
  end
  def test_method_scopes_preserve_return_values_and_ensure_clauses
    namespace = evaluate(compile(<<~'RBX'))
      class Probe
        attr_reader :ensured

        def render
          <div id={uid(:field)} data-uid={uid(:field)}></div>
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

  def test_explicit_uid_works_on_reference_attributes
    fragment = render(<<~'RBX')
      def self.view
        <form><label for={uid(:field)}>Field</label><input id={uid(:field)} aria-describedby={uid(:field)} /></form>
      end
    RBX

    id = fragment.markup[/<input id="([^"]+)"/, 1]
    refute_equal "field", id
    assert_includes fragment.markup, %(<label for="#{id}">Field</label>)
    assert_includes fragment.markup, %(aria-describedby="#{id}")
  end

  def test_render_defaults_and_body_share_one_scope_and_occurrence_counters
    source = <<~'RBX'
      module Child
        def self.render
          <span id={uid(:field)}></span>
        end
      end

      module Wrapper
        def self.helper
          <Child />
        end

        def self.render(a: helper, b: helper)
          <div>{a}{b}{helper}</div>
        end
      end
    RBX
    server = evaluate(compile(source))
    mail = evaluate(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    [server, mail].each do |namespace|
      ids = namespace.const_get(:Wrapper).render.markup.scan(/<span id="([^"]+)"><\/span>/).flatten
      assert_equal 3, ids.length
      assert_equal 3, ids.uniq.length
    end
  end

  def test_render_default_exception_restores_render_scope
    source = <<~'RBX'
      module Boom
        def self.fail_default
          raise "boom"
        end

        def self.render(a: "ok", b: fail_default)
          <p>{a}{b}</p>
        end
      end

      module View
        def self.render
          <p id={uid(:field)}></p>
        end
      end
    RBX
    server = evaluate(compile(source))
    mail = evaluate(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    [server, mail].each do |namespace|
      before = namespace.const_get(:View).render.markup
      error = assert_raises(RuntimeError) { namespace.const_get(:Boom).render }
      assert_equal "boom", error.message
      assert_equal before, namespace.const_get(:View).render.markup
    end
  end

  def test_lambda_defaults_do_not_use_or_leak_enclosing_render_scope
    namespace = evaluate(compile(<<~'RBX'))
      module Lazy
        def self.render
          ->(field = uid(:field)) { field }
        end

        def self.outside
          uid(:field)
        end
      end
    RBX
    lazy = namespace.const_get(:Lazy)
    callback = lazy.render

    error = assert_raises(RuntimeError) { callback.call }
    assert_includes error.message, "uid requires an active render scope"

    outside = assert_raises(RuntimeError) { lazy.outside }
    assert_includes outside.message, "uid requires an active render scope"
  end

  def test_rescued_block_default_exception_does_not_restore_render_scope_prematurely
    namespace = evaluate(compile(<<~'RBX'))
      module Recover
        def self.fail_default
          raise "boom"
        end

        def self.render
          begin
            loop do |value = fail_default|
              break value
            end
          rescue RuntimeError
          end
          <p id={uid(:field)}>{uid(:field)}</p>
        end
      end
    RBX
    markup = namespace.const_get(:Recover).render.markup
    id = markup[/<p id="([^"]+)"/, 1]
    refute_nil id
    assert_equal id, markup[/<p[^>]*>([^<]+)</, 1]
  end
end
