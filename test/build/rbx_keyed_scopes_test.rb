require_relative "rbx_scope_test_helper"

class RBXKeyedScopesTest < Minitest::Test
  include RBXScopeTestHelper

  def test_keyed_html_elements_scope_descendants_and_preserve_ids_across_reorders
    namespace = evaluate(compile(<<~'RBX'))
      def self.leaf(label)
        <span id={uid(:leaf)}>{label}</span>
      end

      def self.view(items)
        rows = items.map do |item|
          <li key={item[:id]}><span id={uid(:row)}>{item[:label]}</span>{leaf(item[:label])}</li>
        end
        <ul>{rows}</ul>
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
            <span key="dup" id={uid(:child)} data-uid={uid(:child)}>{item[:label]}-a</span>
            <span key="dup" id={uid(:child)} data-uid={uid(:child)}>{item[:label]}-b</span>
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
        <div class="wrap"><section key="same" id={uid(:panel)} data-uid={uid(:panel)}><span id={uid(:child)}>{label}</span></section></div>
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
          <b id={uid(:leaf)}>{label}</b>
        end
      end

      def self.view(items)
        rows = items.map do |item|
          <section key={item[:id]} id={uid(:panel)}>
            <div><span key="same" id={uid(:child)}>{item[:label]}</span><Leaf key="leaf" label={item[:label]} /></div>
          </section>
        end
        <main>{rows}</main>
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

  def test_keyed_html_own_attributes_and_descendants_use_keyed_scope
    fragment = render(<<~'RBX')
      def self.view
        <div id={uid(:spot)} data-parent-uid={uid(:spot)}><span key="spot" id={uid(:spot)} data-span-uid={uid(:spot)}><b id={uid(:spot)} data-child-uid={uid(:spot)}></b></span></div>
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
        <li key={item[:key]} id={uid(:row)} data-uid={uid(:row)}>{item[:label]}</li>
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

  def test_duplicate_keyed_component_scopes_stay_stable_when_duplicate_status_changes
    namespace = evaluate(compile(<<~'RBX'))
      module Row
        def self.render(label:)
          <p id={uid(:field)}>{label}</p>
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
    assert_equal duplicate["A"], unique["A"]
    assert_equal duplicate["C"], unique["C"]

    _, newly_duplicate = extract.call([
      { key: "dup", label: "A" },
      { key: "unique", label: "C" },
      { key: "unique", label: "D" }
    ])
    assert_equal unique["A"], newly_duplicate["A"]
    assert_equal unique["C"], newly_duplicate["C"]
    refute_equal newly_duplicate["C"], newly_duplicate["D"]
  end

  def test_duplicate_keyed_component_resolution_does_not_shift_unkeyed_occurrences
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

  def test_duplicate_keyed_html_elements_get_distinct_descendant_scopes_and_stable_keyed_ids
    namespace = evaluate(compile(<<~'RBX'))
      module Leaf
        def self.render(text:)
          <b id={uid(:leaf)}>{text}</b>
        end
      end

      def self.row(item)
        <div key={item[:key]} class="wrap"><Leaf text={item[:text]} /><span id={uid(:inner)}>{item[:text]}</span></div>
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
    assert_equal duplicate["A"], unique["A"]
    assert_equal duplicate["C"], unique["C"]

    _, newly_duplicate = extract.call([
      { key: "dup", text: "A" },
      { key: "unique", text: "C" },
      { key: "unique", text: "D" }
    ])
    assert_equal unique["A"], newly_duplicate["A"]
    assert_equal unique["C"], newly_duplicate["C"]
    refute_equal newly_duplicate["C"], newly_duplicate["D"]
  end

  def test_duplicate_keyed_client_components_get_distinct_descendant_scopes
    client = <<~'RBX'
      class KeyedChild
        def render(text:)
          <button id={uid(:field)}>{text}</button>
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
    assert_equal buttons["A"][0], unique_ids["A"]
    assert_includes unique, 'data-ruby-key="dup"'
  end

  def test_duplicate_keyed_component_calls_in_separate_unkeyed_parents_in_one_frame_get_distinct_scopes
    namespace = evaluate(compile(<<~'RBX'))
      module Item
        def self.render(label:)
          <div class="item"><span id={uid(:field)} data-uid={uid(:field)}>{label}</span><label for={uid(:field)} aria-controls={uid(:field)}>x</label></div>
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
            <div key="dup" class="wrap"><span id={uid(:inner)} data-uid={uid(:inner)}>{group[0]}</span></div>
            <div key="dup" class="wrap"><span id={uid(:inner)} data-uid={uid(:inner)}>{group[1]}</span></div>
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

  def test_duplicate_scopes_stay_stable_when_keys_toggle_between_duplicate_and_unique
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

    extract = lambda do |items|
      namespace.view(items).markup.scan(/<p(?: data-ruby-key="[^"]*")? id="([^"]+)">([^<]+)<\/p>/)
               .to_h { |id, label| [label, id] }
    end
    duplicate = extract.call([{ key: "dup", label: "A" }, { key: "dup", label: "B" }])
    unique = extract.call([{ key: "dup", label: "A" }, { key: "other", label: "C" }])
    duplicate_again = extract.call([{ key: "dup", label: "A" }, { key: "dup", label: "B" }])

    assert_equal duplicate, duplicate_again
    assert_equal duplicate["A"], unique["A"]
    refute_equal duplicate["A"], duplicate["B"]
  end

  def test_keyed_html_keeps_prerendered_caller_content_in_caller_scope_and_fresh_markup_in_key_scope
    namespace = evaluate(compile(<<~'RBX'))
      def self.label(text)
        <span class="label" id={uid(:label)} data-uid={uid(:label)}>{text}</span>
      end

      def self.view(items)
        caller_label = label("Caller")
        rows = items.map do |item|
          content = label(item[:label])
          <li key={item[:id]}><i id={uid(:fresh)}></i>{content}</li>
        end
        <main>
          <div class="caller">{caller_label}</div>
          <ul>{rows}</ul>
        </main>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      caller_id = markup[/<div class="caller"><span class="label" id="([^"]+)" data-uid="([^"]+)">Caller<\/span><\/div>/, 1]
      caller_uid = markup[/<div class="caller"><span class="label" id="([^"]+)" data-uid="([^"]+)">Caller<\/span><\/div>/, 2]
      assert_equal caller_id, caller_uid
      rows = markup.scan(
        /<li(?: data-ruby-key="[^"]*")?><i id="([^"]+)"><\/i><span class="label" id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span><\/li>/
      ).to_h do |fresh_id, id, uid, label|
        assert_equal id, uid, label
        [label, [fresh_id, id]]
      end
      [markup, caller_id, rows]
    end

    first_markup, caller_id, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    assert_equal %w[One Two], first.keys, first_markup
    assert_equal caller_id, first["One"][1], first_markup
    assert_equal caller_id, first["Two"][1], first_markup
    refute_equal caller_id, first["One"][0], first_markup
    refute_equal first["One"][0], first["Two"][0], first_markup

    _, _, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])
    assert_equal first, reordered

    _, _, changed = extract.call([{ id: 99, label: "One" }])
    assert_equal caller_id, changed["One"][1]
    refute_equal first["One"][0], changed["One"][0]
  end

  def test_keyed_html_keeps_prerendered_client_mount_in_caller_scope_and_fresh_markup_in_key_scope
    client = <<~'RBX'
      class Badge
        def render(label:)
          <span id={uid(:badge)} data-uid={uid(:badge)}>{label}</span>
        end
      end
    RBX
    page = <<~'RBX'
      def self.badge(label)
        <Badge label={label} />
      end

      def self.view(items)
        content = badge("Same")
        rows = items.map do |item|
          <li key={item[:id]}><i id={uid(:fresh)}></i>{content}</li>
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
      rows = markup.scan(/<li([^>]*)><i id="([^"]+)"><\/i>(.*?)<\/li>/m).map do |_attributes, fresh_id, body|
        label = body[/>([^<]+)<\/span>/, 1]
        [label, [
          fresh_id,
          body[/\bdata-ruby-scope="([^"]+)"/, 1],
          body[/<span[^>]*\bid="([^"]+)"/, 1],
          body[/\bdata-uid="([^"]+)"/, 1]
        ]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: 1 }, { id: 2 }])
    assert_equal %w[Same Same], first.map(&:first), first_markup
    scopes = first.map { |_label, entry| entry[1] }
    ids = first.map { |_label, entry| entry[2] }
    assert_equal 1, scopes.uniq.length, first_markup
    assert_equal 1, ids.uniq.length, first_markup
    first.each do |_label, (fresh_id, scope, id, uid)|
      refute_nil scope, first_markup
      refute_match(/_k[0-9a-f]{16}v/, scope, first_markup)
      refute_equal "badge", id, first_markup
      assert_equal id, uid, first_markup
      refute_nil fresh_id, first_markup
    end
    refute_equal first[0][1][0], first[1][1][0], first_markup

    _, reordered = extract.call([{ id: 2 }, { id: 1 }])
    assert_equal first[1], reordered[0]
    assert_equal first[0], reordered[1]

    _, changed = extract.call([{ id: 99 }])
    assert_equal first[0][1][1], changed[0][1][1]
    assert_equal first[0][1][2], changed[0][1][2]
    refute_equal first[0][1][0], changed[0][1][0]
  end

  def test_reused_prerendered_client_fragment_under_keyed_siblings_keeps_caller_scope_without_cross_key_mutation
    client = <<~'RBX'
      class SharedCard
        def render(caption:, children:)
          <article id={uid(:card)} data-uid={uid(:card)} data-caption={caption}>{children}</article>
        end
      end
    RBX
    page = <<~'RBX'
      def self.label(text)
        <span id={uid(:label)} data-uid={uid(:label)}>{text}</span>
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
    assert_equal first["a"], first["b"], first_markup
    first.each_value do |entry|
      refute_nil entry[:scope], first_markup
      refute_match(/_k[0-9a-f]{16}v/, entry[:scope], first_markup)
      refute_nil entry[:props], first_markup
      refute_nil entry[:card_id], first_markup
      assert_equal entry[:card_id], entry[:card_uid], first_markup
      refute_nil entry[:child_id], first_markup
      assert_equal entry[:child_id], entry[:child_uid], first_markup
    end

    _, reordered = extract.call(%i[b a])
    assert_equal first["a"], reordered["a"]
    assert_equal first["b"], reordered["b"]

    _, changed = extract.call(%i[a c])
    assert_equal first["a"], changed["a"]
    assert_equal first["a"], changed["c"]

    duplicate_markup = namespace.view(%i[dup dup]).markup
    refute_includes duplicate_markup, 'data-ruby-key="dup"'
    duplicate_sections = duplicate_markup.scan(/<section\b[^>]*>(.*?)<\/section>/m).flatten.map do |body|
      parse_body.call(body)
    end
    assert_equal 2, duplicate_sections.length, duplicate_markup
    assert_equal [first["a"], first["a"]], duplicate_sections, duplicate_markup
  end

  def test_duplicate_keyed_html_updates_fresh_descendants_and_keeps_prerendered_content_in_caller_scope
    namespace = evaluate(compile(<<~'RBX'))
      def self.label(text)
        <span class="label" id={uid(:label)} data-uid={uid(:label)}>{text}</span>
      end

      def self.view(items)
        caller_label = label("Caller")
        rows = items.map do |item|
          content = label(item[:text])
          <div key={item[:key]} class="wrap"><b id={uid(:fresh)} data-uid={uid(:fresh)}></b>{content}</div>
        end
        <section><div class="caller">{caller_label}</div>{rows}</section>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      caller_id = markup[/<div class="caller"><span class="label" id="([^"]+)" data-uid="[^"]+">Caller<\/span><\/div>/, 1]
      rows = markup.scan(
        /<div([^>]*)><b id="([^"]+)" data-uid="([^"]+)"><\/b><span class="label" id="([^"]+)" data-uid="([^"]+)">([^<]+)<\/span><\/div>/
      ).to_h do |attributes, fresh_id, fresh_uid, id, uid, text|
        assert_equal fresh_id, fresh_uid, text
        assert_equal id, uid, text
        assert_equal caller_id, id, text
        [text, [fresh_id, attributes]]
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
    assert_equal duplicate["A"][0], unique["A"][0]
    assert_equal duplicate["C"][0], unique["C"][0]

    _, newly_duplicate = extract.call([
      { key: "dup", text: "A" },
      { key: "unique", text: "C" },
      { key: "unique", text: "D" }
    ])
    assert_equal unique["A"][0], newly_duplicate["A"][0]
    assert_equal unique["C"][0], newly_duplicate["C"][0]
    refute_equal newly_duplicate["C"][0], newly_duplicate["D"][0]
  end

  def test_keyed_html_keeps_prerendered_nested_keyed_content_in_its_own_scope
    namespace = evaluate(compile(<<~'RBX'))
      def self.badge(key, label)
        <span key={key} id={uid(:badge)} data-uid={uid(:badge)}>{label}</span>
      end

      def self.view(items)
        content = badge("sub", "One")
        rows = items.map do |item|
          <div key={item[:id]}><i id={uid(:fresh)}></i>{content}</div>
        end
        <section>{rows}</section>
      end
    RBX

    extract = lambda do |items|
      markup = namespace.view(items).markup
      rows = markup.scan(/<div[^>]*\bdata-ruby-key="([^"]*)"[^>]*><i id="([^"]+)"><\/i>(<span[^>]*>One<\/span>)<\/div>/).to_h do |key, fresh_id, span|
        id = span[/\bid="([^"]+)"/, 1]
        uid = span[/\bdata-uid="([^"]+)"/, 1]
        assert_equal id, uid, key
        [key, [fresh_id, id]]
      end
      [markup, rows]
    end

    first_markup, first = extract.call([{ id: "row1" }, { id: "row2" }])
    assert_equal %w[row1 row2], first.keys, first_markup
    assert_equal first["row1"][1], first["row2"][1], first_markup
    refute_equal first["row1"][0], first["row2"][0], first_markup

    _, reordered = extract.call([{ id: "row2" }, { id: "row1" }])
    assert_equal first["row1"], reordered["row1"]
    assert_equal first["row2"], reordered["row2"]

    _, changed = extract.call([{ id: "row3" }])
    assert_equal first["row1"][1], changed["row3"][1]
    refute_equal first["row1"][0], changed["row3"][0]
  end

  def test_reusing_same_prerendered_keyed_value_as_duplicate_siblings_keeps_created_scope_ids
    namespace = evaluate(compile(<<~'RBX'))
      def self.row(label)
        <span key="dup" id={uid(:row)} data-uid={uid(:row)}>{label}</span>
      end

      def self.view
        shared = row("A")
        <section>{shared}{shared}</section>
      end
    RBX

    fragment = namespace.view
    markup = fragment.markup
    rows = markup.scan(/<span([^>]*)>([^<]+)<\/span>/)
    assert_equal 2, rows.length, markup
    assert_equal %w[A A], rows.map(&:last), markup
    ids = rows.map { |attributes,| attributes[/\bid="([^"]+)"/, 1] }
    uids = rows.map { |attributes,| attributes[/\bdata-uid="([^"]+)"/, 1] }
    assert_equal ids, uids, markup
    assert_equal 1, ids.uniq.length, markup
    rows.each do |attributes, _label|
      refute_includes attributes, 'data-ruby-key="dup"', markup
    end
    assert_equal markup, fragment.markup
  end

  def test_reusing_keyed_sibling_array_across_unkeyed_parent_groups_keeps_created_scope_ids
    namespace = evaluate(compile(<<~'RBX'))
      def self.row(label)
        <span key="dup" id={uid(:row)} data-uid={uid(:row)}>{label}</span>
      end

      def self.view
        rows = [row("A"), row("B")]
        <main><section>{rows}</section><section>{rows}</section></main>
      end
    RBX

    markup = namespace.view.markup
    sections = markup.scan(/<section>(.*?)<\/section>/m).map(&:first).map do |body|
      body.scan(/<span([^>]*)>([^<]+)<\/span>/)
    end
    assert_equal 2, sections.length, markup
    assert_equal %w[A B], sections[0].map(&:last), markup
    assert_equal %w[A B], sections[1].map(&:last), markup
    ids = sections.flatten(1).map { |attributes,| attributes[/\bid="([^"]+)"/, 1] }
    uids = sections.flatten(1).map { |attributes,| attributes[/\bdata-uid="([^"]+)"/, 1] }
    assert_equal ids, uids, markup
    assert_equal 2, ids.uniq.length, markup
    assert_equal sections[0].map { |attributes,| attributes[/\bid="([^"]+)"/, 1] },
                 sections[1].map { |attributes,| attributes[/\bid="([^"]+)"/, 1] }, markup
  end

  def test_reusing_keyed_sibling_array_across_keyed_parent_groups_keeps_created_scope_ids
    namespace = evaluate(compile(<<~'RBX'))
      def self.row(label)
        <span key="dup" id={uid(:row)} data-uid={uid(:row)}>{label}</span>
      end

      def self.view
        rows = [row("A"), row("B")]
        <main><section key="first">{rows}</section><section key="second">{rows}</section></main>
      end
    RBX

    markup = namespace.view.markup
    sections = markup.scan(/<section[^>]*>(.*?)<\/section>/m).map(&:first).map do |body|
      body.scan(/<span([^>]*)>([^<]+)<\/span>/)
    end
    assert_equal 2, sections.length, markup
    assert_equal %w[A B], sections[0].map(&:last), markup
    assert_equal %w[A B], sections[1].map(&:last), markup
    ids = sections.flatten(1).map { |attributes,| attributes[/\bid="([^"]+)"/, 1] }
    uids = sections.flatten(1).map { |attributes,| attributes[/\bdata-uid="([^"]+)"/, 1] }
    assert_equal ids, uids, markup
    assert_equal 2, ids.uniq.length, markup
    assert_equal sections[0].map { |attributes,| attributes[/\bid="([^"]+)"/, 1] },
                 sections[1].map { |attributes,| attributes[/\bid="([^"]+)"/, 1] }, markup
  end

  def test_literal_text_resembling_scope_placeholders_stays_literal
    fragment = render(<<~'RBX')
      def self.view
        <div id={uid(:field)} data-uid={uid(:field)}>__facet_scoped_id_0__ __facet_scoped_path_0__</div>
      end
    RBX

    markup = fragment.markup
    assert_includes markup, ">__facet_scoped_id_0__ __facet_scoped_path_0__</div>", markup

    plain = render(<<~'RBX')
      def self.view
        <p title="__facet_scoped_id_0__">__facet_scoped_path_0__</p>
      end
    RBX
    assert_equal '<p title="__facet_scoped_id_0__">__facet_scoped_path_0__</p>', plain.markup
  end

  def test_repeated_renders_and_markup_calls_are_idempotent
    namespace = evaluate(compile(<<~'RBX'))
      def self.view(text)
        <div id={uid(:field)} data-uid={uid(:field)} data-path={::HTML::Scope.current_path}>{text}</div>
      end
    RBX

    fragment = namespace.view("one")
    first = fragment.markup
    assert_equal first, fragment.markup
    assert_equal namespace.view("one").markup, first

    20.times { namespace.view("x").markup }
    assert_equal first, fragment.markup
  end

  def test_reusing_keyed_value_with_client_mount_as_duplicate_siblings_keeps_created_mount_scopes
    client = <<~'RBX'
      class SharedButton
        def render(label:)
          <button id={uid(:btn)} data-uid={uid(:btn)}>{label}</button>
        end
      end
    RBX
    page = <<~'RBX'
      def self.row(label)
        <div key="dup"><SharedButton label={label} /></div>
      end

      def self.view
        shared = row("A")
        <section>{shared}{shared}</section>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(client, "shared_button.client.rbx").compile(client: "shared_button").server_source,
                          "shared_button.client.rbx", 1)
    namespace.module_eval(compile(page), "fixture.rbx", 1)

    markup = namespace.view.markup
    buttons = markup.scan(/<button([^>]*)>([^<]+)<\/button>/)
    assert_equal 2, buttons.length, markup
    assert_equal %w[A A], buttons.map(&:last), markup
    ids = buttons.map { |attributes,| attributes[/\bid="([^"]+)"/, 1] }
    uids = buttons.map { |attributes,| attributes[/\bdata-uid="([^"]+)"/, 1] }
    scopes = buttons.map { |attributes,| attributes[/\bdata-ruby-scope="([^"]+)"/, 1] }
    assert_equal ids, uids, markup
    assert_equal 1, ids.uniq.length, markup
    assert_equal 1, scopes.uniq.length, markup
    refute_includes markup, 'data-ruby-key="dup"'
  end
end
