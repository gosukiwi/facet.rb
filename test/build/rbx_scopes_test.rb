require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../framework/rbx"
require_relative "../../framework/html"
require_relative "../../framework/build/views"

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

  def test_uid_works_in_markupless_render_methods
    namespace = evaluate(compile(<<~'RBX'))
      module Plain
        def self.render
          uid(:field)
        end
      end
    RBX
    plain = namespace.const_get(:Plain).render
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
    refute_equal "field", mail_id
    assert_equal mail_id, mail.const_get(:PlainMail).render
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
    HTML::Scope.with_root_scope("fixture.rbx:1") do
      path = HTML::Scope.current_path
      assert_equal "_#{token}", path
      outer = HTML.uid(:field)
      refute_equal "field", outer
      assert_equal outer, HTML.uid("field")
      HTML.with_scope_path(path) do
        assert_equal path, HTML::Scope.current_path
        assert_equal outer, HTML.uid(:field)
      end
      assert_equal outer, HTML.uid(:field)
    end
    assert_nil HTML::Scope.current_path

    assert_equal outer, HTML.with_root_scope("fixture.rbx:1") { HTML.uid(:field) }
    refute_equal outer, HTML.with_root_scope("fixture.rbx:2") { HTML.uid(:field) }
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

  def test_repeated_keyed_component_calls_same_key_under_unkeyed_html_parents_get_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <div class="item"><span id={:field}>{label}</span><label for={:field} aria-controls={:field}>x</label></div>
        end
      end

      def self.group(label)
        <section class="group"><Item key="same" label={label} /></section>
      end

      def self.view(labels)
        <main>{labels.map { |label| group(label) }}</main>
      end
    RBX

    markup = namespace.view(%w[A B]).markup
    rows = markup.scan(
      /<section class="group"><div(?: data-ruby-key="[^"]*")? class="item"><span id="([^"]+)">([^<]+)<\/span><label for="([^"]+)" aria-controls="([^"]+)">x<\/label><\/div><\/section>/
    )
    assert_equal %w[A B], rows.map { |row| row[1] }, markup
    assert_equal 2, rows.map(&:first).uniq.length, markup
    rows.each do |id, label, label_for, controls|
      assert_equal id, label_for, label
      assert_equal id, controls, label
    end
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

  def test_keyed_html_elements_scope_descendants_and_preserve_ids_across_reorders
    namespace = evaluate(compile(<<~'RBX'))
      def self.leaf(label)
        <span id={:leaf}>{label}</span>
      end

      def self.row(item)
        <li key={item[:id]}><span id={:row}>{item[:label]}</span>{leaf(item[:label])}</li>
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    first = namespace.view([{ id: 1, label: "One" }, { id: 2, label: "Two" }]).markup
    reordered = namespace.view([{ id: 2, label: "Two" }, { id: 1, label: "One" }]).markup
    changed = namespace.view([{ id: 99, label: "One" }]).markup

    extract = lambda do |markup|
      markup.scan(
        /<li(?: data-ruby-key="[^"]*")?><span id="([^"]+)">([^<]+)<\/span><span id="([^"]+)">([^<]+)<\/span><\/li>/
      ).to_h do |row_id, label, leaf_id, other|
        assert_equal label, other
        [label, [row_id, leaf_id]]
      end
    end
    first_ids = extract.call(first)
    reordered_ids = extract.call(reordered)
    changed_ids = extract.call(changed)

    assert_equal %w[One Two], first_ids.keys
    assert_equal first_ids, reordered_ids
    first_ids.each_value { |row_id, leaf_id| refute_equal row_id, leaf_id }
    refute_equal first_ids["One"][0], first_ids["Two"][0]
    refute_equal first_ids["One"][1], first_ids["Two"][1]
    refute_equal first_ids["One"], changed_ids["One"]
  end

  def test_duplicate_keyed_children_of_keyed_html_sections_keep_ids_stable_across_section_reorders
    namespace = evaluate(compile(<<~'RBX'))
      def self.view(items)
        items.map do |item|
          <section key={item[:id]} data-label={item[:label]}>
            <span key="dup" id={:child} data-uid={uid(:child)}>{item[:label]}-a</span>
            <span key="dup" id={:child} data-uid={uid(:child)}>{item[:label]}-b</span>
          </section>
        end
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).map(&:markup).join
      sections = markup.scan(/<section([^>]*)>(.*?)<\/section>/m).to_h do |attributes, body|
        label = attributes[/\bdata-label="([^"]+)"/, 1]
        spans = body.scan(/<span([^>]*)>([^<]+)<\/span>/).to_h do |span_attributes, text|
          id = span_attributes[/\bid="([^"]+)"/, 1]
          uid = span_attributes[/\bdata-uid="([^"]+)"/, 1]
          assert_equal id, uid, text
          refute_equal "child", id, text
          [text, id]
        end
        [label, spans]
      end
      [markup, sections]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    second_markup, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])

    assert_equal %w[One Two], first.keys
    assert_equal %w[Two One], reordered.keys
    assert_equal first, reordered

    first.each do |label, spans|
      assert_equal ["#{label}-a", "#{label}-b"], spans.keys
      refute_equal spans["#{label}-a"], spans["#{label}-b"], first_markup
    end
    all_ids = first.values.flat_map(&:values)
    assert_equal 4, all_ids.uniq.length, first_markup

    ordered_first = first_markup.scan(/<span[^>]*\bid="([^"]+)"/).flatten
    ordered_second = second_markup.scan(/<span[^>]*\bid="([^"]+)"/).flatten
    refute_equal ordered_first, ordered_second
    assert_equal first["Two"].values + first["One"].values, ordered_second
  end

  def test_repeated_keyed_html_elements_same_key_under_unkeyed_html_parents_get_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      def self.group(label)
        <div class="wrap"><section key="same" id={:panel} data-uid={uid(:panel)}><span id={:child}>{label}</span></section></div>
      end

      def self.view(labels)
        <main>{labels.map { |label| group(label) }}</main>
      end
    RBX

    markup = namespace.view(%w[A B]).markup
    rows = markup.scan(/<section([^>]*)><span id="([^"]+)">([^<]+)<\/span><\/section>/)
    assert_equal %w[A B], rows.map { |row| row[2] }, markup
    panel_ids = rows.map { |attributes,| attributes[/\bid="([^"]+)"/, 1] }
    panel_uids = rows.map { |attributes,| attributes[/\bdata-uid="([^"]+)"/, 1] }
    child_ids = rows.map { |row| row[1] }
    assert_equal 2, panel_ids.uniq.length, markup
    assert_equal panel_ids, panel_uids
    assert_equal 2, child_ids.uniq.length, markup
  end

  def test_keyed_html_inside_repeated_keyed_html_parents_stays_unique_and_stable_across_reorders
    namespace = evaluate(compile(<<~'RBX'))
      module Leaf
        def self.render(label:)
          <b id={:leaf}>{label}</b>
        end
      end

      def self.card(item)
        <section key={item[:id]} id={:panel}>
          <div><span key="same" id={:child}>{item[:label]}</span><Leaf key="leaf" label={item[:label]} /></div>
        </section>
      end

      def self.view(items)
        <main>{items.map { |item| card(item) }}</main>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(
        /<section([^>]*)><div><span([^>]*)>([^<]+)<\/span><b([^>]*)>([^<]+)<\/b><\/div><\/section>/
      ).to_h do |section_attrs, span_attrs, label, leaf_attrs, leaf_label|
        assert_equal label, leaf_label
        panel_id = section_attrs[/\bid="([^"]+)"/, 1]
        child_id = span_attrs[/\bid="([^"]+)"/, 1]
        leaf_id = leaf_attrs[/\bid="([^"]+)"/, 1]
        [label, [panel_id, child_id, leaf_id]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])

    assert_equal %w[One Two], first.keys
    assert_equal first, reordered
    assert_equal 6, first.values.flatten.uniq.length, first_markup
    [0, 1, 2].each do |index|
      assert_equal 2, first.values.map { |entry| entry[index] }.uniq.length, first_markup
    end
  end

  def test_unkeyed_html_loop_uses_enclosing_occurrence_numbers_for_repeated_component_calls
    namespace = evaluate(compile(<<~'RBX'))
      module Badge
        def self.render(text:)
          <span id={:field}>{text}</span>
        end
      end

      def self.view(values)
        values.map do |value|
          <div><Badge text={value} /></div>
        end
      end
    RBX

    markup = namespace.view(%w[A B]).map(&:markup).join
    rows = markup.scan(/<div><span id="([^"]+)">([^<]+)<\/span><\/div>/)
    assert_equal %w[A B], rows.map(&:last), markup
    refute_equal rows[0].first, rows[1].first, markup
  end

  def test_keyed_html_own_attributes_and_descendants_use_keyed_scope
    fragment = render(<<~'RBX')
      def self.view
        <div id={:spot} data-parent-uid={uid(:spot)}><span key="spot" id={:spot} data-span-uid={uid(:spot)}><b id={:spot} data-child-uid={uid(:spot)}></b></span></div>
      end
    RBX

    ids = fragment.markup.scan(/\bid="([^"]+)"/).flatten
    assert_equal 3, ids.length, fragment.markup
    parent = fragment.markup[/\bdata-parent-uid="([^"]+)"/, 1]
    span_uid = fragment.markup[/\bdata-span-uid="([^"]+)"/, 1]
    child_uid = fragment.markup[/\bdata-child-uid="([^"]+)"/, 1]
    assert_equal parent, ids[0]
    assert_equal span_uid, ids[1]
    assert_equal child_uid, ids[2]
    refute_equal ids[0], ids[1]
    assert_equal ids[1], ids[2]
  end

  def test_keyed_and_duplicate_keyed_html_siblings_get_distinct_own_ids
    namespace = evaluate(compile(<<~'RBX'))
      def self.row(item)
        <li key={item[:key]} id={:row} data-uid={uid(:row)}>{item[:label]}</li>
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<li([^>]*)>([^<]+)<\/li>/).to_h do |attributes, label|
        [label, [attributes[/\bid="([^"]+)"/, 1], attributes[/\bdata-uid="([^"]+)"/, 1], attributes]]
      end
      [markup, rows]
    end

    _, keyed = extract.call([{ key: "a", label: "A" }, { key: "b", label: "B" }])
    assert_equal %w[A B], keyed.keys
    refute_equal keyed["A"][0], keyed["B"][0]
    keyed.each_value do |id, uid, _attributes|
      refute_equal "row", id
      assert_equal id, uid
    end

    duplicate_markup, duplicate = extract.call([
      { key: "dup", label: "A" },
      { key: "dup", label: "B" },
      { key: "unique", label: "C" }
    ])
    assert_equal %w[A B C], duplicate.keys
    assert_equal 3, duplicate.values.map(&:first).uniq.length, duplicate_markup
    duplicate.each_value do |id, uid, _attributes|
      refute_equal "row", id
      assert_equal id, uid
    end
    refute_includes duplicate_markup, 'data-ruby-key="dup"'
    assert_includes duplicate_markup, 'data-ruby-key="unique"'
  end

  def test_keyed_client_component_root_passes_root_validation
    source = <<~'RBX'
      class KeyedRoot
        def render
          <div key="root" id={:field}><span id={:field}></span></div>
        end
      end
    RBX
    compiled = RBX.new(source, "keyed_root.client.rbx").compile(client: "keyed_root")
    namespace = Module.new
    namespace.module_eval(compiled.server_source, "keyed_root.client.rbx", 1)
    markup = namespace.const_get(:KeyedRoot).new.render.markup
    root = markup[/<div[^>]*>/]

    assert_includes root, 'data-ruby-component="keyed_root"'
    assert_includes root, 'data-ruby-key="root"'
    assert_includes root, 'data-ruby-events=""'
    refute_match(/(?<![-\w])key=/i, root)
  end

  def test_duplicate_keyed_components_get_distinct_scopes_and_change_when_duplicate_status_changes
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

    extract = lambda do |items|
      markup = namespace.view(items).markup
      ids = markup.scan(/<p(?: data-ruby-key="[^"]*")? id="([^"]+)">([^<]+)<\/p>/)
                 .to_h { |id, label| [label, id] }
      [markup, ids]
    end

    duplicate_markup, duplicate = extract.call([
      { key: "dup", label: "A" },
      { key: "dup", label: "B" },
      { key: "unique", label: "C" }
    ])
    assert_equal 3, duplicate.values.uniq.length, duplicate_markup
    refute_includes duplicate_markup, 'data-ruby-key="dup"'
    assert_includes duplicate_markup, 'data-ruby-key="unique"'

    unique_markup, unique = extract.call([
      { key: "dup", label: "A" },
      { key: "unique", label: "C" }
    ])
    assert_includes unique_markup, 'data-ruby-key="dup"'
    refute_equal duplicate["A"], unique["A"]

    _, newly_duplicate = extract.call([
      { key: "dup", label: "A" },
      { key: "unique", label: "C" },
      { key: "unique", label: "D" }
    ])
    assert_equal unique["A"], newly_duplicate["A"]
    refute_equal unique["C"], newly_duplicate["C"]
    refute_equal newly_duplicate["C"], newly_duplicate["D"]
  end

  def test_duplicate_keyed_component_resolution_does_not_shift_unkeyed_occurrences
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

    extract = lambda do |items|
      namespace.view(items).markup.scan(/<p(?: data-ruby-key="[^"]*")? id="([^"]+)">([^<]+)<\/p>/)
               .to_h { |id, label| [label, id] }
    end
    plain = extract.call([{ key: nil, label: "U1" }, { key: nil, label: "U2" }])
    mixed = extract.call([
      { key: "dup", label: "D1" },
      { key: nil, label: "U1" },
      { key: "dup", label: "D2" },
      { key: nil, label: "U2" }
    ])

    assert_equal plain["U1"], mixed["U1"]
    assert_equal plain["U2"], mixed["U2"]
    refute_equal mixed["U1"], mixed["U2"]
    refute_equal mixed["D1"], mixed["D2"]
    refute_equal mixed["D1"], mixed["U1"]
  end

  def test_duplicate_keyed_html_elements_get_distinct_descendant_scopes_and_fresh_duplicate_scopes
    namespace = evaluate(compile(<<~'RBX'))
      module Leaf
        def self.render(text:)
          <b id={:leaf}>{text}</b>
        end
      end

      def self.row(item)
        <div key={item[:key]} class="wrap"><Leaf text={item[:text]} /><span id={:inner}>{item[:text]}</span></div>
      end

      def self.view(items)
        <section>{items.map { |item| row(item) }}</section>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(
        /<div class="wrap"( data-ruby-key="[^"]*")?><b id="([^"]+)">([^<]+)<\/b><span id="([^"]+)">([^<]+)<\/span><\/div>/
      ).to_h do |_marker, leaf_id, text, inner_id, other|
        assert_equal text, other
        [text, [leaf_id, inner_id]]
      end
      [markup, rows]
    end

    duplicate_markup, duplicate = extract.call([
      { key: "dup", text: "A" },
      { key: "dup", text: "B" },
      { key: "unique", text: "C" }
    ])
    assert_equal %w[A B C], duplicate.keys
    refute_includes duplicate_markup, 'data-ruby-key="dup"'
    assert_includes duplicate_markup, 'data-ruby-key="unique"'
    duplicate.each_value { |leaf_id, inner_id| refute_equal leaf_id, inner_id }
    assert_equal 3, duplicate.values.map(&:first).uniq.length, duplicate_markup
    assert_equal 3, duplicate.values.map(&:last).uniq.length, duplicate_markup

    unique_markup, unique = extract.call([
      { key: "dup", text: "A" },
      { key: "unique", text: "C" }
    ])
    assert_includes unique_markup, 'data-ruby-key="dup"'
    refute_equal duplicate["A"], unique["A"]

    _, newly_duplicate = extract.call([
      { key: "dup", text: "A" },
      { key: "unique", text: "C" },
      { key: "unique", text: "D" }
    ])
    assert_equal unique["A"], newly_duplicate["A"]
    refute_equal unique["C"], newly_duplicate["C"]
    refute_equal newly_duplicate["C"], newly_duplicate["D"]
  end

  def test_duplicate_keyed_client_components_get_distinct_descendant_scopes
    client = <<~'RBX'
      class KeyedChild
        def render(text:)
          <button id={:field}>{text}</button>
        end
      end
    RBX
    page = <<~'RBX'
      def self.row(item)
        <KeyedChild key={item[:key]} text={item[:text]} />
      end

      def self.view(items)
        <section>{items.map { |item| row(item) }}</section>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "keyed_child.client.rbx").compile(client: "keyed_child").server_source,
                          "keyed_child.client.rbx", 1)
    namespace.module_eval(RBX.new(page, "fixture.rbx").compile.server_source, "fixture.rbx", 1)

    duplicate = namespace.view([
      { key: "dup", text: "A" },
      { key: "dup", text: "B" },
      { key: "unique", text: "C" }
    ]).markup
    buttons = duplicate.scan(/<button([^>]*)>([^<]+)<\/button>/).to_h do |attributes, text|
      [text, [attributes[/\bid="([^"]+)"/, 1], attributes]]
    end
    assert_equal %w[A B C], buttons.keys, duplicate
    assert_equal 3, buttons.values.map(&:first).uniq.length, duplicate
    refute_includes buttons["A"][1], 'data-ruby-key="dup"'
    refute_includes buttons["B"][1], 'data-ruby-key="dup"'
    assert_includes buttons["C"][1], 'data-ruby-key="unique"'

    unique = namespace.view([
      { key: "dup", text: "A" },
      { key: "unique", text: "C" }
    ]).markup
    unique_ids = unique.scan(/<button[^>]*\bid="([^"]+)"[^>]*>([^<]+)<\/button>/).to_h { |id, text| [text, id] }
    refute_equal buttons["A"][0], unique_ids["A"]
    assert_includes unique, 'data-ruby-key="dup"'
  end

  def test_direct_module_render_calls_in_loop_get_distinct_scoped_ids_and_matching_refs
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <li id={:row} data-uid={uid(:row)}>{label}<span id={:nested}></span></li>
        end
      end

      def self.view(labels)
        <ul>{labels.map { |label| Item.render(label: label) }}</ul>
      end
    RBX
    fragment = namespace.view(%w[A B])

    rows = fragment.markup.scan(
      /<li id="([^"]+)" data-uid="([^"]+)">([^<]+)<span id="([^"]+)"><\/span><\/li>/
    )
    assert_equal %w[A B], rows.map { |row| row[2] }, fragment.markup
    assert_equal 2, rows.map { |row| row[0] }.uniq.length, fragment.markup
    assert_equal 2, rows.map { |row| row[3] }.uniq.length, fragment.markup
    rows.each do |id, uid, label, nested|
      assert_equal id, uid, label
      refute_equal id, nested, label
    end
  end

  def test_direct_module_render_calls_at_distinct_sites_are_independent
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <span id={:field}>{label}</span>
        end
      end

      def self.view(flag)
        <main>{flag ? Item.render(label: "One") : ""}{Item.render(label: "Two")}</main>
      end
    RBX

    both = namespace.view(true).markup.scan(/<span id="([^"]+)">([^<]+)<\/span>/)
                         .to_h { |id, label| [label, id] }
    only = namespace.view(false).markup.scan(/<span id="([^"]+)">([^<]+)<\/span>/)
                          .to_h { |id, label| [label, id] }
    assert_equal %w[One Two], both.keys
    refute_equal both["One"], both["Two"]
    assert_equal both["Two"], only["Two"]
  end

  def test_direct_module_render_call_beside_parent_symbol_id_does_not_collide
    fragment = render(<<~'RBX')
      module Item
        def self.render
          <span id={:field}></span>
        end
      end

      def self.view
        <div id={:field}>{Item.render}</div>
      end
    RBX

    ids = fragment.markup.scan(/\bid="([^"]+)"/).flatten
    assert_equal 2, ids.length, fragment.markup
    refute_equal ids[0], ids[1], fragment.markup
  end

  def test_dynamic_receiver_render_calls_in_loop_get_distinct_scoped_ids
    namespace = evaluate(compile(<<~'RBX'))
      module Child
        def self.render(label:)
          <span id={:field} data-uid={uid(:field)}>{label}</span>
        end
      end

      def self.view(labels)
        kids = labels.map { |label| [Child, label] }
        <div id={:field} data-uid={uid(:field)}>{kids.map { |k, label| k.render(label: label) }}</div>
      end
    RBX

    markup = namespace.view(%w[A B]).markup
    parent_id = markup[/<div id="([^"]+)"/, 1]
    parent_uid = markup[/<div[^>]*data-uid="([^"]+)"/, 1]
    assert_equal parent_id, parent_uid, markup
    refute_equal "field", parent_id, markup

    rows = markup.scan(/<span id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span>/)
    assert_equal %w[A B], rows.map { |row| row[2] }, markup
    assert_equal 2, rows.map(&:first).uniq.length, markup
    rows.each do |id, uid, label|
      assert_equal id, uid, label
      refute_equal parent_id, id, label
    end
  end

  def test_dynamic_receiver_render_evaluates_receiver_once_in_caller_scope_before_arguments
    namespace = evaluate(compile(<<~'RBX'))
      module Child
        def self.render(id:)
          <input id={id} />
        end
      end

      def self.receiver(id)
        Probe.events << :receiver
        Probe.ids << id
        Child
      end

      def self.argument(id)
        Probe.events << :argument
        Probe.ids << id
        id
      end

      def self.view
        <div>
          <label for={uid(:field)}>Field</label>
          {receiver(uid(:field)).render(id: argument(uid(:field)))}
        </div>
      end
    RBX
    namespace.module_eval(<<~'RUBY', "plain_probe.rb", 1)
      module Probe
        def self.events
          @events ||= []
        end

        def self.ids
          @ids ||= []
        end
      end
    RUBY

    markup = namespace.view.markup
    field_id = markup[/<label for="([^"]+)"/, 1]
    assert_equal field_id, markup[/<input id="([^"]+)"/, 1]
    assert_equal %i[receiver argument], namespace.const_get(:Probe).events
    assert_equal [field_id, field_id], namespace.const_get(:Probe).ids
  end

  def test_plain_ruby_helper_render_calls_during_active_render_get_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      module Child
        def self.render(label:)
          <span id={:field} data-uid={uid(:field)}>{label}</span>
        end
      end

      def self.view
        <div id={:field} data-uid={uid(:field)}>{PlainHelper.render_two}</div>
      end
    RBX
    namespace.module_eval(<<~'RUBY', "plain_helper.rb", 1)
      module PlainHelper
        def self.render_two
          [Child.render(label: "A"), Child.render(label: "B")]
        end
      end
    RUBY

    markup = namespace.view.markup
    parent_id = markup[/<div id="([^"]+)"/, 1]
    parent_uid = markup[/<div[^>]*data-uid="([^"]+)"/, 1]
    assert_equal parent_id, parent_uid, markup
    refute_equal "field", parent_id, markup

    rows = markup.scan(/<span id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span>/)
    assert_equal %w[A B], rows.map { |row| row[2] }, markup
    assert_equal 2, rows.map(&:first).uniq.length, markup
    rows.each do |id, uid, label|
      assert_equal id, uid, label
      refute_equal parent_id, id, label
    end
  end

  def test_direct_module_render_calls_nest_under_parent_component_scope
    namespace = evaluate(compile(<<~'RBX'))
      module Leaf
        def self.render
          <span id={:leaf}></span>
        end
      end

      module Parent
        def self.render(label:)
          <section id={:panel} data-label={label}><span id={:own}></span>{Leaf.render}</section>
        end
      end

      def self.view
        <main>{["A", "B"].map { |label| Parent.render(label: label) }}</main>
      end
    RBX

    markup = namespace.view.markup
    assert_equal markup, namespace.view.markup
    sections = markup.scan(
      /<section id="([^"]+)" data-label="([^"]+)"><span id="([^"]+)"><\/span><span id="([^"]+)"><\/span><\/section>/
    )
    assert_equal %w[A B], sections.map { |section| section[1] }, markup
    assert_equal 2, sections.map { |section| section[0] }.uniq.length, markup
    assert_equal 2, sections.map { |section| section[3] }.uniq.length, markup
    sections.each do |panel_id, label, own_id, leaf_id|
      refute_equal panel_id, own_id, label
      refute_equal panel_id, leaf_id, label
      refute_equal own_id, leaf_id, label
    end
  end

  def test_implicit_keyword_shorthand_helper_calls_are_call_site_independent_and_repeat_unique
    namespace = evaluate(compile(<<~'RBX'))
      def self.card
        <span id={:field}></span>
      end

      def self.wrap(card:)
        <section id={:panel}>{card}</section>
      end

      def self.view(flag)
        a = flag ? wrap(card:) : ""
        b = wrap(card:)
        <main>{a}{b}</main>
      end

      def self.repeated
        <main>{[1, 2].map { wrap(card:) }}</main>
      end
    RBX

    extract = lambda do |markup|
      markup.scan(/<section id="([^"]+)"><span id="([^"]+)"><\/span><\/section>/)
    end
    only = extract.call(namespace.view(false).markup)
    both = extract.call(namespace.view(true).markup)

    assert_equal 1, only.length
    assert_equal 2, both.length
    assert_equal only[0], both[1]
    refute_equal both[0], both[1]

    repeated = extract.call(namespace.repeated.markup)
    assert_equal 2, repeated.length
    assert_equal 2, repeated.uniq.length
  end

  def test_implicit_keyword_shorthand_local_variable_passes_value_without_helper_call
    namespace = evaluate(compile(<<~'RBX'))
      def self.card
        <span id={:field}></span>
      end

      def self.wrap(card:)
        <section id={:panel}>{card}</section>
      end

      def self.view
        card = "local"
        <main>{wrap(card:)}</main>
      end
    RBX

    markup = namespace.view.markup
    assert_includes markup, ">local</section>"
    refute_includes markup, "<span"
  end

  def test_direct_local_helper_calls_in_loop_get_distinct_scoped_ids
    namespace = evaluate(compile(<<~'RBX'))
      def self.badge(text:)
        <span id={:field}>{text}</span>
      end

      def self.view(values)
        <main>{values.map { |value| badge(text: value) }}</main>
      end
    RBX

    markup = namespace.view(%w[A B]).markup
    rows = markup.scan(/<span id="([^"]+)">([^<]+)<\/span>/)
    assert_equal %w[A B], rows.map { |row| row[1] }, markup
    assert_equal 2, rows.map { |row| row[0] }.uniq.length, markup
  end

  def test_direct_self_local_helper_calls_at_distinct_sites_are_independent
    namespace = evaluate(compile(<<~'RBX'))
      def self.badge(text:)
        <span id={:field}>{text}</span>
      end

      def self.view(flag)
        <main>{flag ? self.badge(text: "A") : ""}{self.badge(text: "B")}</main>
      end
    RBX

    both = namespace.view(true).markup.scan(/<span id="([^"]+)">([^<]+)<\/span>/)
                         .to_h { |id, label| [label, id] }
    only = namespace.view(false).markup.scan(/<span id="([^"]+)">([^<]+)<\/span>/)
                          .to_h { |id, label| [label, id] }
    assert_equal %w[A B], both.keys
    refute_equal both["A"], both["B"]
    assert_equal both["B"], only["B"]
  end

  def test_local_component_tag_still_lowers_to_one_invocation_scope
    source = <<~'RBX'
      def self.badge(text:)
        <span id={:field}>{text}</span>
      end

      def self.view
        <main><.Badge text="A" /></main>
      end
    RBX
    compiled = compile(source)

    assert_equal 1, compiled.scan("HTML.component_invocation(").length, compiled
    markup = evaluate(compiled).view.markup
    assert_includes markup, '>A</span>'
  end

  def test_direct_calls_in_client_browser_source_get_invocation_wrappers
    source = <<~'RBX'
      module Badge
        def self.render(text:)
          <span id={:field}>{text}</span>
        end
      end

      class Counter
        def render
          <div id={:field}>{Badge.render(text: "Hi")}</div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      browser_output = File.join(directory, "counter.browser.rb")
      compiled = RBX.new(source, "counter.client.rbx")
                    .compile(client: "counter", browser_output: browser_output)
      browser_source = File.read(browser_output)
      pattern = /\(begin; __facet_call_arg_(\d+)_0 = "Hi"; __facet_invocation_\1 = HTML\.component_invocation\("counter\.client\.rbx:c\1", nil, "Badge", development: false\); begin; Badge\.render\(text: __facet_call_arg_\1_0\); ensure; HTML\.finish_component_invocation\(__facet_invocation_\1\); end; end\)/

      assert_match pattern, compiled.server_source
      assert_match pattern, browser_source
    end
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

  def test_direct_module_render_defaults_get_distinct_scoped_ids
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <span id={:field}>{label}</span>
        end
      end

      module Wrapper
        def self.render(a: Item.render(label: "A"), b: Item.render(label: "B"))
          <div>{a}{b}</div>
        end
      end
    RBX

    rows = namespace.const_get(:Wrapper).render.markup.scan(/<span id="([^"]+)">([^<]+)<\/span>/)
    assert_equal %w[A B], rows.map { |row| row[1] }
    refute_equal rows[0][0], rows[1][0]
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

  def test_scope_rewrite_replaces_and_removes_segment_tokens_without_mutating_original
    old_segment = "old-segment-token"
    new_segment = "new-segment-token"
    fragment = HTML::Fragment.new(["<p id=\"rbx_#{old_segment}__x\"></p>"])
    keyed = HTML::Keyed.new(fragment, "k", :element, false, scope_segment: old_segment)

    rewritten = HTML::ScopeRewrite.rewrite(keyed, old_segment, new_segment)
    refute_same keyed, rewritten
    assert_includes keyed.value.parts.join, "rbx_#{old_segment}__x"
    assert_equal old_segment, keyed.scope_segment
    assert_includes rewritten.value.parts.join, "rbx_#{new_segment}__x"
    assert_equal new_segment, rewritten.scope_segment
    assert_same keyed, HTML::ScopeRewrite.rewrite(keyed, "absent-segment", new_segment)

    removed = HTML::ScopeRewrite.rewrite(["rbx_#{new_segment}__x", ["rbx_#{new_segment}__y"]], new_segment, nil)
    assert_equal ["rbx__x", ["rbx__y"]], removed
  end

  def test_duplicate_keyed_component_calls_in_separate_unkeyed_parents_in_one_frame_get_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <div class="item"><span id={:field} data-uid={uid(:field)}>{label}</span><label for={:field} aria-controls={:field}>x</label></div>
        end
      end

      def self.view(groups)
        groups.map do |group|
          <section><Item key="dup" label={group[0]} /><Item key="dup" label={group[1]} /></section>
        end
      end
    RBX

    markup = namespace.view([%w[A B], %w[C D]]).map(&:markup).join
    assert_equal 2, markup.scan(/<section>/).length, markup
    rows = markup.scan(
      /<div(?: data-ruby-key="[^"]*")? class="item"><span id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span><label for="([^"]+)" aria-controls="([^"]+)">x<\/label><\/div>/
    )
    assert_equal %w[A B C D], rows.map { |row| row[2] }, markup
    assert_equal 4, rows.map(&:first).uniq.length, markup
    rows.each do |id, uid, label, label_for, controls|
      assert_equal id, uid, label
      assert_equal id, label_for, label
      assert_equal id, controls, label
    end
  end

  def test_duplicate_keyed_html_calls_in_separate_unkeyed_parents_in_one_frame_get_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      def self.view(groups)
        groups.map do |group|
          <section>
            <div key="dup" class="wrap"><span id={:inner} data-uid={uid(:inner)}>{group[0]}</span></div>
            <div key="dup" class="wrap"><span id={:inner} data-uid={uid(:inner)}>{group[1]}</span></div>
          </section>
        end
      end
    RBX

    markup = namespace.view([%w[A B], %w[C D]]).map(&:markup).join
    assert_equal 2, markup.scan(/<section>/).length, markup
    rows = markup.scan(
      /<div(?: data-ruby-key="[^"]*")? class="wrap"><span id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span><\/div>/
    )
    assert_equal %w[A B C D], rows.map { |row| row[2] }, markup
    assert_equal 4, rows.map(&:first).uniq.length, markup
    rows.each do |id, uid, label|
      assert_equal id, uid, label
    end
  end

  def test_duplicate_scopes_change_when_keys_toggle_between_duplicate_and_unique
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

    extract = lambda do |items|
      namespace.view(items).markup.scan(/<p(?: data-ruby-key="[^"]*")? id="([^"]+)">([^<]+)<\/p>/)
               .to_h { |id, label| [label, id] }
    end
    duplicate = extract.call([{ key: "dup", label: "A" }, { key: "dup", label: "B" }])
    unique = extract.call([{ key: "dup", label: "A" }, { key: "other", label: "C" }])
    duplicate_again = extract.call([{ key: "dup", label: "A" }, { key: "dup", label: "B" }])

    assert_equal duplicate, duplicate_again
    refute_equal duplicate["A"], unique["A"]
  end

  def test_duplicate_keyed_component_siblings_from_different_helper_branches_use_positional_scopes
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <p id={:field} data-uid={uid(:field)}>{label}</p>
        end
      end

      def self.first_item(label)
        <Item key="dup" label={label} />
      end

      def self.second_item(label)
        <Item key="dup" label={label} />
      end

      def self.view(swap)
        entries = if swap
          [second_item("One"), first_item("Two")]
        else
          [first_item("One"), second_item("Two")]
        end
        <main>{entries}</main>
      end
    RBX

    extract = lambda do |swap|
      namespace.view(swap).markup.scan(
        /<p(?: data-ruby-key="[^"]*")? id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/p>/
      ).to_h { |id, uid, label| [label, [id, uid]] }
    end
    normal = extract.call(false)
    swapped = extract.call(true)

    assert_equal %w[One Two], normal.keys
    normal.each_value do |id, uid|
      refute_equal "field", id
      assert_equal id, uid
    end
    refute_equal normal["One"][0], normal["Two"][0]
    assert_equal normal, swapped
  end

  def test_duplicate_keyed_html_siblings_from_different_helper_branches_use_positional_scopes
    namespace = evaluate(compile(<<~'RBX'))
      def self.first_row(text)
        <li key="same" id={:row} data-uid={uid(:row)}>{text}<span id={:nested}></span></li>
      end

      def self.second_row(text)
        <li key="same" id={:row} data-uid={uid(:row)}>{text}<span id={:nested}></span></li>
      end

      def self.view(swap)
        entries = if swap
          [second_row("One"), first_row("Two")]
        else
          [first_row("One"), second_row("Two")]
        end
        <main>{entries}</main>
      end
    RBX

    extract = lambda do |swap|
      namespace.view(swap).markup.scan(
        /<li(?: data-ruby-key="[^"]*")? id="([^"]+)" data-uid="([^"]+)">([^<]+)<span id="([^"]+)"><\/span><\/li>/
      ).to_h { |id, uid, text, nested| [text, [id, uid, nested]] }
    end
    normal = extract.call(false)
    swapped = extract.call(true)

    assert_equal %w[One Two], normal.keys
    normal.each_value do |id, uid, nested|
      refute_equal "row", id
      assert_equal id, uid
      refute_equal id, nested
    end
    refute_equal normal["One"][0], normal["Two"][0]
    refute_equal normal["One"][2], normal["Two"][2]
    assert_equal normal, swapped
  end

  def test_direct_helper_ending_in_keyed_html_with_nil_runtime_key_gets_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      def self.row(item)
        <li key={item[:key]} id={:row} data-uid={uid(:row)}>{item[:label]}</li>
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    markup = namespace.view([{ key: nil, label: "A" }, { key: nil, label: "B" }]).markup
    rows = markup.scan(/<li([^>]*)>([^<]+)<\/li>/).to_h do |attributes, label|
      [label, [attributes[/\bid="([^"]+)"/, 1], attributes[/\bdata-uid="([^"]+)"/, 1]]]
    end
    assert_equal %w[A B], rows.keys, markup
    refute_equal rows["A"][0], rows["B"][0], markup
    rows.each_value do |id, uid|
      refute_equal "row", id
      assert_equal id, uid
    end
  end

  def test_conditional_helper_returning_keyed_component_preserves_ids_and_scopes_unkeyed_branch
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <li id={:row} data-uid={uid(:row)}>{label}<span id={:nested}></span></li>
        end
      end

      def self.row(item)
        if item[:keyed]
          <Item key={item[:id]} label={item[:label]} />
        else
          <span id={:plain}>{item[:label]}</span>
        end
      end

      def self.view(items)
        <main>{items.map { |item| row(item) }}</main>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(
        /<li(?: data-ruby-key="[^"]*")? id="([^"]+)" data-uid="([^"]+)">([^<]+)<span id="([^"]+)">/
      ).to_h { |row_id, uid, label, nested| [label, [row_id, uid, nested]] }
      [markup, rows]
    end
    _, first = extract.call([{ keyed: true, id: 1, label: "One" }, { keyed: true, id: 2, label: "Two" }])
    _, reordered = extract.call([{ keyed: true, id: 2, label: "Two" }, { keyed: true, id: 1, label: "One" }])
    assert_equal first, reordered

    plain_markup = namespace.view([{ keyed: false, label: "X" }, { keyed: false, label: "Y" }]).markup
    plain_ids = plain_markup.scan(/<span id="([^"]+)">([^<]+)<\/span>/).to_h { |id, label| [label, id] }
    assert_equal %w[X Y], plain_ids.keys, plain_markup
    refute_equal plain_ids["X"], plain_ids["Y"], plain_markup
  end

  def test_case_helper_returning_keyed_html_preserves_ids_and_scopes_unkeyed_branch
    namespace = evaluate(compile(<<~'RBX'))
      def self.row(item)
        case item[:kind]
        when :keyed
          <li key={item[:id]} id={:row} data-uid={uid(:row)}>{item[:label]}<span id={:nested}></span></li>
        else
          <li id={:plain}>{item[:label]}</li>
        end
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(
        /<li(?: data-ruby-key="[^"]*")? id="([^"]+)" data-uid="([^"]+)">([^<]+)<span id="([^"]+)">/
      ).to_h { |row_id, uid, label, nested| [label, [row_id, uid, nested]] }
      [markup, rows]
    end
    _, first = extract.call([{ kind: :keyed, id: 1, label: "One" }, { kind: :keyed, id: 2, label: "Two" }])
    _, reordered = extract.call([{ kind: :keyed, id: 2, label: "Two" }, { kind: :keyed, id: 1, label: "One" }])
    assert_equal first, reordered
    first.each_value do |id, uid, nested|
      assert_equal id, uid
      refute_equal id, nested
    end

    plain_markup = namespace.view([{ kind: :plain, label: "X" }, { kind: :plain, label: "Y" }]).markup
    plain_ids = plain_markup.scan(/<li id="([^"]+)">([^<]+)<\/li>/).to_h { |id, label| [label, id] }
    assert_equal %w[X Y], plain_ids.keys, plain_markup
    refute_equal plain_ids["X"], plain_ids["Y"], plain_markup
  end

  def test_direct_self_render_calls_in_loop_get_distinct_scoped_ids
    namespace = evaluate(compile(<<~'RBX'))
      module Row
        def self.render(label:)
          <span id={:field} data-uid={uid(:field)}>{label}</span>
        end

        def self.view(labels)
          <main>{labels.map { |label| self.render(label: label) }}</main>
        end
      end
    RBX

    markup = namespace.const_get(:Row).view(%w[A B]).markup
    rows = markup.scan(/<span id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span>/)
    assert_equal %w[A B], rows.map { |row| row[2] }, markup
    assert_equal 2, rows.map(&:first).uniq.length, markup
    rows.each do |id, uid, label|
      assert_equal id, uid, label
    end
  end

  def test_direct_receiverless_render_calls_in_loop_get_distinct_scoped_ids
    namespace = evaluate(compile(<<~'RBX'))
      module Row
        def self.render(label:)
          <span id={:field} data-uid={uid(:field)}>{label}</span>
        end

        def self.view(labels)
          <main>{labels.map { |label| render(label: label) }}</main>
        end
      end
    RBX

    markup = namespace.const_get(:Row).view(%w[A B]).markup
    rows = markup.scan(/<span id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span>/)
    assert_equal %w[A B], rows.map { |row| row[2] }, markup
    assert_equal 2, rows.map(&:first).uniq.length, markup
    rows.each do |id, uid, label|
      assert_equal id, uid, label
    end
  end

  def test_component_tag_prop_expressions_evaluate_in_caller_scope
    fragment = render(<<~'RBX')
      module Field
        def self.render(id:)
          <input id={id} />
        end
      end

      def self.view
        <div><label for={uid(:field)}>Field</label><Field id={uid(:field)} /></div>
      end
    RBX

    label_for = fragment.markup[/<label for="([^"]+)"/, 1]
    input_id = fragment.markup[/<input id="([^"]+)"/, 1]
    assert_equal label_for, input_id
  end

  def test_local_component_tag_prop_expressions_evaluate_in_caller_scope
    fragment = render(<<~'RBX')
      def self.field(id:)
        <input id={id} />
      end

      def self.view
        <div><label for={uid(:field)}>Field</label><.Field id={uid(:field)} /></div>
      end
    RBX

    label_for = fragment.markup[/<label for="([^"]+)"/, 1]
    input_id = fragment.markup[/<input id="([^"]+)"/, 1]
    assert_equal label_for, input_id
  end

  def test_direct_helper_calls_evaluate_arguments_in_caller_scope
    fragment = render(<<~'RBX')
      def self.field(id:)
        <input id={id} />
      end

      def self.view
        <div><label for={uid(:field)}>Field</label>{field(id: uid(:field))}</div>
      end
    RBX

    label_for = fragment.markup[/<label for="([^"]+)"/, 1]
    input_id = fragment.markup[/<input id="([^"]+)"/, 1]
    assert_equal label_for, input_id

    positional = render(<<~'RBX')
      module Field
        def self.render(id)
          <input id={id} />
        end
      end

      def self.view
        <div><label for={uid(:field)}>Field</label>{Field.render(uid(:field))}</div>
      end
    RBX

    assert_equal positional.markup[/<label for="([^"]+)"/, 1],
                 positional.markup[/<input id="([^"]+)"/, 1]
  end

  def test_direct_module_render_calls_evaluate_arguments_in_caller_scope
    fragment = render(<<~'RBX')
      module Field
        def self.render(id:)
          <input id={id} />
        end
      end

      def self.view
        <div><label for={uid(:field)}>Field</label>{Field.render(id: uid(:field))}</div>
      end
    RBX

    label_for = fragment.markup[/<label for="([^"]+)"/, 1]
    input_id = fragment.markup[/<input id="([^"]+)"/, 1]
    assert_equal label_for, input_id
  end

  def test_paired_children_expressions_evaluate_in_caller_scope
    fragment = render(<<~'RBX')
      module Wrapper
        def self.render(children:)
          <section>{children}</section>
        end
      end

      def self.local_wrapper(children:)
        <aside>{children}</aside>
      end

      def self.view
        <div>
          <label for={uid(:field)}>Field</label>
          <Wrapper><input id={uid(:field)} /></Wrapper>
          <.LocalWrapper><input id={uid(:field)} /></.LocalWrapper>
        </div>
      end
    RBX

    label_for = fragment.markup[/<label for="([^"]+)"/, 1]
    ids = fragment.markup.scan(/<input id="([^"]+)"/).flatten
    assert_equal 2, ids.length, fragment.markup
    assert_equal [label_for, label_for], ids
  end

  def test_caller_prop_uses_caller_scope_while_component_own_uid_uses_child_scope
    fragment = render(<<~'RBX')
      module Field
        def self.render(caller_id:, own:)
          <div><input id={caller_id} /><input id={own} /></div>
        end
      end

      def self.view
        <div>
          <label for={uid(:field)}>Field</label>
          <Field caller_id={uid(:field)} own={:field} />
        </div>
      end
    RBX

    label_for = fragment.markup[/<label for="([^"]+)"/, 1]
    ids = fragment.markup.scan(/<input id="([^"]+)"/).flatten
    assert_equal 2, ids.length, fragment.markup
    assert_equal label_for, ids[0]
    refute_equal label_for, ids[1]
  end

  def test_keyed_helper_root_caller_children_follow_key_scope_and_stay_stable_across_reorder
    namespace = evaluate(compile(<<~'RBX'))
      module Outer
        def self.render(children:)
          <div id={:outer} data-uid={uid(:outer)}>{children}</div>
        end
      end

      def self.row(item)
        <Outer key={item[:id]}>
          <b id={:child} data-uid={uid(:child)}>{item[:label]}</b>
        </Outer>
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<div([^>]*)><b([^>]*)>([^<]+)<\/b><\/div>/).to_h do |div_attrs, child_attrs, label|
        [label, [
          div_attrs[/\bid="([^"]+)"/, 1],
          div_attrs[/\bdata-uid="([^"]+)"/, 1],
          child_attrs[/\bid="([^"]+)"/, 1],
          child_attrs[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    first.each do |label, (root_id, root_uid, child_id, child_uid)|
      assert_equal root_id, root_uid, label
      assert_equal child_id, child_uid, label
      refute_equal root_id, child_id, label
      refute_equal "child", child_id, label
    end
    assert_equal 4, first.values.flatten.uniq.length, first_markup
    assert_equal 2, first.values.map { |entry| entry[2] }.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][2], changed["One"][2]
  end

  def test_repeated_same_key_keyed_helper_roots_under_separate_unkeyed_parents_get_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      module Outer
        def self.render(children:)
          <div id={:outer} data-uid={uid(:outer)}>{children}</div>
        end
      end

      def self.row(label)
        <Outer key="same">
          <b id={:child} data-uid={uid(:child)}>{label}</b>
        </Outer>
      end

      def self.view
        <main><section><div>{row("A")}</div></section><section><div>{row("B")}</div></section></main>
      end
    RBX

    markup = namespace.view.markup
    rows = markup.scan(/<div([^>]*)><b([^>]*)>([^<]+)<\/b><\/div>/).to_h do |div_attrs, child_attrs, label|
      [label, [
        div_attrs[/\bid="([^"]+)"/, 1],
        div_attrs[/\bdata-uid="([^"]+)"/, 1],
        child_attrs[/\bid="([^"]+)"/, 1],
        child_attrs[/\bdata-uid="([^"]+)"/, 1]
      ]]
    end

    assert_equal %w[A B], rows.keys, markup
    rows.each_value do |root_id, root_uid, child_id, child_uid|
      assert_equal root_id, root_uid
      assert_equal child_id, child_uid
      refute_equal root_id, child_id
    end
    assert_equal 2, rows.values.map(&:first).uniq.length, markup
    assert_equal 2, rows.values.map { |entry| entry[2] }.uniq.length, markup
  end

  def test_keyed_helper_root_caller_prop_uids_follow_key_scope
    namespace = evaluate(compile(<<~'RBX'))
      module Outer
        def self.render(caller_id:)
          <div id={:outer} data-caller={caller_id}></div>
        end
      end

      def self.row(item)
        <Outer key={item[:id]} caller_id={uid(:x)} />
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<div([^>]*)>/).to_h do |(attributes)|
        id = attributes[/\bid="([^"]+)"/, 1]
        [attributes[/\bdata-ruby-key="([^"]+)"/, 1], [id, attributes[/\bdata-caller="([^"]+)"/, 1]]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal first, reordered
    assert_equal 2, first.values.map(&:last).uniq.length, first_markup
    first.each_value do |root_id, caller_id|
      refute_equal "x", caller_id
      refute_equal root_id, caller_id
    end
    refute_equal first["1"][1], changed["99"][1]
    refute_equal first["1"][0], changed["99"][0]
  end

  def test_keyed_helper_root_client_child_mount_scope_and_ids_follow_key_scope
    client = <<~'RBX'
      class Badge
        def render(label:)
          <span id={:badge} data-uid={uid(:badge)}>{label}</span>
        end
      end
    RBX
    page = <<~'RBX'
      module Outer
        def self.render(children:)
          <div id={:outer}>{children}</div>
        end
      end

      def self.row(item)
        <Outer key={item[:id]}>
          <Badge label={item[:label]} />
        </Outer>
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "badge.client.rbx").compile(client: "badge").server_source,
                          "badge.client.rbx", 1)
    namespace.module_eval(compile(page), "fixture.rbx", 1)

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<div[^>]*>(.*?)<\/div>/m).to_h do |(body)|
        label = body[/>([^<]+)<\/span>/, 1]
        [label, [
          body[/\bdata-ruby-scope="([^"]+)"/, 1],
          body[/<span[^>]*\bid="([^"]+)"/, 1],
          body[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    first.each do |label, (scope, id, uid)|
      refute_nil scope, label
      refute_equal "badge", id, label
      assert_equal id, uid, label
    end
    assert_equal 2, first.values.map(&:first).uniq.length, first_markup
    assert_equal 2, first.values.map { |entry| entry[1] }.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
  end

  def test_direct_invocation_forwarding_arguments_compile_and_preserve_scope
    compiled = compile(<<~'RBX')
      module Item
        def self.render(label:)
          <span id={:field} data-uid={uid(:field)}>{label}</span>
        end
      end

      module Forwarding
        def self.show(...)
          <main>{Item.render(...)}</main>
        end
      end
    RBX

    RubyVM::InstructionSequence.compile(compiled)
    assert_includes compiled, "Item.render(...)"
    assert_includes compiled, "HTML.component_invocation"

    namespace = evaluate(compiled)
    markup = namespace.const_get(:Forwarding).show(label: "Forwarded").markup
    assert_includes markup, ">Forwarded</span>"
    assert_equal markup[/\bid="([^"]+)"/, 1], markup[/\bdata-uid="([^"]+)"/, 1]
    refute_equal "field", markup[/\bid="([^"]+)"/, 1]
  end

  def test_direct_invocation_anonymous_block_forwarding_compiles_and_renders
    compiled = compile(<<~'RBX')
      module Item
        def self.render(label:)
          <span id={:field} data-uid={uid(:field)}>{label}</span>
        end
      end

      module Caller
        def self.show(&)
          <main>{Item.render(label: "Block", &)}</main>
        end

        def self.local_helper(label:)
          <b id={:local}>{label}</b>
        end

        def self.local(&)
          <section>{local_helper(label: "Local", &)}</section>
        end
      end
    RBX

    RubyVM::InstructionSequence.compile(compiled)
    assert_match(/Item\.render\(label: __facet_call_arg_\d+_\d+, &\)/, compiled)
    assert_match(/local_helper\(label: __facet_call_arg_\d+_\d+, &\)/, compiled)

    namespace = evaluate(compiled)
    caller_constant = namespace.const_get(:Caller)
    item_markup = caller_constant.show { nil }.markup
    assert_includes item_markup, ">Block</span>"
    assert_equal item_markup[/\bid="([^"]+)"/, 1], item_markup[/\bdata-uid="([^"]+)"/, 1]
    local_markup = caller_constant.local { nil }.markup
    assert_includes local_markup, ">Local</b>"
    refute_equal "local", local_markup[/\bid="([^"]+)"/, 1]
  end

  def test_keyed_component_render_root_returned_from_helper_gets_distinct_scopes_across_parents_and_reorders
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(key:, label:)
          <div key={key} id={:root} data-uid={uid(:root)}>
            <span id={:child} data-uid={uid(:child)}>{label}</span>
          </div>
        end
      end

      def self.card(item)
        if item[:plain]
          <p id={:plain}>{item[:label]}</p>
        else
          Card.render(key: item[:id], label: item[:label])
        end
      end

      def self.view(items)
        items.map do |item|
          <section>{card(item)}</section>
        end
      end
    RBX

    repeat_items = [{ id: "same", label: "A" }, { id: "same", label: "B" }]
    repeated_markup = namespace.view(repeat_items).map(&:markup).join
    repeated_rows = repeated_markup.scan(
      /<section><div([^>]*)><span([^>]*)>([^<]+)<\/span><\/div><\/section>/
    ).to_h do |div_attrs, span_attrs, label|
      [label, [
        div_attrs[/\bid="([^"]+)"/, 1],
        div_attrs[/\bdata-uid="([^"]+)"/, 1],
        span_attrs[/\bid="([^"]+)"/, 1],
        span_attrs[/\bdata-uid="([^"]+)"/, 1]
      ]]
    end
    assert_equal %w[A B], repeated_rows.keys, repeated_markup
    repeated_rows.each_value do |root_id, root_uid, child_id, child_uid|
      refute_equal "root", root_id
      refute_equal "child", child_id
      assert_equal root_id, root_uid
      assert_equal child_id, child_uid
    end
    assert_equal 2, repeated_rows.values.map(&:first).uniq.length, repeated_markup
    assert_equal 2, repeated_rows.values.map { |entry| entry[2] }.uniq.length, repeated_markup

    extract = lambda do |items|
      markup = namespace.view(items).map(&:markup).join
      rows = markup.scan(
        /<section><div([^>]*)><span([^>]*)>([^<]+)<\/span><\/div><\/section>/
      ).to_h do |div_attrs, span_attrs, label|
        [label, [
          div_attrs[/\bid="([^"]+)"/, 1],
          div_attrs[/\bdata-uid="([^"]+)"/, 1],
          span_attrs[/\bid="([^"]+)"/, 1],
          span_attrs[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    assert_equal 4, first.values.flatten.uniq.length, first_markup
    first.each_value do |root_id, root_uid, child_id, child_uid|
      assert_equal root_id, root_uid
      assert_equal child_id, child_uid
    end
    refute_equal first["One"], changed["One"]
  end

  def test_keyed_component_render_root_returned_from_helper_at_distinct_call_sites_gets_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(key:, label:)
          <div key={key} id={:root} data-uid={uid(:root)}>
            <span id={:child}>{label}</span>
          </div>
        end
      end

      def self.card(item)
        if item[:plain]
          <p>{item[:label]}</p>
        else
          Card.render(key: item[:id], label: item[:label])
        end
      end

      def self.view(first, second)
        <main>
          <section>{card(first)}</section>
          <section>{card(second)}</section>
        </main>
      end
    RBX

    markup = namespace.view({ id: "same", label: "A" }, { id: "same", label: "B" }).markup
    rows = markup.scan(/<section><div([^>]*)><span([^>]*)>([^<]+)<\/span><\/div><\/section>/)
                 .to_h do |div_attrs, span_attrs, label|
      [label, [div_attrs[/\bid="([^"]+)"/, 1], span_attrs[/\bid="([^"]+)"/, 1]]]
    end
    assert_equal %w[A B], rows.keys, markup
    assert_equal 2, rows.values.map(&:first).uniq.length, markup
    assert_equal 2, rows.values.map(&:last).uniq.length, markup
  end

  def test_keyed_component_render_root_returned_from_helper_rebases_nested_client_mount_scope
    client = <<~'RBX'
      class Badge
        def render(label:)
          <span id={:badge} data-uid={uid(:badge)}>{label}</span>
        end
      end
    RBX
    page = <<~'RBX'
      module Card
        def self.render(key:, label:)
          <div key={key} id={:root}>
            <Badge label={label} />
          </div>
        end
      end

      def self.card(item)
        if item[:plain]
          <p>{item[:label]}</p>
        else
          Card.render(key: item[:id], label: item[:label])
        end
      end

      def self.view(items)
        items.map do |item|
          <section>{card(item)}</section>
        end
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "badge.client.rbx").compile(client: "badge").server_source,
                          "badge.client.rbx", 1)
    namespace.module_eval(compile(page), "fixture.rbx", 1)

    repeated = [{ id: "same", label: "A" }, { id: "same", label: "B" }]
    markup = namespace.view(repeated).map(&:markup).join
    rows = markup.scan(/<section><div([^>]*)>(.*?)<\/div><\/section>/m).to_h do |div_attrs, body|
      [body[/>([^<]+)<\/span>/, 1], [
        div_attrs[/\bid="([^"]+)"/, 1],
        body[/\bdata-ruby-scope="([^"]+)"/, 1],
        body[/<span[^>]*\bid="([^"]+)"/, 1],
        body[/\bdata-uid="([^"]+)"/, 1]
      ]]
    end
    assert_equal %w[A B], rows.keys, markup
    rows.each_value do |root_id, scope, badge_id, badge_uid|
      refute_nil scope
      assert_equal badge_id, badge_uid
    end
    assert_equal 2, rows.values.map(&:first).uniq.length, markup
    assert_equal 2, rows.values.map { |entry| entry[1] }.uniq.length, markup
    assert_equal 2, rows.values.map { |entry| entry[2] }.uniq.length, markup
  end

  def test_keyed_helper_direct_call_argument_uids_follow_key_scope_and_reorder
    namespace = evaluate(compile(<<~'RBX'))
      module Outer
        def self.render(caller_id:)
          <div id={:outer} data-uid={uid(:outer)} data-caller={caller_id}></div>
        end
      end

      def self.row(item, extra)
        <Outer key={item[:id]} caller_id={extra} />
      end

      def self.view(items)
        <ul>{items.map { |item| row(item, uid(:x)) }}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<div([^>]*)>/).to_h do |(attributes)|
        [attributes[/\bdata-ruby-key="([^"]+)"/, 1], [
          attributes[/\bid="([^"]+)"/, 1],
          attributes[/\bdata-uid="([^"]+)"/, 1],
          attributes[/\bdata-caller="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[1 2], first.keys.sort, first_markup
    assert_equal first, reordered
    assert_equal 2, first.values.map { |entry| entry[0] }.uniq.length, first_markup
    assert_equal 2, first.values.map { |entry| entry[2] }.uniq.length, first_markup
    first.each_value do |root_id, root_uid, caller_id|
      assert_equal root_id, root_uid
      refute_equal "x", caller_id
    end
    refute_equal first["1"][0], changed["99"][0]
    refute_equal first["1"][2], changed["99"][2]
  end

  def test_keyed_helper_direct_call_fragment_argument_follows_key_scope_and_reorder
    namespace = evaluate(compile(<<~'RBX'))
      module Outer
        def self.render(children:)
          <div id={:outer} data-uid={uid(:outer)}>{children}</div>
        end
      end

      def self.child_id(label)
        <b id={:child} data-uid={uid(:child)}>{label}</b>
      end

      def self.row(item, content)
        <Outer key={item[:id]}>{content}</Outer>
      end

      def self.view(items)
        <ul>{items.map { |item| row(item, child_id(item[:label])) }}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<div([^>]*)><b([^>]*)>([^<]+)<\/b><\/div>/).to_h do |div_attrs, child_attrs, label|
        [label, [
          div_attrs[/\bid="([^"]+)"/, 1],
          child_attrs[/\bid="([^"]+)"/, 1],
          child_attrs[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    first.each_value do |root_id, child_id, child_uid|
      refute_equal "child", child_id
      assert_equal child_id, child_uid
    end
    assert_equal 2, first.values.map { |entry| entry[0] }.uniq.length, first_markup
    assert_equal 2, first.values.map { |entry| entry[1] }.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
  end

  def test_keyed_helper_root_preserves_distinct_caller_value_scopes
    namespace = evaluate(compile(<<~'RBX'))
      def self.a
        <span id={:x}>A</span>
      end

      def self.b
        <span id={:x}>B</span>
      end

      def self.row(x, y)
        <div key={:r}>{x}{y}</div>
      end

      def self.view
        <section>{row(a, b)}</section>
      end
    RBX

    markup = namespace.view.markup
    rows = markup.scan(/<span id="([^"]+)">([^<]+)<\/span>/).to_h { |id, label| [label, id] }
    assert_equal %w[A B], rows.keys, markup
    refute_equal rows["A"], rows["B"], markup
  end

  def test_keyed_helper_root_preserves_nested_keyed_caller_value_scopes_across_reorders_and_key_changes
    namespace = evaluate(compile(<<~'RBX'))
      def self.badge(key, label)
        <span key={key} id={:badge}>{label}</span>
      end

      def self.row(item, content)
        <div key={item[:id]}>{content}</div>
      end

      def self.view(items)
        <section>{items.map { |item| row(item, badge(item[:sub], item[:label])) }}</section>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<span[^>]*\bid="([^"]+)"[^>]*>([^<]+)<\/span>/).to_h do |id, label|
        [label, id]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([
      { id: "row1", sub: "s1", label: "One" },
      { id: "row2", sub: "s1", label: "Two" }
    ])
    _, reordered = extract.call([
      { id: "row2", sub: "s1", label: "Two" },
      { id: "row1", sub: "s1", label: "One" }
    ])
    _, changed = extract.call([
      { id: "row1", sub: "s2", label: "One" },
      { id: "row2", sub: "s1", label: "Two" }
    ])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    assert_equal first["Two"], changed["Two"]
    refute_equal first["One"], changed["One"]
  end

  def test_keyed_component_tag_caller_children_follow_key_scope_across_reorders_and_changes
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(label:, children:)
          <article data-label={label}>{children}</article>
        end
      end

      module Child
        def self.render
          <span class="child" id={:child} data-uid={uid(:child)}></span>
        end
      end

      def self.view(items)
        rows = items.map do |item|
          <Card key={item[:id]} label={item[:label]}><Child /><span class="plain" id={:child} data-uid={uid(:child)}>{item[:label]}</span></Card>
        end
        <ul>{rows}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(
        /<article[^>]*\bdata-label="([^"]+)"[^>]*><span class="child" id="([^"]+)" data-uid="([^"]+)"><\/span><span class="plain" id="([^"]+)" data-uid="([^"]+)">[^<]*<\/span><\/article>/
      ).to_h do |label, child_id, child_uid, plain_id, plain_uid|
        assert_equal child_id, child_uid, label
        assert_equal plain_id, plain_uid, label
        [label, [child_id, plain_id]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    assert_equal 4, first.values.flatten.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
  end

  def test_keyed_local_component_tag_caller_children_follow_key_scope_across_reorders_and_changes
    namespace = evaluate(compile(<<~'RBX'))
      def self.child
        <span class="child" id={:child} data-uid={uid(:child)}></span>
      end

      def self.card(label:, children:)
        <article data-label={label}>{children}</article>
      end

      def self.view(items)
        rows = items.map do |item|
          <.Card key={item[:id]} label={item[:label]}><.Child /><span class="plain" id={:child} data-uid={uid(:child)}>{item[:label]}</span></.Card>
        end
        <ul>{rows}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(
        /<article[^>]*\bdata-label="([^"]+)"[^>]*><span class="child" id="([^"]+)" data-uid="([^"]+)"><\/span><span class="plain" id="([^"]+)" data-uid="([^"]+)">[^<]*<\/span><\/article>/
      ).to_h do |label, child_id, child_uid, plain_id, plain_uid|
        assert_equal child_id, child_uid, label
        assert_equal plain_id, plain_uid, label
        [label, [child_id, plain_id]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    assert_equal 4, first.values.flatten.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
  end

  def test_keyed_component_tag_nested_client_child_mount_scope_follows_key
    client = <<~'RBX'
      class Badge
        def render(label:)
          <span id={:badge} data-uid={uid(:badge)}>{label}</span>
        end
      end
    RBX
    page = <<~'RBX'
      module Card
        def self.render(children:)
          <article>{children}</article>
        end
      end

      def self.view(items)
        rows = items.map do |item|
          <Card key={item[:id]}><Badge label={item[:label]} /></Card>
        end
        <ul>{rows}</ul>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "badge.client.rbx").compile(client: "badge").server_source,
                          "badge.client.rbx", 1)
    namespace.module_eval(compile(page), "fixture.rbx", 1)

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<article[^>]*>(.*?)<\/article>/m).to_h do |(body)|
        label = body[/>([^<]+)<\/span>/, 1]
        [label, [
          body[/\bdata-ruby-scope="([^"]+)"/, 1],
          body[/<span[^>]*\bid="([^"]+)"/, 1],
          body[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    first.each do |label, (scope, id, uid)|
      refute_nil scope, label
      refute_equal "badge", id, label
      assert_equal id, uid, label
    end
    assert_equal 2, first.values.map(&:first).uniq.length, first_markup
    assert_equal 2, first.values.map { |entry| entry[1] }.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
  end

  def test_dynamic_keyed_component_tag_nil_key_evaluates_caller_props_and_children_in_caller_scope
    namespace = evaluate(compile(<<~'RBX'))
      module Field
        def self.render(id:, children:)
          <div><input id={id} /><span>{children}</span></div>
        end
      end

      def self.view(key)
        <main>
          <label for={uid(:field)}>Field</label>
          <Field key={key} id={uid(:field)}><b id={uid(:field)}>child</b></Field>
        </main>
      end
    RBX

    extract = lambda do |key|
      markup = namespace.view(key).markup
      [
        markup[/<label for="([^"]+)"/, 1],
        markup[/<input id="([^"]+)"/, 1],
        markup[/<b id="([^"]+)"/, 1]
      ]
    end

    literal = extract.call(nil)
    dynamic = extract.call(nil)
    keyed = extract.call("keyed")

    assert_equal literal[0], literal[1]
    assert_equal literal[0], literal[2]
    assert_equal literal, dynamic
    refute_equal literal[0], keyed[1]
    refute_equal literal[0], keyed[2]
    assert_equal keyed[1], keyed[2]
  end

  def test_receiver_qualified_local_module_helper_calls_in_loop_get_distinct_scoped_ids_and_matching_refs
    namespace = evaluate(compile(<<~'RBX'))
      module Helpers
        def self.badge(text:)
          <span id={:field} data-uid={uid(:field)}>{text}</span>
        end
      end

      def self.view(values)
        <main>{values.map { |value| Helpers.badge(text: value) }}</main>
      end
    RBX

    markup = namespace.view(%w[A B]).markup
    rows = markup.scan(/<span id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span>/)
    assert_equal %w[A B], rows.map { |row| row[2] }, markup
    assert_equal 2, rows.map { |row| row[0] }.uniq.length, markup
    rows.each do |id, uid, label|
      refute_equal "field", id, label
      assert_equal id, uid, label
    end
  end

  def test_receiver_qualified_nested_module_helper_calls_get_distinct_scoped_ids_and_rebase_keyed_roots
    namespace = evaluate(compile(<<~'RBX'))
      module Outer
        module Helpers
          def self.badge(text:)
            <span id={:field} data-uid={uid(:field)}>{text}</span>
          end
        end
      end

      def self.view(values)
        <main>{values.map { |value| Outer::Helpers.badge(text: value) }}</main>
      end
    RBX

    markup = namespace.view(%w[A B]).markup
    rows = markup.scan(/<span id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span>/)
    assert_equal %w[A B], rows.map { |row| row[2] }, markup
    assert_equal 2, rows.map { |row| row[0] }.uniq.length, markup
    rows.each do |id, uid, label|
      refute_equal "field", id, label
      assert_equal id, uid, label
    end
  end

  def test_receiver_qualified_helper_forwarding_keyed_component_render_rebases_reorders_and_sites
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(key:, label:)
          <div key={key} id={:root} data-uid={uid(:root)}>
            <span id={:child} data-uid={uid(:child)}>{label}</span>
          </div>
        end
      end

      module Helpers
        def self.card(item)
          Card.render(key: item[:id], label: item[:label])
        end
      end

      def self.view(items)
        items.map do |item|
          <section>{Helpers.card(item)}</section>
        end
      end

      def self.split(first, second)
        <main><section>{Helpers.card(first)}</section><section>{Helpers.card(second)}</section></main>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).map(&:markup).join
      rows = markup.scan(
        /<section><div([^>]*?)><span([^>]*)>([^<]+)<\/span><\/div><\/section>/
      ).to_h do |div_attrs, span_attrs, label|
        [label, [
          div_attrs[/\bid="([^"]+)"/, 1],
          div_attrs[/\bdata-uid="([^"]+)"/, 1],
          span_attrs[/\bid="([^"]+)"/, 1],
          span_attrs[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    first.each_value do |root_id, root_uid, child_id, child_uid|
      refute_equal "root", root_id
      refute_equal "child", child_id
      assert_equal root_id, root_uid
      assert_equal child_id, child_uid
    end
    refute_equal first["One"], changed["One"]

    split = namespace.split({ id: "same", label: "A" }, { id: "same", label: "B" }).markup
    split_roots = split.scan(/<div[^>]*\bid="([^"]+)"/).flatten
    split_children = split.scan(/<span[^>]*\bid="([^"]+)"/).flatten
    assert_equal 2, split_roots.length, split
    assert_equal 2, split_roots.uniq.length, split
    assert_equal 2, split_children.uniq.length, split
  end

  def test_helper_without_literal_markup_returning_keyed_component_render_rebases_reorders_and_sites
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(key:, label:)
          <div key={key} id={:root} data-uid={uid(:root)}>
            <span id={:child} data-uid={uid(:child)}>{label}</span>
          </div>
        end
      end

      def self.card(item)
        Card.render(key: item[:id], label: item[:label])
      end

      def self.view(items)
        items.map do |item|
          <section>{card(item)}</section>
        end
      end

      def self.split(first, second)
        <main><section>{card(first)}</section><section>{card(second)}</section></main>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).map(&:markup).join
      rows = markup.scan(
        /<section><div([^>]*?)><span([^>]*)>([^<]+)<\/span><\/div><\/section>/
      ).to_h do |div_attrs, span_attrs, label|
        [label, [
          div_attrs[/\bid="([^"]+)"/, 1],
          div_attrs[/\bdata-uid="([^"]+)"/, 1],
          span_attrs[/\bid="([^"]+)"/, 1],
          span_attrs[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    first.each_value do |root_id, root_uid, child_id, child_uid|
      refute_equal "root", root_id
      refute_equal "child", child_id
      assert_equal root_id, root_uid
      assert_equal child_id, child_uid
    end
    refute_equal first["One"], changed["One"]

    split = namespace.split({ id: "same", label: "A" }, { id: "same", label: "B" }).markup
    split_roots = split.scan(/<div[^>]*\bid="([^"]+)"/).flatten
    split_children = split.scan(/<span[^>]*\bid="([^"]+)"/).flatten
    assert_equal 2, split_roots.length, split
    assert_equal 2, split_roots.uniq.length, split
    assert_equal 2, split_children.uniq.length, split
  end

  def test_transitive_helper_without_literal_markup_returning_keyed_component_render_rebases_reorders
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(key:, label:)
          <div key={key} id={:root} data-uid={uid(:root)}>
            <span id={:child} data-uid={uid(:child)}>{label}</span>
          </div>
        end
      end

      def self.render_card(item)
        Card.render(key: item[:id], label: item[:label])
      end

      def self.card(item)
        render_card(item)
      end

      def self.view(items)
        items.map do |item|
          <section>{card(item)}</section>
        end
      end
    RBX

    extract = lambda do |items|
      namespace.view(items).map(&:markup).join.scan(
        /<section><div([^>]*?)><span([^>]*)>([^<]+)<\/span><\/div><\/section>/
      ).to_h do |div_attrs, span_attrs, label|
        [label, [div_attrs[/\bid="([^"]+)"/, 1], span_attrs[/\bid="([^"]+)"/, 1]]]
      end
    end

    first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    assert_equal first, reordered
    refute_equal first["One"][0], first["One"][1]
    refute_equal first["One"][0], first["Two"][0]
  end

  def test_keyed_html_rebases_prerendered_helper_content_across_reorders_and_key_changes
    namespace = evaluate(compile(<<~'RBX'))
      def self.label(text)
        <span class="label" id={:label} data-uid={uid(:label)}>{text}</span>
      end

      def self.view(items)
        rows = items.map do |item|
          content = label(item[:label])
          <li key={item[:id]}><i id={:fresh}></i>{content}</li>
        end
        <ul>{rows}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(
        /<li[^>]*><i id="([^"]+)"><\/i><span class="label" id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span><\/li>/
      ).to_h do |fresh_id, id, uid, label|
        assert_equal id, uid, label
        [label, [id, fresh_id]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    assert_equal 4, first.values.flatten.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
    first.values.each do |_, fresh_id|
      tokens = fresh_id.split("__").first.delete_prefix("rbx").split("_").reject(&:empty?)
      tokens.each_cons(2) { |left, right| refute_equal left, right, fresh_id }
    end
  end

  def test_keyed_component_tag_rebases_prerendered_children_and_props_across_reorders_and_key_changes
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(caption:, children:)
          <article><p id={:slot}>{caption}</p><i id={:fresh}></i><div>{children}</div></article>
        end
      end

      def self.label(text)
        <span class="label" id={:label} data-uid={uid(:label)}>{text}</span>
      end

      def self.view(items)
        rows = items.map do |item|
          content = label(item[:label])
          caption = label(item[:label] + "-cap")
          <Card key={item[:id]} caption={caption}>{content}</Card>
        end
        <ul>{rows}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<article[^>]*>(.*?)<\/article>/m).to_h do |(body)|
        caption_attrs = body[/<p[^>]*><span class="label"([^>]*)>/, 1]
        caption_id = caption_attrs[/\bid="([^"]+)"/, 1]
        caption_uid = caption_attrs[/\bdata-uid="([^"]+)"/, 1]
        caption = body[/<p[^>]*><span class="label"[^>]*>([^<]+)<\/span>/, 1]
        fresh_id = body[/<i id="([^"]+)"><\/i>/, 1]
        slot_id = body[/<p id="([^"]+)">/, 1]
        child_attrs = body[/<div><span class="label"([^>]*)>/, 1]
        child_id = child_attrs[/\bid="([^"]+)"/, 1]
        child_uid = child_attrs[/\bdata-uid="([^"]+)"/, 1]
        child = body[/<div><span class="label"[^>]*>([^<]+)<\/span><\/div>/, 1]
        assert_equal caption_id, caption_uid, caption
        assert_equal child_id, child_uid, child
        [child, [caption_id, child_id, slot_id, fresh_id]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    assert_equal 8, first.values.flatten.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
    refute_equal first["One"][2], changed["One"][2]
    refute_equal first["One"][3], changed["One"][3]
    first.each_value do |_caption_id, _child_id, _slot_id, fresh_id|
      tokens = fresh_id.split("__").first.delete_prefix("rbx").split("_").reject(&:empty?)
      tokens.each_cons(2) { |left, right| refute_equal left, right, fresh_id }
    end
  end

  def test_keyed_local_component_tag_rebases_prerendered_children_and_props
    namespace = evaluate(compile(<<~'RBX'))
      def self.label(text)
        <span class="label" id={:label} data-uid={uid(:label)}>{text}</span>
      end

      def self.card(caption:, children:)
        <article><p id={:slot}>{caption}</p><div>{children}</div></article>
      end

      def self.view(items)
        rows = items.map do |item|
          content = label(item[:label])
          caption = label(item[:label] + "-cap")
          <.Card key={item[:id]} caption={caption}>{content}</.Card>
        end
        <ul>{rows}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<article[^>]*>(.*?)<\/article>/m).to_h do |(body)|
        caption_attrs = body[/<p[^>]*><span class="label"([^>]*)>/, 1]
        caption_id = caption_attrs[/\bid="([^"]+)"/, 1]
        caption_uid = caption_attrs[/\bdata-uid="([^"]+)"/, 1]
        caption = body[/<p[^>]*><span class="label"[^>]*>([^<]+)<\/span>/, 1]
        child_attrs = body[/<div><span class="label"([^>]*)>/, 1]
        child_id = child_attrs[/\bid="([^"]+)"/, 1]
        child_uid = child_attrs[/\bdata-uid="([^"]+)"/, 1]
        child = body[/<div><span class="label"[^>]*>([^<]+)<\/span><\/div>/, 1]
        assert_equal caption_id, caption_uid, caption
        assert_equal child_id, child_uid, child
        [child, [caption_id, child_id]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    assert_equal 4, first.values.flatten.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
  end

  def test_keyed_html_rebases_prerendered_client_mount_scope_and_ids
    client = <<~'RBX'
      class Badge
        def render(label:)
          <span id={:badge} data-uid={uid(:badge)}>{label}</span>
        end
      end
    RBX
    page = <<~'RBX'
      def self.badge(label)
        <Badge label={label} />
      end

      def self.view(items)
        rows = items.map do |item|
          content = badge(item[:label])
          <li key={item[:id]}>{content}</li>
        end
        <ul>{rows}</ul>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "badge.client.rbx").compile(client: "badge").server_source,
                          "badge.client.rbx", 1)
    namespace.module_eval(compile(page), "fixture.rbx", 1)

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<li[^>]*>(.*?)<\/li>/m).to_h do |(body)|
        label = body[/>([^<]+)<\/span>/, 1]
        [label, [
          body[/\bdata-ruby-scope="([^"]+)"/, 1],
          body[/<span[^>]*\bid="([^"]+)"/, 1],
          body[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    first.each do |label, (scope, id, uid)|
      refute_nil scope, label
      refute_equal "badge", id, label
      assert_equal id, uid, label
    end
    assert_equal 2, first.values.map(&:first).uniq.length, first_markup
    assert_equal 2, first.values.map { |entry| entry[1] }.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
  end

  def test_reused_prerendered_client_fragment_under_keyed_siblings_gets_independent_scopes
    client = <<~'RBX'
      class SharedCard
        def render(caption:, children:)
          <article id={:card} data-uid={uid(:card)} data-caption={caption}>{children}</article>
        end
      end
    RBX
    page = <<~'RBX'
      def self.label(text)
        <span id={:label} data-uid={uid(:label)}>{text}</span>
      end

      def self.card(text)
        caption = uid(:caption)
        <SharedCard caption={caption}>{label(text)}</SharedCard>
      end

      def self.view(keys)
        content = card("Same")
        rows = keys.map do |key|
          <section key={key}>{content}</section>
        end
        <main>{rows}</main>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "shared_card.client.rbx").compile(client: "shared_card").server_source,
                          "shared_card.client.rbx", 1)
    namespace.module_eval(compile(page), "fixture.rbx", 1)

    parse_body = lambda do |body|
      card = body[/<article\b[^>]*>/]
      child = body[/<span\b[^>]*>/]
      {
        scope: body[/\bdata-ruby-scope="([^"]+)"/, 1],
        props: body[/\bdata-ruby-props="([^"]+)"/, 1],
        card_id: card&.[](/\bid="([^"]+)"/, 1),
        card_uid: card&.[](/\bdata-uid="([^"]+)"/, 1),
        child_id: child&.[](/\bid="([^"]+)"/, 1),
        child_uid: child&.[](/\bdata-uid="([^"]+)"/, 1)
      }
    end

    extract = lambda do |keys|
      markup = namespace.view(keys).markup
      sections = markup.scan(/<section\b[^>]*\bdata-ruby-key="([^"]*)"[^>]*>(.*?)<\/section>/m).to_h do |key, body|
        [key, parse_body.call(body)]
      end
      [markup, sections]
    end

    first_markup, first = extract.call(%i[a b])
    assert_equal %w[a b], first.keys, first_markup
    first.each_value do |entry|
      refute_nil entry[:scope], first_markup
      assert_equal 1, entry[:scope].scan(/_k[0-9a-f]{16}v[0-9a-z]+/).length, first_markup
      refute_nil entry[:props], first_markup
      refute_nil entry[:card_id], first_markup
      assert_equal entry[:card_id], entry[:card_uid], first_markup
      refute_nil entry[:child_id], first_markup
      assert_equal entry[:child_id], entry[:child_uid], first_markup
    end
    %i[scope props card_id child_id].each do |field|
      refute_equal first["a"][field], first["b"][field], field.to_s
    end

    _, reordered = extract.call(%i[b a])
    assert_equal first, reordered

    _, changed = extract.call(%i[a c])
    assert_equal first["a"], changed["a"]
    %i[scope props card_id child_id].each do |field|
      refute_equal first["a"][field], changed["c"][field], field.to_s
    end

    duplicate_markup = namespace.view(%i[dup dup]).markup
    duplicate = duplicate_markup.scan(/<section\b[^>]*>(.*?)<\/section>/m).flatten.map do |body|
      parse_body.call(body)
    end
    assert_equal 2, duplicate.length, duplicate_markup
    %i[scope props card_id child_id].each do |field|
      refute_equal duplicate[0][field], duplicate[1][field], field.to_s
    end
  end

  def test_keyed_client_component_tag_rebases_prerendered_children_and_mount_scope
    client = <<~'RBX'
      class Panel
        def render(children:)
          <section id={:panel}>{children}</section>
        end
      end
    RBX
    page = <<~'RBX'
      def self.label(text)
        <span id={:label} data-uid={uid(:label)}>{text}</span>
      end

      def self.view(items)
        rows = items.map do |item|
          content = label(item[:label])
          <Panel key={item[:id]}>{content}</Panel>
        end
        <main>{rows}</main>
      end
    RBX

    namespace = Module.new
    namespace.module_eval(RBX.new(client, "panel.client.rbx").compile(client: "panel").server_source,
                          "panel.client.rbx", 1)
    namespace.module_eval(compile(page), "fixture.rbx", 1)

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<section([^>]*)>(.*?)<\/section>/m).to_h do |attributes, body|
        label = body[/>([^<]+)<\/span>/, 1]
        [label, [
          attributes[/\bdata-ruby-scope="([^"]+)"/, 1],
          body[/<span[^>]*\bid="([^"]+)"/, 1],
          body[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    first.each do |label, (scope, id, uid)|
      refute_nil scope, label
      refute_equal "label", id, label
      assert_equal id, uid, label
    end
    assert_equal 2, first.values.map(&:first).uniq.length, first_markup
    assert_equal 2, first.values.map { |entry| entry[1] }.uniq.length, first_markup
    refute_equal first["One"][0], changed["One"][0]
    refute_equal first["One"][1], changed["One"][1]
  end

  def test_duplicate_keyed_html_rebases_prerendered_descendant_content
    namespace = evaluate(compile(<<~'RBX'))
      def self.label(text)
        <span class="label" id={:label} data-uid={uid(:label)}>{text}</span>
      end

      def self.view(items)
        rows = items.map do |item|
          content = label(item[:text])
          <div key={item[:key]} class="wrap">{content}</div>
        end
        <section>{rows}</section>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<div([^>]*)><span class="label" id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span><\/div>/)
                   .to_h do |attributes, id, uid, text|
        assert_equal id, uid, text
        [text, [id, attributes]]
      end
      [markup, rows]
    end

    duplicate_markup, duplicate = extract.call([
      { key: "dup", text: "A" },
      { key: "dup", text: "B" },
      { key: "unique", text: "C" }
    ])
    assert_equal %w[A B C], duplicate.keys, duplicate_markup
    assert_equal 3, duplicate.values.map(&:first).uniq.length, duplicate_markup
    refute_includes duplicate["A"][1], 'data-ruby-key="dup"'
    refute_includes duplicate["B"][1], 'data-ruby-key="dup"'
    assert_includes duplicate["C"][1], 'data-ruby-key="unique"'

    unique_markup, unique = extract.call([
      { key: "dup", text: "A" },
      { key: "unique", text: "C" }
    ])
    assert_includes unique_markup, 'data-ruby-key="dup"'
    refute_equal duplicate["A"][0], unique["A"][0]

    _, newly_duplicate = extract.call([
      { key: "dup", text: "A" },
      { key: "unique", text: "C" },
      { key: "unique", text: "D" }
    ])
    assert_equal unique["A"][0], newly_duplicate["A"][0]
    refute_equal unique["C"][0], newly_duplicate["C"][0]
    refute_equal newly_duplicate["C"][0], newly_duplicate["D"][0]
  end

  def test_unkeyed_html_and_component_tags_preserve_prerendered_caller_content_scope
    namespace = evaluate(compile(<<~'RBX'))
      def self.label(text)
        <span class="label" id={:label} data-uid={uid(:label)}>{text}</span>
      end

      module Box
        def self.render(children:)
          <article>{children}</article>
        end
      end

      def self.view
        content = label("A")
        <main><div>{content}</div><Box>{content}</Box><Box key={nil}>{content}</Box></main>
      end
    RBX

    markup = namespace.view.markup
    rows = markup.scan(/<span class="label" id="([^"]+)" data-uid="([^"]+)">A<\/span>/)
    assert_equal 3, rows.length, markup
    rows.each do |id, uid|
      assert_equal id, uid
      refute_equal "label", id
    end
    assert_equal 1, rows.map(&:first).uniq.length, markup
  end

  def test_qualified_helper_definitions_resolve_relative_to_enclosing_namespace
    namespace = evaluate(compile(<<~'RBX'))
      module Outer
        module Helpers
          module Nested
            def self.pill(text:)
              <b id={:field} data-uid={uid(:field)}>{text}</b>
            end
          end
        end

        def Helpers.badge(text:)
          <span id={:field} data-uid={uid(:field)}>{text}</span>
        end

        def self.inside_relative_badge(values)
          <main>{values.map { |value| Helpers.badge(text: value) }}</main>
        end

        def self.inside_badge(values)
          <main>{values.map { |value| Outer::Helpers.badge(text: value) }}</main>
        end

        def self.inside_pill(values)
          <main>{values.map { |value| Helpers::Nested.pill(text: value) }}</main>
        end
      end

      def self.outside_badge(values)
        <main>{values.map { |value| Outer::Helpers.badge(text: value) }}</main>
      end

      def self.outside_nested(values)
        <main>{values.map { |value| Outer::Helpers::Nested.pill(text: value) }}</main>
      end
    RBX

    outer = namespace.const_get(:Outer)
    checks = {
      inside_relative_badge: ["span", outer.inside_relative_badge(%w[A B])],
      inside_badge: ["span", outer.inside_badge(%w[A B])],
      outside_badge: ["span", namespace.outside_badge(%w[A B])],
      inside_pill: ["b", outer.inside_pill(%w[A B])],
      outside_nested: ["b", namespace.outside_nested(%w[A B])]
    }
    checks.each do |name, (tag, fragment)|
      rows = fragment.markup.scan(/<#{tag} id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/#{tag}>/)
      assert_equal %w[A B], rows.map(&:last), name.to_s
      assert_equal 2, rows.map(&:first).uniq.length, name.to_s
      rows.each { |id, uid, label| assert_equal id, uid, "#{name}:#{label}" }
    end
  end

  def test_keyed_html_rebases_prerendered_nested_keyed_caller_content
    namespace = evaluate(compile(<<~'RBX'))
      def self.badge(key, label)
        <span key={key} id={:badge} data-uid={uid(:badge)}>{label}</span>
      end

      def self.view(items)
        rows = items.map do |item|
          content = badge(item[:sub], item[:label])
          <div key={item[:id]}>{content}</div>
        end
        <section>{rows}</section>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(
        /<span[^>]*\bid="([^"]+)"[^>]*\bdata-uid="([^"]+)"[^>]*>([^<]+)<\/span>/
      ).to_h do |id, uid, label|
        assert_equal id, uid, label
        [label, id]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([
      { id: "row1", sub: "s1", label: "One" },
      { id: "row2", sub: "s1", label: "Two" }
    ])
    _, reordered = extract.call([
      { id: "row2", sub: "s1", label: "Two" },
      { id: "row1", sub: "s1", label: "One" }
    ])
    _, changed = extract.call([
      { id: "row1", sub: "s2", label: "One" },
      { id: "row2", sub: "s1", label: "Two" }
    ])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    assert_equal first["Two"], changed["Two"]
    refute_equal first["One"], changed["One"]
  end

  def test_mixed_array_helper_rebases_keyed_roots_and_keeps_plain_siblings_distinct
    namespace = evaluate(compile(<<~'RBX'))
      module MixedRow
        def self.render(label:)
          <li id={:row} data-uid={uid(:row)}>{label}<span id={:nested}></span></li>
        end
      end

      def self.keyed_row(item)
        <MixedRow key={item[:id]} label={item[:label]} />
      end

      def self.plain_row(item)
        <span class="plain" id={:plain} data-uid={uid(:plain)}>{item[:label]}</span>
      end

      def self.row(item)
        [keyed_row(item), plain_row(item)]
      end

      def self.view(items)
        <ul>{items.map { |item| row(item) }}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      pattern = /<li( data-ruby-key="([^"]*)")? id="([^"]+)" data-uid="([^"]+)">([^<]+)<span id="([^"]+)"><\/span><\/li><span class="plain" id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span>/
      rows = markup.scan(pattern).to_h do |marker, key, row_id, uid, label, nested, plain_id, plain_uid, plain_label|
        assert_equal label, plain_label
        [label, {
          marker: marker,
          key: key,
          row_id: row_id,
          uid: uid,
          nested: nested,
          plain_id: plain_id,
          plain_uid: plain_uid
        }]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    assert_equal %w[One Two], first.keys, first_markup
    assert_equal %w[1 2], first.values.map { |row| row[:key] }
    first.each_value do |row|
      refute_nil row[:marker]
      assert_equal row[:row_id], row[:uid]
      assert_equal row[:plain_id], row[:plain_uid]
      refute_equal row[:row_id], row[:nested]
      refute_equal row[:row_id], row[:plain_id]
    end
    refute_equal first["One"][:row_id], first["Two"][:row_id]
    refute_equal first["One"][:nested], first["Two"][:nested]
    refute_equal first["One"][:plain_id], first["Two"][:plain_id]

    _, again = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    assert_equal first, again

    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    assert_equal %w[Two One], reordered.keys
    assert_equal %w[2 1], reordered.values.map { |row| row[:key] }
    %w[One Two].each do |label|
      assert_equal first[label][:row_id], reordered[label][:row_id], label
      assert_equal first[label][:uid], reordered[label][:uid], label
      assert_equal first[label][:nested], reordered[label][:nested], label
    end

    changed_markup, changed = extract.call([{ id: 99, label: "One" }])
    assert_equal "99", changed["One"][:key]
    assert_includes changed_markup, 'data-ruby-key="99"'
    refute_equal first["One"][:row_id], changed["One"][:row_id]
    refute_equal first["One"][:uid], changed["One"][:uid]
    refute_equal first["One"][:nested], changed["One"][:nested]
    assert_equal first["One"][:plain_id], changed["One"][:plain_id]
  end

  def test_imported_helper_conditional_call_does_not_shift_ids_at_another_call_site
    helper_source = <<~'RBX'
      module ImportedScopesHelper
        def self.badge(text:)
          <span class="badge" id={:field} data-uid={uid(:field)}>{text}</span>
        end
      end
    RBX
    page_source = <<~'RBX'
      require_relative "helper.rbx"

      module ImportedScopesHelperPage
        def self.view(flag)
          <main>{flag ? ImportedScopesHelper.badge(text: "A") : ""}{ImportedScopesHelper.badge(text: "B")}</main>
        end
      end
    RBX

    build_views_app({ "helper.rbx" => helper_source, "page.rbx" => page_source }, "page.rbx") do |output|
      result = render_compiled_in_subprocess(output, <<~'RUBY')
        without = ImportedScopesHelperPage.view(false).markup
        with = ImportedScopesHelperPage.view(true).markup
        puts JSON.generate({ "without" => without, "with" => with })
      RUBY
      without_ids = result.fetch("without").scan(/<span class="badge" id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span>/)
                            .to_h { |id, uid, text| [text, [id, uid]] }
      with_ids = result.fetch("with").scan(/<span class="badge" id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span>/)
                          .to_h { |id, uid, text| [text, [id, uid]] }

      assert_equal %w[B], without_ids.keys
      assert_equal %w[A B], with_ids.keys
      assert_equal without_ids["B"], with_ids["B"]
      refute_equal with_ids["A"], with_ids["B"]
      (without_ids.values + with_ids.values).each do |id, uid|
        refute_equal "field", id
        assert_equal id, uid
      end
      assert_includes File.read(output), "HTML.helper_invocation("
      assert_includes File.read(File.join(File.dirname(output), "helper.rb")), "def self.badge"
    end
  end

  def test_imported_keyed_helper_reordering_preserves_keyed_root_and_descendant_ids
    helper_source = <<~'RBX'
      module ImportedKeyedRow
        def self.render(label:)
          <li id={:row} data-uid={uid(:row)}>{label}<span id={:nested}></span></li>
        end
      end

      module ImportedScopesHelper
        def self.keyed_row(item)
          <ImportedKeyedRow key={item[:id]} label={item[:label]} />
        end
      end
    RBX
    page_source = <<~'RBX'
      require_relative "helper.rbx"

      module ImportedKeyedHelperPage
        def self.view(items)
          <ul>{items.map { |item| ImportedScopesHelper.keyed_row(item) }}</ul>
        end
      end
    RBX

    build_views_app({ "helper.rbx" => helper_source, "page.rbx" => page_source }, "page.rbx") do |output|
      result = render_compiled_in_subprocess(output, <<~'RUBY')
        first = ImportedKeyedHelperPage.view([{ id: 1, label: "One" }, { id: 2, label: "Two" }]).markup
        reordered = ImportedKeyedHelperPage.view([{ id: 2, label: "Two" }, { id: 1, label: "One" }]).markup
        changed = ImportedKeyedHelperPage.view([{ id: 99, label: "One" }]).markup
        puts JSON.generate({ "first" => first, "reordered" => reordered, "changed" => changed })
      RUBY
      extract = lambda do |markup|
        markup.scan(
          /<li( data-ruby-key="([^"]*)")? id="([^"]+)" data-uid="([^"]+)">([^<]+)<span id="([^"]+)"><\/span><\/li>/
        ).to_h do |marker, key, row_id, uid, label, nested|
          [label, { marker: marker, key: key, row_id: row_id, uid: uid, nested: nested }]
        end
      end
      first = extract.call(result.fetch("first"))
      reordered = extract.call(result.fetch("reordered"))
      changed = extract.call(result.fetch("changed"))

      assert_equal %w[One Two], first.keys
      assert_equal %w[1 2], first.values.map { |row| row[:key] }
      assert_equal first, reordered
      assert_equal "99", changed["One"][:key]
      refute_equal first["One"][:row_id], changed["One"][:row_id]
      refute_equal first["One"][:nested], changed["One"][:nested]
      first.each_value do |row|
        assert_equal row[:row_id], row[:uid]
        refute_equal row[:row_id], row[:nested]
      end
    end
  end

  def test_imported_helper_call_in_client_component_gets_call_site_wrappers_in_server_and_browser_sources
    helper_source = <<~'RBX'
      module ImportedClientHelper
        def self.badge(text:)
          <span class="badge" id={:field} data-uid={uid(:field)}>{text}</span>
        end
      end
    RBX
    widget_source = <<~'RBX'
      require_relative "helper.rbx"

      class ImportedClientWidget
        def render
          <div id={:widget} data-uid={uid(:widget)}>{ImportedClientHelper.badge(text: "Hi")}</div>
        end
      end
    RBX

    build_views_app({ "helper.rbx" => helper_source, "widget.client.rbx" => widget_source }, "widget.client.rbx") do |output|
      browser_output = "#{output}.browser.rb"
      assert File.file?(browser_output)
      [output, browser_output].each do |path|
        source = File.read(path)
        assert_includes source, "HTML.helper_invocation("
        assert_match(
          /HTML\.helper_invocation\("[^"]*widget\.client\.rbx:c\d+"\) \{ \(ImportedClientHelper\.badge\(text:/,
          source
        )
      end
      refute_includes File.read(File.join(File.dirname(output), "helper.rb")), "HTML.helper_invocation("
    end
  end

  private

  FRAMEWORK_PATH = File.expand_path("../../framework", __dir__)

  def build_views_app(files, source)
    Dir.mktmpdir("facet-rbx-imported-helper") do |root|
      app = File.join(root, "app")
      build = File.join(root, "build")
      FileUtils.mkdir_p([app, build])
      files.each do |relative, contents|
        path = File.join(app, relative)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, contents)
      end
      yield BuildViews.new(File.realpath(app), File.realpath(build)).compile(File.realpath(File.join(app, source)))
    end
  end

  def render_compiled_in_subprocess(output, script)
    program = <<~RUBY
      require "json"
      require "rbx"
      require #{output.dump}
      #{script}
    RUBY
    stdout, status = Open3.capture2e(RbConfig.ruby, "-I", FRAMEWORK_PATH, "-e", program)
    assert status.success?, stdout
    JSON.parse(stdout)
  end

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
