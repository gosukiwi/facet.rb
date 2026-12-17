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

  def test_module_component_calls_at_distinct_sites_and_loop_sites_get_distinct_scopes
    fragment = render(<<~'RBX')
      module Field
        def self.render(text:)
          <div class="field"><label for={:input}>{text}</label><input id={:input} aria-describedby={:input} popovertarget={:input} /></div>
        end
      end

      def self.row(text)
        <Field text={text} />
      end

      def self.rows
        ["C", "D"].map { |text| row(text) }
      end

      def self.view
        <main><Field text="A" /><Field text="B" />{rows}</main>
      end
    RBX

    fields = fragment.markup.scan(
      /<div class="field"><label for="([^"]+)">([^<]+)<\/label><input id="([^"]+)" aria-describedby="([^"]+)" popovertarget="([^"]+)">/
    )
    assert_equal %w[A B C D], fields.map { |entry| entry[1] }
    ids = fields.map { |entry| entry[2] }
    assert_equal 4, ids.uniq.length, fragment.markup
    fields.each do |label_for, text, id, described_by, popover_target|
      assert_equal id, label_for, text
      assert_equal id, described_by, text
      assert_equal id, popover_target, text
    end
  end

  def test_local_component_calls_at_distinct_and_repeated_sites_get_distinct_scopes
    fragment = render(<<~'RBX')
      def self.badge(text:)
        <div class="badge"><span id={:field}>{text}</span><label for={:field} aria-controls={:field} popovertarget={:field}>x</label></div>
      end

      def self.row(text)
        <.Badge text={text} />
      end

      def self.view
        <main><.Badge text="A" /><.Badge text="B" />{["C", "D"].map { |text| row(text) }}</main>
      end
    RBX

    badges = fragment.markup.scan(
      /<div class="badge"><span id="([^"]+)">([^<]+)<\/span><label for="([^"]+)" aria-controls="([^"]+)" popovertarget="([^"]+)">x<\/label><\/div>/
    )
    assert_equal %w[A B C D], badges.map { |entry| entry[1] }
    ids = badges.map(&:first)
    assert_equal 4, ids.uniq.length, fragment.markup
    badges.each do |id, text, label_for, controls, popover_target|
      assert_equal id, label_for, text
      assert_equal id, controls, text
      assert_equal id, popover_target, text
    end
  end

  def test_repeated_child_component_calls_in_separate_parent_instances_get_distinct_ids
    fragment = render(<<~'RBX')
      module Child
        def self.render
          <span id={:field}></span>
        end
      end

      module Parent
        def self.render
          <section><Child /></section>
        end
      end

      def self.parent
        <Parent />
      end

      def self.view
        <main>{["A", "B"].map { |_| parent }}</main>
      end
    RBX

    ids = fragment.markup.scan(/<span id="([^"]+)"><\/span>/).flatten
    assert_equal 2, ids.length, fragment.markup
    refute_equal ids[0], ids[1]
  end

  def test_component_symbol_props_and_paired_children_keep_working_with_invocation_scopes
    fragment = render(<<~'RBX')
      module Card
        def self.render(id:, children:)
          <article id={id} data-prop={id.inspect} data-uid={uid(:field)}>{children}</article>
        end
      end

      module Wrapper
        def self.render(children:)
          <section>{children}</section>
        end
      end

      def self.view
        <main>
          <Card id={:field}><b>One</b></Card>
          <Card id={:field}><b>Two</b></Card>
          <Wrapper><Card id={:field}><i>Nested</i></Card></Wrapper>
          <Wrapper><Card id={:field}><i>Nested</i></Card></Wrapper>
        </main>
      end
    RBX

    cards = fragment.markup.scan(
      /<article id="([^"]+)" data-prop="([^"]+)" data-uid="([^"]+)">/
    )
    assert_equal 4, cards.length, fragment.markup
    cards.each do |id, prop, uid|
      assert_equal ":field", prop
      assert_equal uid, id
    end
    assert_equal 4, cards.map(&:first).uniq.length, fragment.markup
    assert_includes fragment.markup, "<b>One</b>"
    assert_includes fragment.markup, "<b>Two</b>"
    assert_equal 2, fragment.markup.scan("<i>Nested</i>").length
  end

  def test_reordering_keyed_component_invocations_preserves_ids_and_changing_key_changes_ids
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <li id={:row} data-uid={uid(:row)}>{label}<span id={:nested}></span></li>
        end
      end

      def self.row(item)
        <Item key={item[:id]} label={item[:label]} />
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    first = namespace.view([{ id: 1, label: "One" }, { id: 2, label: "Two" }]).markup
    reordered = namespace.view([{ id: 2, label: "Two" }, { id: 1, label: "One" }]).markup
    changed = namespace.view([{ id: 99, label: "One" }]).markup

    by_label = lambda do |markup|
      markup.scan(/<li(?: data-ruby-key="[^"]*")? id="([^"]+)" data-uid="([^"]+)">([^<]+)<span id="([^"]+)">/)
    end
    first_ids = by_label.call(first).to_h { |row_id, uid, label, nested| [label, [row_id, uid, nested]] }
    reordered_ids = by_label.call(reordered).to_h { |row_id, uid, label, nested| [label, [row_id, uid, nested]] }
    changed_ids = by_label.call(changed).to_h { |row_id, uid, label, nested| [label, [row_id, uid, nested]] }

    assert_equal first_ids, reordered_ids
    assert_equal first_ids["One"][0], first_ids["One"][1]
    refute_equal first_ids["One"], changed_ids["One"]
    refute_equal first_ids["One"][0], first_ids["Two"][0]
    refute_equal first_ids["One"][2], first_ids["Two"][2]
  end

  def test_separate_parent_component_instances_scope_keyed_and_unkeyed_children
    fragment = render(<<~'RBX')
      module Leaf
        def self.render(text:)
          <b id={:leaf}>{text}</b>
        end
      end

      module Panel
        def self.render
          <section><Leaf key="same" text="K" /><Leaf text="U" /></section>
        end
      end

      def self.panel
        <Panel />
      end

      def self.view
        <main>{["A", "B"].map { |_| panel }}</main>
      end
    RBX

    ids = fragment.markup.scan(/<b(?: data-ruby-key="[^"]*")? id="([^"]+)">(?:K|U)<\/b>/).flatten
    assert_equal 4, ids.length, fragment.markup
    assert_equal 4, ids.uniq.length, fragment.markup
    assert_equal 2, fragment.markup.scan(">K<").length
    assert_equal 2, fragment.markup.scan(">U<").length
  end

  def test_conditional_component_calls_at_another_site_do_not_shift_ids
    namespace = evaluate(compile(<<~'RBX'))
      module Stable
        def self.render
          <span id={:field}></span>
        end
      end

      module Extra
        def self.render
          <i id={:field}></i>
        end
      end

      def self.extra
        <Extra />
      end

      def self.view(flag)
        <main>{flag ? extra : ""}<Stable /></main>
      end
    RBX

    without_extra = namespace.view(false).markup
    with_extra = namespace.view(true).markup
    stable_without = without_extra[/<span id="([^"]+)">/, 1]
    stable_with = with_extra[/<span id="([^"]+)">/, 1]

    assert_equal stable_without, stable_with
    refute_nil with_extra[/<i id="([^"]+)">/, 1]
  end

  def test_keyed_sibling_calls_do_not_consume_unkeyed_occurrence_numbers
    namespace = evaluate(compile(<<~'RBX'))
      module Row
        def self.render(label:)
          <p id={:field}>{label}</p>
        end
      end

      def self.row(item)
        <Row key={item[:key]} label={item[:label]} />
      end

      def self.view(items)
        <main>{items.map { |item| row(item) }}</main>
      end
    RBX

    mixed = namespace.view([
      { key: "k1", label: "K1" },
      { key: nil, label: "U1" },
      { key: "k2", label: "K2" },
      { key: nil, label: "U2" }
    ]).markup
    plain = namespace.view([
      { key: nil, label: "U1" },
      { key: nil, label: "U2" }
    ]).markup

    extract = lambda do |markup|
      markup.scan(/<p(?: data-ruby-key="[^"]*")? id="([^"]+)">([^<]+)<\/p>/).to_h { |id, label| [label, id] }
    end
    mixed_ids = extract.call(mixed)
    plain_ids = extract.call(plain)

    assert_equal plain_ids["U1"], mixed_ids["U1"]
    assert_equal plain_ids["U2"], mixed_ids["U2"]
    refute_equal mixed_ids["U1"], mixed_ids["U2"]
    refute_equal mixed_ids["K1"], mixed_ids["K2"]
    refute_equal mixed_ids["K1"], mixed_ids["U1"]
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
