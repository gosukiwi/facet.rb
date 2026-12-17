require_relative "rbx_scope_test_helper"

class RBXScopesTest < Minitest::Test
  include RBXScopeTestHelper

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

  def test_uid_works_in_markupless_render_methods
    namespace = evaluate(compile(<<~'RBX'))
      module Plain
        def self.render
          uid(:field)
        end
      end
    RBX
    plain = HTML::Scope.resolve_ids(namespace.const_get(:Plain).render)
    refute_equal "field", plain
    assert_equal plain, HTML::Scope.resolve_ids(namespace.const_get(:Plain).render)

    mail = evaluate(RBX.new(<<~'RBX', "mail.rbx").compile(mail: :template).server_source)
      module PlainMail
        def self.render
          uid(:field)
        end
      end
    RBX
    mail_id = HTML::Scope.resolve_ids(mail.const_get(:PlainMail).render)
    refute_equal "field", mail_id
    assert_equal mail_id, HTML::Scope.resolve_ids(mail.const_get(:PlainMail).render)
  end

  def test_render_default_arguments_use_uid_in_server_and_mail_views
    namespace = evaluate(compile(<<~'RBX'))
      module ServerMessage
        def self.render(field: uid(:field))
          <p id={:field}>{field}</p>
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
          <p id={:field}>{field}</p>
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
          <p id={:field}>{field}</p>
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
          <p id={:field}>{title} {uid(:field)}</p>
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
    label_id = markup[/<label id="([^"]+)"/, 1]
    refute_equal "field", label_id
    refute_equal id, label_id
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

  def test_compiled_server_source_rewrites_bare_uid_calls_in_views_and_helpers
    source = <<~'RBX'
      def self.field_id
        uid(:field)
      end

      def self.view
        <div id={:field} data-helper={field_id}></div>
      end
    RBX
    compiled = compile(source)
    assert_includes compiled, "::HTML.uid(:field)"
    refute_match(/(?<!::HTML\.)\buid\(/, compiled)

    namespace = evaluate(compiled)
    markup = namespace.view.markup
    id = markup[/\bid="([^"]+)"/, 1]
    refute_equal "field", id
    assert_equal id, markup[/\bdata-helper="([^"]+)"/, 1]
  end

  def test_compiled_client_browser_source_rewrites_bare_uid_calls
    source = <<~'RBX'
      class Field
        def render
          <div id={:field} data-uid={uid(:field)}></div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      browser_output = File.join(directory, "field.browser.rb")
      compiled = RBX.new(source, "field.client.rbx")
                    .compile(client: "field", browser_output: browser_output)
      browser_source = File.read(browser_output)

      assert_includes compiled.server_source, "::HTML.uid(:field)"
      assert_includes browser_source, "::HTML.uid(:field)"
      refute_match(/(?<!::HTML\.)\buid\(/, compiled.server_source)
      refute_match(/(?<!::HTML\.)\buid\(/, browser_source)
    end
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
    refute_empty token
    assert_equal token, HTML::Scope.segment(:method, "fixture.rbx:1", nil)
    refute_equal token, HTML::Scope.segment(:method, "fixture.rbx:2", nil)
    refute_equal token, HTML::Scope.segment(:method, "fixture.rbx:1", "value")

    outer = nil
    path = nil
    resolved_path = nil
    resolved_outer = nil
    HTML::Scope.with_root_scope("fixture.rbx:1") do
      path = HTML::Scope.current_path
      assert_match(/\A__facet_scoped_path_v2_[a-z0-9.]*__[0-9a-f]{8}__\z/, path)
      resolved_path = HTML::Scope.resolve_ids(path)
      assert_equal "_#{token}", resolved_path
      outer = HTML.uid(:field)
      assert_match(/\A__facet_scoped_id_v2_[a-z0-9.]*__[0-9a-f]*__[0-9a-f]{8}__\z/, outer)
      assert_equal outer, HTML.uid("field")
      resolved_outer = HTML::Scope.resolve_ids(outer)
      HTML.with_scope_path(resolved_path) do
        assert_equal resolved_path, HTML::Scope.resolve_ids(HTML::Scope.current_path)
        assert_equal resolved_outer, HTML::Scope.resolve_ids(HTML.uid(:field))
      end
      assert_equal outer, HTML.uid(:field)
    end
    assert_nil HTML::Scope.current_path

    assert_equal resolved_outer, HTML::Scope.resolve_ids(HTML.with_root_scope("fixture.rbx:1") { HTML.uid(:field) })
    refute_equal resolved_outer, HTML::Scope.resolve_ids(HTML.with_root_scope("fixture.rbx:2") { HTML.uid(:field) })
  end

  def test_deferred_uid_and_path_placeholders_resolve_at_final_boundaries
    placeholder = nil
    path_placeholder = nil
    resolved_id = nil
    resolved_path = nil
    HTML.with_root_scope("deferred.rbx:1") do
      placeholder = HTML.uid(:field)
      assert_match(/\A__facet_scoped_id_v2_[a-z0-9.]*__[0-9a-f]*__[0-9a-f]{8}__\z/, placeholder)
      assert_equal placeholder, HTML.uid("field")
      path_placeholder = HTML::Scope.current_path
      assert_match(/\A__facet_scoped_path_v2_[a-z0-9.]*__[0-9a-f]{8}__\z/, path_placeholder)

      resolved_id = HTML::Scope.resolve_ids(placeholder)
      resolved_path = HTML::Scope.resolve_ids(path_placeholder)
      refute_includes resolved_id, "__facet_scoped_"
      refute_includes resolved_path, "__facet_scoped_"
      assert_match(/\Arbx_.+__[0-9a-f]+\z/, resolved_id)
      assert_match(/\A_[0-9a-f]{16}\z/, resolved_path)

      fragment = HTML.fragment(["<p id=\"#{placeholder}\" data-path=\"#{path_placeholder}\">#{placeholder}</p>"])
      markup = fragment.markup
      refute_includes markup, "__facet_scoped_"
      assert_equal 2, markup.scan(resolved_id).length, markup
      assert_includes markup, %(data-path="#{resolved_path}")

      assert_equal resolved_id, HTML.child(placeholder)
      assert_equal "&lt;b&gt;#{resolved_id}&lt;/b&gt;", HTML.child("<b>#{placeholder}</b>")
    end
    assert_nil HTML::Scope.current_path
  end

  def test_deferred_placeholders_resolve_in_client_props_tree_and_scope_serialization
    client = <<~'RBX'
      class Child
        def render
          <button id={:child} data-uid={uid(:child)}>Child</button>
        end
      end
    RBX
    wrapper = <<~'RBX'
      class Wrapper
        def render(children:)
          <section id={:wrapper} data-uid={uid(:wrapper)}>{children}</section>
        end
      end
    RBX
    page = <<~'RBX'
      def self.page
        <Wrapper><Child /></Wrapper>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(client, "child.client.rbx").compile(client: "child").server_source, "child.client.rbx", 1)
    namespace.module_eval(RBX.new(wrapper, "wrapper.client.rbx").compile(client: "wrapper").server_source, "wrapper.client.rbx", 1)
    namespace.module_eval(RBX.new(page, "page.rbx").compile.server_source, "page.rbx", 1)

    markup = namespace.page.markup
    refute_includes markup, "__facet_scoped_", markup
    scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
    refute_nil scope, markup
    refute_includes scope, "__facet_scoped_"
    assert_match(/\A_[0-9a-f]{16}/, scope)

    props = CGI.unescapeHTML(markup[/\bdata-ruby-props="([^"]+)"/, 1])
    refute_includes props, "__facet_scoped_"
    tree = CGI.unescapeHTML(markup[/\bdata-ruby-tree="([^"]+)"/, 1])
    refute_includes tree, "__facet_scoped_"
    _children, records = JSON.parse(tree)
    assert_equal 1, records.length
    inner_fragment, _template, inner_props, _inner_children, inner_scope = records[0]
    refute_nil inner_scope
    refute_includes inner_scope, "__facet_scoped_"
    assert_match(/\A_/, inner_scope)
    refute_includes inner_props, "__facet_scoped_"
    assert_includes inner_fragment, "data-ruby-component"
  end

  def test_deferred_descendant_ids_and_paths_resolve_from_self_contained_scope_snapshots
    value, scope_path = HTML.with_root_scope("snapshot.rbx:1") do
      HTML::Scope.with_invocation("snapshot.rbx:2", nil) do
        placeholder = HTML.uid(:field)
        path_placeholder = HTML::Scope.current_path
        HTML::Fragment.new(["<span id=\"#{placeholder}\" data-path=\"#{path_placeholder}\"></span>"])
      end
    end
    fragment = value
    assert_kind_of Array, scope_path
    refute_empty scope_path

    markup = fragment.markup
    refute_includes markup, "__facet_scoped_"
    id = markup[/<span id="([^"]+)"/, 1]
    assert_match(/\Arbx_[0-9a-z_]+__[0-9a-f]+\z/, id)
    assert_includes markup, %(data-path="_)
    assert_equal markup, fragment.markup
  end

  def test_scope_rewriting_and_legacy_helper_entry_points_are_removed
    refute HTML.const_defined?(:ScopeRewrite, false)
    %i[Rewriter PathRewriter ScopePrefixRewriter KeyedRebaser].each do |name|
      refute HTML::Scope.const_defined?(name, false), name.to_s
    end
    refute_respond_to HTML, :helper_invocation
    refute_respond_to HTML, :with_client_scope
    refute_respond_to HTML::Scope, :pending_invocation?
    refute_respond_to HTML::Scope, :with_client_scope
  end

  def test_multiple_render_defaults_share_one_scope_and_occurrence_counters
    namespace = evaluate(compile(<<~'RBX'))
      module Child
        def self.render
          <span id={:field}></span>
        end
      end

      module Wrapper
        def self.helper
          <Child />
        end

        def self.render(a: helper, b: helper)
          <div>{a}{b}</div>
        end
      end

      module FrameProbe
        def self.current_frame
          ::HTML::Scope.current
        end

        def self.render(a: current_frame, b: current_frame)
          [a, b, current_frame]
        end
      end
    RBX

    ids = namespace.const_get(:Wrapper).render.markup.scan(/<span id="([^"]+)"><\/span>/).flatten
    assert_equal 2, ids.length
    refute_equal ids[0], ids[1]

    frames = namespace.const_get(:FrameProbe).render
    assert_equal 3, frames.length
    assert_same frames[0], frames[1]
    assert_same frames[1], frames[2]
  end

  def test_mail_render_defaults_and_body_share_one_scope_and_occurrence_counters
    source = <<~'RBX'
      module Child
        def self.render
          <span id={:field}></span>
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

      module FrameProbe
        def self.current_frame
          ::HTML::Scope.current
        end

        def self.render(a: current_frame, b: current_frame)
          [a, b, current_frame]
        end
      end
    RBX
    server = evaluate(compile(source))
    mail = evaluate(RBX.new(source, "fixture.rbx").compile(mail: :template).server_source)
    [server, mail].each do |namespace|
      ids = namespace.const_get(:Wrapper).render.markup.scan(/<span id="([^"]+)"><\/span>/).flatten
      assert_equal 3, ids.length
      assert_equal 3, ids.uniq.length

      frames = namespace.const_get(:FrameProbe).render
      assert_equal 3, frames.length
      assert_same frames[0], frames[1]
      assert_same frames[1], frames[2]
    end
  end

  def test_render_default_and_body_share_one_scope_and_occurrence_counters
    namespace = evaluate(compile(<<~'RBX'))
      module Child
        def self.render
          <span id={:field}></span>
        end
      end

      module Wrapper
        def self.helper
          <Child />
        end

        def self.render(a: helper)
          <div>{a}{helper}</div>
        end
      end

      module FrameProbe
        def self.current_frame
          ::HTML::Scope.current
        end

        def self.render(a: current_frame)
          [a, current_frame]
        end
      end
    RBX

    ids = namespace.const_get(:Wrapper).render.markup.scan(/<span id="([^"]+)"><\/span>/).flatten
    assert_equal 2, ids.length
    refute_equal ids[0], ids[1]

    frames = namespace.const_get(:FrameProbe).render
    assert_equal 2, frames.length
    assert_same frames[0], frames[1]
  end

  def test_render_default_exception_restores_outer_render_scope
    namespace = evaluate(compile(<<~'RBX'))
      module Boom
        def self.fail_default
          raise "boom"
        end

        def self.render(a: "ok", b: fail_default)
          <p>{a}{b}</p>
        end
      end
    RBX
    HTML::Scope.with_root_scope("outer.rbx:1") do
      outer_frame = HTML::Scope.current
      error = assert_raises(RuntimeError) { namespace.const_get(:Boom).render }
      assert_equal "boom", error.message
      assert_same outer_frame, HTML::Scope.current
    end
    assert_nil HTML::Scope.current
  end

  def test_mail_render_default_exception_restores_outer_render_and_mail_scope
    mail = evaluate(RBX.new(<<~'RBX', "mail.rbx").compile(mail: :template).server_source)
      module Boom
        def self.ok_default
          "ok"
        end

        def self.fail_default
          raise "boom"
        end

        def self.render(a: ok_default, b: fail_default)
          <p>{a}{b}</p>
        end
      end
    RBX
    previous_mail = Fiber[:facet_mail_render]
    Fiber[:facet_mail_render] = false
    begin
      HTML::Scope.with_root_scope("outer.rbx:1") do
        outer_frame = HTML::Scope.current
        error = assert_raises(RuntimeError) { mail.const_get(:Boom).render }
        assert_equal "boom", error.message
        assert_same outer_frame, HTML::Scope.current
        assert_equal false, Fiber[:facet_mail_render]
      end
      assert_nil HTML::Scope.current
      assert_equal false, Fiber[:facet_mail_render]
    ensure
      Fiber[:facet_mail_render] = previous_mail
    end
  end
end
