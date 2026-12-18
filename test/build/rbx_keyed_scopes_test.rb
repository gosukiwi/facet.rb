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
  def test_keyed_html_key_expression_evaluates_once_in_caller_scope
    namespace = evaluate(compile(<<~'RBX'))
      def self.trace(log, name, value)
        log << name
        value
      end

      def self.view(log)
        <div>
          <label for={uid(:caller)}>Caller</label>
          <span key={trace(log, "key", uid(:caller))} id={uid(:inner)} data-key-value={uid(:caller)}>x</span>
        </div>
      end
    RBX

    log = []
    markup = namespace.view(log).markup
    assert_equal ["key"], log
    caller_id = markup[/<label for="([^"]+)"/, 1]
    span = markup[/<span[^>]*>/]
    assert_includes span, %(data-ruby-key="#{caller_id}")
    refute_equal caller_id, span[/\bid="([^"]+)"/, 1]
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
end
