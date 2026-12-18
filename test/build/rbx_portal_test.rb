# frozen_string_literal: true

require_relative "rbx_scope_test_helper"
require_relative "../client_test_helper"

class RBXPortalTest < Minitest::Test
  include RBXScopeTestHelper
  include FacetClientTestHelper

  private

  def compile_client(source, client: "modal", path: "modal.client.rbx", **options)
    RBX.new(source, path).compile(client: client, **options).server_source
  end

  def portal_templates(markup)
    markup.scan(/<template\b[^>]*><\/template>/).map do |element|
      attributes = {}
      element.scan(/\s+([a-z0-9-]+)="([^"]*)"/) do |name, value|
        attributes[name] = CGI.unescapeHTML(value)
      end
      attributes
    end
  end

  public

  def test_portal_dispatches_through_the_builtin_registry
    assert RBX.new("", "modal.client.rbx").send(:builtin_handler, "Portal")
  end

  def test_portal_fragment_contains_trusted_markup_string_part
    fragment = HTML.portal("modal.client.rbx:1", nil) { "Hi" }

    assert_equal 1, fragment.parts.length
    assert_instance_of String, fragment.parts.first
    assert_equal fragment.markup, fragment.parts.first
  end

  def test_keyed_portal_template_keeps_key_marker
    source = <<~RBX
      class Modal
        def slot
          <Portal to=".slot">Hi</Portal>
        end

        def render
          <main><.Slot key="card" /></main>
        end
      end
    RBX

    markup = evaluate(compile_client(source)).const_get(:Modal).render.markup
    template = markup[/<template\b[^>]*>/]

    assert_includes template, 'data-ruby-key="card"'
    refute_includes template, 'data-ruby-key="card" data-ruby-key'
  end

  def test_rejects_portal_in_server_views_with_source_location
    error = assert_raises(RuntimeError) do
      compile("def self.view\n  <div><Portal>Hi</Portal></div>\nend\n")
    end

    assert_match(/\Afixture\.rbx:2: Portal is only allowed in client components/, error.message)
  end

  def test_rejects_portal_in_mail_views_with_source_location
    source = <<~RBX
      module WelcomeMail
        def self.render
          <Portal>Hi</Portal>
        end
      end
    RBX

    error = assert_raises(RuntimeError) { RBX.new(source, "mail.rbx").compile(mail: :template) }

    assert_match(/\Amail\.rbx:3: Portal is only allowed in client components/, error.message)
  end

  def test_rejects_portal_in_server_module_component_files_with_source_location
    source = <<~RBX
      module Card
        def self.render
          <Portal>Hi</Portal>
        end
      end
    RBX

    error = assert_raises(RuntimeError) { compile(source) }

    assert_match(/\Afixture\.rbx:3: Portal is only allowed in client components/, error.message)
  end

  def test_rejects_portal_in_server_local_helpers_with_source_location
    source = <<~RBX
      def self.slot
        <Portal>Hi</Portal>
      end
    RBX

    error = assert_raises(RuntimeError) { compile(source) }

    assert_match(/\Afixture\.rbx:2: Portal is only allowed in client components/, error.message)
  end

  def test_rejects_self_closing_portal_with_source_location
    source = <<~RBX
      class Modal
        def render
          <Portal />
        end
      end
    RBX

    error = assert_raises(RuntimeError) { RBX.new(source, "modal.client.rbx").compile(client: "modal") }

    assert_match(/\Amodal\.client\.rbx:3: Portal must be paired with a closing tag/, error.message)
  end

  def test_rejects_portal_key_and_extra_props_with_source_location
    ["key={:x}", "KEY={:x}", "data={1}"].each do |attribute|
      source = <<~RBX
        class Modal
          def render
            <Portal #{attribute}>Hi</Portal>
          end
        end
      RBX

      error = assert_raises(RuntimeError) { RBX.new(source, "modal.client.rbx").compile(client: "modal") }

      assert_match(/\Amodal\.client\.rbx:3: Portal does not accept #{Regexp.escape(attribute.split('=').first)}/, error.message)
    end
  end

  def test_rejects_reserved_data_ruby_key_on_portal_with_source_location
    source = <<~RBX
      class Modal
        def render
          <Portal data-ruby-key={:x}>Hi</Portal>
        end
      end
    RBX

    error = assert_raises(RuntimeError) { RBX.new(source, "modal.client.rbx").compile(client: "modal") }

    assert_match(/\Amodal\.client\.rbx:3: data-ruby-key is reserved/, error.message)
  end

  def test_allows_portal_in_local_helpers_of_client_files
    source = <<~RBX
      class Modal
        def slot
          <Portal>Hi</Portal>
        end

        def render
          <div><.Slot /></div>
        end
      end
    RBX

    namespace = evaluate(compile_client(source))
    markup = namespace.const_get(:Modal).render.markup

    assert_equal 1, portal_templates(markup).length, markup
    assert_equal "Hi", portal_templates(markup).first["data-ruby-portal-content"]
  end

  def test_compiles_portal_targets_into_inert_template_placeholders
    source = <<~RBX
      class Modal
        def render
          <div>
            <Portal><span id={uid(:content)}>Default</span></Portal>
            <Portal to={nil}>Explicit nil</Portal>
            <Portal to=".modal-target">Selector</Portal>
          </div>
        end
      end
    RBX

    namespace = evaluate(compile_client(source))
    markup = namespace.const_get(:Modal).render.markup
    templates = portal_templates(markup)

    assert_equal 3, templates.length, markup
    refute_includes markup, "<span", markup
    refute templates.any? { |template| template.key?("data-ruby-portal-development") }
    scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
    refute_nil scope, markup
    templates.each { |template| assert_equal scope, template["data-ruby-portal-owner"] }

    default, explicit_nil, selector = templates
    assert_equal "body", default["data-ruby-portal-kind"]
    refute default.key?("data-ruby-portal-target")
    assert_match(/\A_/, default["data-ruby-portal"])
    assert_match(/\A<span id="[^"]+">Default<\/span>\z/, default["data-ruby-portal-content"])

    assert_equal "body", explicit_nil["data-ruby-portal-kind"]
    refute explicit_nil.key?("data-ruby-portal-target")
    assert_equal "Explicit nil", explicit_nil["data-ruby-portal-content"]

    assert_equal "selector", selector["data-ruby-portal-kind"]
    assert_equal ".modal-target", selector["data-ruby-portal-target"]
    assert_equal "Selector", selector["data-ruby-portal-content"]
  end

  def test_portal_symbol_target_uses_enclosing_scope_and_content_uses_portal_scope
    source = <<~RBX
      class Modal
        def render
          <div>
            <label id={uid(:target)}>Target</label>
            <Portal to={:target}><span id={uid(:target)}>One</span></Portal>
            <Portal to={:target}><span id={uid(:target)}>Two</span></Portal>
          </div>
        end
      end
    RBX

    namespace = evaluate(compile_client(source))
    markup = namespace.const_get(:Modal).render.markup
    target_id = markup[/<label id="([^"]+)">Target<\/label>/, 1]
    templates = portal_templates(markup)

    assert_equal 2, templates.length, markup
    assert_equal [target_id, target_id], templates.map { |template| template["data-ruby-portal-target"] }
    assert_equal %w[id id], templates.map { |template| template["data-ruby-portal-kind"] }

    content_ids = templates.map do |template|
      assert template["data-ruby-portal-content"].start_with?('<span id="rbx' + template["data-ruby-portal"] + "__")
      template["data-ruby-portal-content"][/<span id="([^"]+)"/, 1]
    end
    refute_equal target_id, content_ids[0]
    refute_equal target_id, content_ids[1]
    refute_equal content_ids[0], content_ids[1]
  end

  def test_portal_evaluates_to_before_entering_content_scope
    source = <<~RBX
      class Modal
        def render
          <div>
            <label id={uid(:target)}>Target</label>
            <Portal to={record_uid}><span id={uid(:target)}>Content</span></Portal>
          </div>
        end

        def record_uid
          @seen = uid(:target)
        end
      end
    RBX

    namespace = evaluate(compile_client(source))
    modal = namespace.const_get(:Modal)
    markup = modal.render.markup
    template = portal_templates(markup).first
    target_id = markup[/<label id="([^"]+)">Target<\/label>/, 1]

    assert_equal target_id, template["data-ruby-portal-target"]
    refute_equal target_id, template["data-ruby-portal-content"][/<span id="([^"]+)"/, 1]
  end

  def test_portal_invalid_to_values_raise_at_render_time_with_expectation
    {
      '123' => "123",
      'true' => "true",
      '[]' => "[]",
      '""' => '""'
    }.each do |expression, shown|
      source = <<~RBX
        class Modal
          def render
            <div><Portal to={#{expression}}>Content</Portal></div>
          end
        end
      RBX

      compiled = compile_client(source)
      namespace = evaluate(compiled)
      modal = namespace.const_get(:Modal)
      error = assert_raises(ArgumentError) { modal.render }

      assert_includes error.message, "CSS selector String, Symbol, or nil"
      assert_includes error.message, shown
    end
  end

  def test_portal_preserves_whitespace_pre_expressions_and_nested_portals
    source = <<~'RBX'
      class Modal
        def render
          <div><pre><Portal>  a  b </Portal></pre><Portal>before <b>{'<&'}</b> after</Portal><Portal to=".outer"><Portal to=".inner"><i>Nested</i></Portal></Portal></div>
        end
      end
    RBX

    namespace = evaluate(compile_client(source))
    templates = portal_templates(namespace.const_get(:Modal).render.markup)

    assert_equal 3, templates.length
    assert_equal "  a  b ", templates[0]["data-ruby-portal-content"]
    assert_equal "before <b>&lt;&amp;</b> after", templates[1]["data-ruby-portal-content"]

    outer = templates[2]
    assert_equal ".outer", outer["data-ruby-portal-target"]
    assert_includes outer["data-ruby-portal-content"], "<template "
    inner = portal_templates(outer["data-ruby-portal-content"]).first
    refute_nil inner, outer["data-ruby-portal-content"]
    assert_equal ".inner", inner["data-ruby-portal-target"]
    assert_equal "<i>Nested</i>", inner["data-ruby-portal-content"]
  end

  def test_portal_records_development_flag_only_in_development_builds
    source = <<~RBX
      class Modal
        def render
          <div><Portal>Content</Portal></div>
        end
      end
    RBX

    compiled = RBX.new(source, "modal.client.rbx").compile(client: "modal", development: true).server_source
    namespace = evaluate(compiled)
    template = portal_templates(namespace.const_get(:Modal).render.markup).first

    assert_equal "true", template["data-ruby-portal-development"]
  end

  def test_portal_content_scopes_are_unkeyed_and_distinct_for_repeated_occurrences
    namespace = evaluate(compile_client(<<~'RBX'))
      class Modal
        def slot(label)
          <Portal to=".target"><span id={uid(:field)}>{label}</span></Portal>
        end

        def render
          <div>{["A", "B"].map { |label| slot(label) }}</div>
        end
      end
    RBX

    markup = namespace.const_get(:Modal).render.markup
    templates = portal_templates(markup)

    assert_equal 2, templates.length, markup
    keys = templates.map { |template| template["data-ruby-portal"] }
    refute_equal keys[0], keys[1]
    keys.each { |key| refute_match(/_k[0-9a-f]{16}v/, key) }
    contents = templates.map { |template| template["data-ruby-portal-content"] }
    assert_includes contents[0], ">A<"
    assert_includes contents[1], ">B<"
    ids = contents.map { |content| content[/<span id="([^"]+)"/, 1] }
    refute_equal ids[0], ids[1]
  end

  def test_portal_scopes_follow_keyed_sections_across_reorders
    namespace = evaluate(compile_client(<<~'RBX'))
      class Modal
        def section(item)
          <section key={item[:id]}><Portal to={:target}><span id={uid(:field)}>{item[:label]}</span></Portal></section>
        end

        def render(items:)
          <div>{items.map { |item| section(item) }}</div>
        end
      end
    RBX

    extract = lambda do |items|
      markup = namespace.const_get(:Modal).render(items: items).markup
      markup.scan(/<section\b[^>]*>(.*?)<\/section>/m).to_h do |body,|
        template = portal_templates(body).first
        label = template["data-ruby-portal-content"][/>([^<]+)<\/span>/, 1]
        [label, [
          template["data-ruby-portal"],
          template["data-ruby-portal-target"],
          template["data-ruby-portal-content"][/\A<span id="([^"]+)"/, 1]
        ]]
      end
    end

    first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])

    assert_equal first, reordered
    assert_equal %w[One Two], first.keys
    refute_equal first["One"][0], first["Two"][0]
    refute_equal first["One"][1], first["Two"][1]
    refute_equal first["One"][2], first["Two"][2]
    first.each_value do |key, target, content_id|
      assert content_id.start_with?("rbx#{key}__")
      refute_equal target, content_id
    end
  end

  def test_nested_client_components_in_portal_content_serialize_as_full_client_roots
    badge = <<~RBX
      class Badge
        def render
          <b id={uid(:badge)} data-uid={uid(:badge)}>Badge</b>
        end
      end
    RBX
    modal = <<~RBX
      class Modal
        def render
          <div><Portal to=".target"><Badge /></Portal></div>
        end
      end
    RBX

    namespace = Module.new
    namespace.module_eval(compile_client(badge, client: "badge", path: "badge.client.rbx"), "badge.client.rbx", 1)
    namespace.module_eval(compile_client(modal), "modal.client.rbx", 1)
    markup = namespace.const_get(:Modal).render.markup
    template = portal_templates(markup).first
    content = template.fetch("data-ruby-portal-content")

    assert_includes content, "data-ruby-scope="
    assert_includes content, "data-ruby-props="
    assert_match(/<b\b[^>]*data-ruby-props=/, content)
    assert_match(/<b\b[^>]*\bid="([^"]+)"/, content)
    assert_includes content, "Badge"
  end

  def test_client_component_portal_children_serialize_through_client_tree_records
    badge = <<~RBX
      class Badge
        def render
          <b id={uid(:badge)}>Badge</b>
        end
      end
    RBX
    wrapper = <<~RBX
      class Wrapper
        def render(children:)
          <section>{children}</section>
        end
      end
    RBX
    modal = <<~RBX
      class Modal
        def render
          <div><Wrapper><Portal to=".slot">Outside</Portal></Wrapper></div>
        end
      end
    RBX

    namespace = Module.new
    namespace.module_eval(compile_client(badge, client: "badge", path: "badge.client.rbx"), "badge.client.rbx", 1)
    namespace.module_eval(compile_client(wrapper, client: "wrapper", path: "wrapper.client.rbx"), "wrapper.client.rbx", 1)
    namespace.module_eval(compile_client(modal), "modal.client.rbx", 1)
    markup = namespace.const_get(:Modal).render.markup
    template = portal_templates(markup).first

    refute_nil template, markup
    assert_equal ".slot", template["data-ruby-portal-target"]
    assert_equal "Outside", template["data-ruby-portal-content"]
    modal_scope = markup[/<div\b[^>]*\bdata-ruby-scope="([^"]+)"/, 1]
    refute_nil modal_scope, markup
    assert_equal modal_scope, template["data-ruby-portal-owner"]
  end

  def test_nested_client_component_portal_owner_is_its_own_scope
    child = <<~RBX
      class Child
        def render
          <section><Portal to=".child">Child</Portal></section>
        end
      end
    RBX
    parent = <<~RBX
      class Parent
        def render
          <div><Child /></div>
        end
      end
    RBX

    namespace = Module.new
    namespace.module_eval(compile_client(child, client: "child", path: "child.client.rbx"), "child.client.rbx", 1)
    namespace.module_eval(compile_client(parent, client: "parent", path: "parent.client.rbx"), "parent.client.rbx", 1)
    markup = namespace.const_get(:Parent).render.markup
    parent_scope = markup[/<div\b[^>]*\bdata-ruby-scope="([^"]+)"/, 1]
    child_scope = markup[/<section\b[^>]*\bdata-ruby-scope="([^"]+)"/, 1]
    template = portal_templates(markup).first

    refute_nil parent_scope, markup
    refute_nil child_scope, markup
    refute_nil template, markup
    refute_equal parent_scope, child_scope
    assert_equal child_scope, template["data-ruby-portal-owner"]
  end

  def test_portal_in_local_helper_owner_is_component_root_and_keeps_helper_scope
    source = <<~RBX
      class Modal
        def slot
          <section>
            <label id={uid(:target)}>Target</label>
            <Portal to={:target}><span id={uid(:target)}>Hi</span></Portal>
          </section>
        end

        def render
          <div><.Slot /></div>
        end
      end
    RBX

    markup = evaluate(compile_client(source)).const_get(:Modal).render.markup
    scope = markup[/<div\b[^>]*\bdata-ruby-scope="([^"]+)"/, 1]
    label_id = markup[/<label id="([^"]+)"/, 1]
    template = portal_templates(markup).first

    refute_nil scope, markup
    refute_nil label_id, markup
    refute_nil template, markup
    assert_equal scope, template["data-ruby-portal-owner"]
    assert_equal label_id, template["data-ruby-portal-target"]
    key = template["data-ruby-portal"]
    refute_equal scope, key
    assert key.start_with?("#{scope}_"), key
    content_id = template["data-ruby-portal-content"][/<span id="([^"]+)"/, 1]
    assert content_id.start_with?("rbx#{key}__"), content_id
    refute_equal label_id, content_id
  end

  def test_portal_in_keyed_element_owner_is_component_root_and_keeps_keyed_scope
    source = <<~RBX
      class Modal
        def section(item)
          <section key={item[:id]}>
            <label id={uid(:target)}>Target</label>
            <Portal to={:target}><span id={uid(:field)}>{item[:label]}</span></Portal>
          </section>
        end

        def render(items:)
          <div>{items.map { |item| section(item) }}</div>
        end
      end
    RBX

    namespace = evaluate(compile_client(source))
    modal = namespace.const_get(:Modal)
    extract = lambda do |items|
      markup = modal.render(items: items).markup
      scope = markup[/<div\b[^>]*\bdata-ruby-scope="([^"]+)"/, 1]
      sections = markup.scan(/<section\b[^>]*>(.*?)<\/section>/m).to_h do |body,|
        template = portal_templates(body).first
        label = template["data-ruby-portal-content"][/>([^<]+)<\/span>/, 1]
        target_id = body[/<label id="([^"]+)"/, 1]
        [label, { template: template, scope: scope, target_id: target_id }]
      end
      [scope, sections]
    end

    scope, first = extract.call([{ id: 1, label: "One" }, { id: 2, label: "Two" }])
    reordered_scope, reordered = extract.call([{ id: 2, label: "Two" }, { id: 1, label: "One" }])

    refute_nil scope
    assert_equal scope, reordered_scope
    assert_equal %w[One Two], first.keys
    assert_equal first.transform_values { |entry| entry[:template] },
                 reordered.transform_values { |entry| entry[:template] }
    first.each_value do |entry|
      template = entry[:template]
      key = template["data-ruby-portal"]
      assert_equal scope, template["data-ruby-portal-owner"]
      assert_equal entry[:target_id], template["data-ruby-portal-target"]
      assert_match(/_k[0-9a-f]{16}v[0-9a-z]+/, key)
      assert key.start_with?(scope), key
      content_id = template["data-ruby-portal-content"][/\A<span id="([^"]+)"/, 1]
      assert content_id.start_with?("rbx#{key}__"), content_id
    end
  end

  def test_nested_client_component_portals_use_their_own_roots_and_restore_outer_owner
    child = <<~RBX
      class Child
        def slot
          <Portal to=".child-helper">Child helper</Portal>
        end

        def render
          <section><Portal to=".child">Child</Portal><.Slot /></section>
        end
      end
    RBX
    parent = <<~RBX
      class Parent
        def render
          <div><Portal to=".outer-before">Before</Portal><Child /><Portal to=".outer-after">After</Portal></div>
        end
      end
    RBX

    namespace = Module.new
    namespace.module_eval(compile_client(child, client: "child", path: "child.client.rbx"), "child.client.rbx", 1)
    namespace.module_eval(compile_client(parent, client: "parent", path: "parent.client.rbx"), "parent.client.rbx", 1)
    markup = namespace.const_get(:Parent).render.markup
    parent_scope = markup[/<div\b[^>]*\bdata-ruby-scope="([^"]+)"/, 1]
    child_scope = markup[/<section\b[^>]*\bdata-ruby-scope="([^"]+)"/, 1]
    by_target = portal_templates(markup).to_h { |template| [template["data-ruby-portal-target"], template] }

    refute_nil parent_scope, markup
    refute_nil child_scope, markup
    refute_equal parent_scope, child_scope
    assert_equal parent_scope, by_target.fetch(".outer-before")["data-ruby-portal-owner"]
    assert_equal parent_scope, by_target.fetch(".outer-after")["data-ruby-portal-owner"]
    assert_equal child_scope, by_target.fetch(".child")["data-ruby-portal-owner"]
    assert_equal child_scope, by_target.fetch(".child-helper")["data-ruby-portal-owner"]
    child_helper_key = by_target.fetch(".child-helper")["data-ruby-portal"]
    assert child_helper_key.start_with?("#{child_scope}_"), child_helper_key
    refute_equal child_scope, child_helper_key
  end

  def test_client_component_portal_children_with_nested_component_records_include_portal_markup
    badge = <<~RBX
      class Badge
        def render
          <b id={uid(:badge)}>Badge</b>
        end
      end
    RBX
    slot = <<~RBX
      class Slot
        def render(children:)
          <aside>{children}</aside>
        end
      end
    RBX
    modal = <<~RBX
      class Modal
        def render
          <div><Slot><Portal to=".slot">Inside</Portal><Badge /></Slot></div>
        end
      end
    RBX

    namespace = Module.new
    namespace.module_eval(compile_client(badge, client: "badge", path: "badge.client.rbx"), "badge.client.rbx", 1)
    namespace.module_eval(compile_client(slot, client: "slot", path: "slot.client.rbx"), "slot.client.rbx", 1)
    namespace.module_eval(compile_client(modal), "modal.client.rbx", 1)
    markup = namespace.const_get(:Modal).render.markup
    template = portal_templates(markup).first

    refute_nil template, markup
    assert_equal "Inside", template["data-ruby-portal-content"]
    tree = JSON.parse(CGI.unescapeHTML(markup[/\bdata-ruby-tree="([^"]+)"/, 1]))
    assert tree.fetch("records").any? { |record| record.fetch("props").include?("badge") || record.fetch("opening").include?("<b") },
           markup
  end

  def test_client_component_portal_placeholders_match_browser_render_scope
    source = <<~RBX
      class Modal
        def render
          <div><Portal to={:target}><span id={uid(:field)} data-uid={uid(:field)}>Hi</span></Portal></div>
        end
      end
    RBX

    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "modal.client.rbx")
                          .compile(client: "modal", browser_output: File.join(directory, "modal.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "modal.client.rbx", 1)
      markup = namespace.const_get(:Modal).render.markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_template = portal_templates(markup).first

      browser = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
        puts JSON.generate(FacetClient.value(handle))
      RUBY
      browser_template = portal_templates(browser).first

      refute_nil browser_template, browser
      assert_equal scope, server_template["data-ruby-portal-owner"]
      assert_equal server_template, browser_template
    end
  end
end
