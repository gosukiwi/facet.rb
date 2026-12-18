require_relative "rbx_scope_test_helper"

class RBXComponentScopesTest < Minitest::Test
  include RBXScopeTestHelper

  def test_module_component_calls_at_distinct_sites_and_loop_sites_get_distinct_scopes
    fragment = render(<<~'RBX')
      module Field
        def self.render(text:)
          <div class="field"><label for={uid(:input)}>{text}</label><input id={uid(:input)} aria-describedby={uid(:input)} popovertarget={uid(:input)} /></div>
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
        <div class="badge"><span id={uid(:field)}>{text}</span><label for={uid(:field)} aria-controls={uid(:field)} popovertarget={uid(:field)}>x</label></div>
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
          <span id={uid(:field)}></span>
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
  def test_component_props_and_paired_children_keep_working_with_invocation_scopes
    fragment = render(<<~'RBX')
      module Card
        def self.render(id:, children:)
          <article id={id} data-prop={id.inspect} data-own-uid={uid(:field)}>{children}</article>
        end
      end

      module Wrapper
        def self.render(children:)
          <section>{children}</section>
        end
      end

      def self.view
        <main>
          <Card id={:literal}><b>One</b></Card>
          <Card id="two"><b>Two</b></Card>
          <Wrapper><Card id="nested-a"><i>Nested</i></Card></Wrapper>
          <Wrapper><Card id="nested-b"><i>Nested</i></Card></Wrapper>
        </main>
      end
    RBX

    cards = fragment.markup.scan(
      /<article id="([^"]+)" data-prop="([^"]+)" data-own-uid="([^"]+)">/
    )
    assert_equal 4, cards.length, fragment.markup
    assert_equal %w[literal two nested-a nested-b], cards.map(&:first), fragment.markup
    assert_equal ":literal", cards.first[1]
    cards.each do |id, _prop, own_uid|
      assert_match(/\Arbx_/, own_uid)
      refute_equal id, own_uid
    end
    assert_equal 4, cards.map(&:last).uniq.length, fragment.markup
    assert_includes fragment.markup, "<b>One</b>"
    assert_includes fragment.markup, "<b>Two</b>"
    assert_equal 2, fragment.markup.scan("<i>Nested</i>").length
  end
  def test_reordering_keyed_component_invocations_preserves_ids_and_changing_key_changes_ids
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <li id={uid(:row)} data-uid={uid(:row)}>{label}<span id={uid(:nested)}></span></li>
        end
      end

      def self.view(items)
        rows = items.map do |item|
          <Item key={item[:id]} label={item[:label]} />
        end
        <ul>{rows}</ul>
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
  def test_repeated_keyed_component_calls_same_key_under_unkeyed_html_parents_get_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <div class="item"><span id={uid(:field)}>{label}</span><label for={uid(:field)} aria-controls={uid(:field)}>x</label></div>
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
          <span id={uid(:field)}></span>
        end
      end

      module Extra
        def self.render
          <i id={uid(:field)}></i>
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
          <p id={uid(:field)}>{label}</p>
        end
      end

      def self.view(items)
        rows = items.map do |item|
          <Row key={item[:key]} label={item[:label]} />
        end
        <main>{rows}</main>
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
  def test_keyed_client_component_root_passes_root_validation
    source = <<~'RBX'
      class KeyedRoot
        def render
          <div key="root" id={uid(:field)}><span id={uid(:field)}></span></div>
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
  def test_plain_ruby_helper_render_calls_during_active_render_inherit_caller_scope
    namespace = evaluate(compile(<<~'RBX'))
      module Child
        def self.render(label:)
          <span id={uid(:field)} data-uid={uid(:field)}>{label}</span>
        end
      end

      def self.view
        <div id={uid(:field)} data-uid={uid(:field)}>{PlainHelper.render_two}</div>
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
    rows.each do |id, uid, label|
      assert_equal id, uid, label
      assert_equal parent_id, id, label
    end
  end
  def test_direct_ruby_calls_inherit_caller_scope_without_invocation_wrappers
    source = <<~'RBX'
      module Field
        def self.render(id:)
          <input id={id} data-own={uid(:field)} />
        end
      end

      def self.badge(id:)
        <span id={id} data-own={uid(:field)}></span>
      end

      def self.view
        <div>
          <label for={uid(:field)}>Field</label>
          {Field.render(id: uid(:field))}
          {badge(id: uid(:field))}
        </div>
      end
    RBX
    markup = render(source).markup
    label_for = markup[/<label for="([^"]+)"/, 1]
    assert_equal label_for, markup[/<input id="([^"]+)"/, 1]
    assert_equal label_for, markup[/<span id="([^"]+)"/, 1]
    assert_equal label_for, markup[/<input[^>]*\bdata-own="([^"]+)"/, 1]
    assert_equal label_for, markup[/<span[^>]*\bdata-own="([^"]+)"/, 1]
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
        def self.render(caller_id:)
          <div><input id={caller_id} /><input id={uid(:field)} /></div>
        end
      end

      def self.view
        <div>
          <label for={uid(:field)}>Field</label>
          <Field caller_id={uid(:field)} />
        </div>
      end
    RBX

    label_for = fragment.markup[/<label for="([^"]+)"/, 1]
    ids = fragment.markup.scan(/<input id="([^"]+)"/).flatten
    assert_equal 2, ids.length, fragment.markup
    assert_equal label_for, ids[0]
    refute_equal label_for, ids[1]
  end
  def test_keyed_component_tag_caller_props_and_children_stay_in_caller_scope_while_own_body_follows_key
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(label:, caller_id:, children:)
          <article data-label={label} data-caller-id={caller_id} data-own-id={uid(:card)} data-own-uid={uid(:card)}>{children}</article>
        end
      end

      def self.view(items)
        rows = items.map do |item|
          <Card key={item[:id]} label={item[:label]} caller_id={uid(:card_caller)}><span class="plain" id={uid(:span)} data-uid={uid(:span)} data-caller-id={uid(:card_caller)}>{item[:label]}</span></Card>
        end
        <ul>{rows}</ul>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(
        /<article[^>]*\bdata-label="([^"]+)"[^>]*\bdata-caller-id="([^"]+)"[^>]*\bdata-own-id="([^"]+)"[^>]*\bdata-own-uid="([^"]+)"[^>]*><span class="plain" id="([^"]+)" data-uid="([^"]+)" data-caller-id="([^"]+)">[^<]*<\/span><\/article>/
      ).to_h do |label, caller_id, own_id, own_uid, span_id, span_uid, span_caller|
        assert_equal own_id, own_uid, label
        assert_equal span_id, span_uid, label
        assert_equal caller_id, span_caller, label
        [label, [caller_id, own_id, span_id]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    _, changed = extract.call([{ id: 99, label: "One" }])

    assert_equal %w[One Two], first.keys, first_markup
    assert_equal first, reordered
    assert_equal 1, first.values.map { |caller_id, _own, _span| caller_id }.uniq.length, first_markup
    assert_equal 1, first.values.map { |_caller, _own, span| span }.uniq.length, first_markup
    assert_equal 2, first.values.map { |_caller, own, _span| own }.uniq.length, first_markup
    refute_equal first["One"][1], changed["One"][1]
    assert_equal first["One"][0], changed["One"][0]
    assert_equal first["One"][2], changed["One"][2]
  end
  def test_keyed_component_tag_prop_key_and_child_expressions_evaluate_once_in_caller_scope_in_source_order
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(label:, caller_id:, children:)
          <article data-prop={label} data-caller={caller_id} data-own={uid(:card)}>{children}</article>
        end
      end

      def self.trace(log, name, value)
        log << name
        value
      end

      def self.view(log)
        <div>
          <label for={uid(:caller)}>Caller</label>
          <Card label={trace(log, "label", uid(:caller))} key={trace(log, "key", "row")} caller_id={trace(log, "caller", uid(:caller))}><span id={trace(log, "child", uid(:caller))}>x</span></Card>
        </div>
      end
    RBX

    log = []
    fragment = namespace.view(log).markup
    assert_equal %w[label key caller child], log
    caller_id = fragment[/<article[^>]*\bdata-caller="([^"]+)"/, 1]
    refute_nil caller_id, fragment
    assert_equal fragment[/<label for="([^"]+)"/, 1], caller_id
    assert_includes fragment, %(data-prop="#{caller_id}")
    assert_includes fragment, %(<span id="#{caller_id}">x</span>)
    refute_equal caller_id, fragment[/<article[^>]*\bdata-own="([^"]+)"/, 1]
  end
  def test_keyed_component_and_local_tags_with_same_key_at_different_caller_sites_are_distinct
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render
          <p class="module-card" id={uid(:card)}></p>
        end
      end

      def self.local_card
        <p class="local-card" id={uid(:card)}></p>
      end

      def self.view
        <main>
          <Card key="same" />
          <Card key="same" />
          <.LocalCard key="same" />
          <.LocalCard key="same" />
        </main>
      end
    RBX

    ids = namespace.view.markup.scan(/<p class="(?:module|local)-card" id="([^"]+)"><\/p>/).flatten
    assert_equal 4, ids.length, namespace.view.markup
    assert_equal 4, ids.uniq.length, namespace.view.markup
  end
  def test_keyed_component_tag_keeps_prerendered_children_and_props_in_caller_scope
    namespace = evaluate(compile(<<~'RBX'))
      module Card
        def self.render(caption:, children:)
          <article><p id={uid(:slot)}>{caption}</p><i id={uid(:fresh)}></i><div>{children}</div></article>
        end
      end

      def self.label(text)
        <span class="label" id={uid(:label)} data-uid={uid(:label)}>{text}</span>
      end

      def self.view(items)
        caller_label = label("Caller")
        rows = items.map do |item|
          content = label(item[:label])
          caption = label(item[:label] + "-cap")
          <Card key={item[:id]} caption={caption}>{content}</Card>
        end
        <main>
          <div class="caller">{caller_label}</div>
          <ul>{rows}</ul>
        </main>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      caller_id = markup[/<div class="caller"><span class="label" id="([^"]+)" data-uid="[^"]+">Caller<\/span><\/div>/, 1]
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
      [markup, caller_id, rows]
    end

    first_markup, caller_id, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    assert_equal %w[One Two], first.keys, first_markup
    first.each_value do |caption_id, child_id, slot_id, fresh_id|
      assert_equal caller_id, caption_id, first_markup
      assert_equal caller_id, child_id, first_markup
      refute_equal caller_id, slot_id, first_markup
      refute_equal caller_id, fresh_id, first_markup
      refute_equal slot_id, fresh_id, first_markup
    end
    refute_equal first["One"][2], first["Two"][2]
    refute_equal first["One"][3], first["Two"][3]

    _, _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    assert_equal first, reordered

    _, _, changed = extract.call([{ id: 99, label: "One" }])
    assert_equal caller_id, changed["One"][0]
    assert_equal caller_id, changed["One"][1]
    refute_equal first["One"][2], changed["One"][2]
    refute_equal first["One"][3], changed["One"][3]
  end

  def test_component_and_local_tag_prop_expressions_evaluate_in_caller_scope
    fragment = render(<<~'RBX')
      module Field
        def self.render(id:)
          <input id={id} />
        end
      end

      def self.local_field(id:)
        <input id={id} />
      end

      def self.view
        <div>
          <label for={uid(:field)}>Field</label>
          <Field id={uid(:field)} />
          <.LocalField id={uid(:field)} />
        </div>
      end
    RBX

    label_for = fragment.markup[/<label for="([^"]+)"/, 1]
    ids = fragment.markup.scan(/<input id="([^"]+)"/).flatten
    assert_equal [label_for, label_for], ids
  end
end
