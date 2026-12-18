# frozen_string_literal: true

require_relative "client_test_helper"

class ClientPortalTest < Minitest::Test
  include FacetClientTestHelper

  private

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

  def test_portal_content_scoped_ids_match_browser_and_stay_stable_across_updates
    source = <<~'RBX'
      class PortalCounter
        def initialize(value = 0)
          @value = value
        end

        def increment
          @value += 1
        end

        def render
          <div>
            <button on_click={:increment}>+</button>
            <Portal><span id={uid(:field)} data-uid={uid(:field)}>{@value}</span></Portal>
          </div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "portal_counter.client.rbx")
                          .compile(client: "portal_counter", browser_output: File.join(directory, "portal_counter.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "portal_counter.client.rbx", 1)
      markup = namespace.const_get(:PortalCounter).render(value: 0).markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      server_template = portal_templates(markup).first
      refute_nil server_template, markup
      assert_equal "body", server_template["data-ruby-portal-kind"]
      refute server_template.key?("data-ruby-portal-target")
      refute server_template.key?("data-ruby-portal-development")
      server_content_id = server_template["data-ruby-portal-content"][/<span\b[^>]*\bid="([^"]+)"/, 1]
      refute_nil server_content_id
      refute_equal "field", server_content_id

      initial, updated = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
        initial = FacetClient.value(handle)
        payload = {"type" => "click", "handler" => "increment", "value" => "", "checked" => false, "key" => ""}
        updated = JSON.parse(FacetClient.update(handle, JSON.generate(payload))).fetch("markup")
        puts JSON.generate([initial, updated])
      RUBY

      browser_template = portal_templates(initial).first
      assert_equal server_template, browser_template
      assert_includes browser_template["data-ruby-portal-content"], %(id="#{server_content_id}")
      updated_template = portal_templates(updated).first
      refute_nil updated_template, updated
      assert_equal browser_template["data-ruby-portal"], updated_template["data-ruby-portal"]
      assert_equal server_content_id, updated_template["data-ruby-portal-content"][/<span\b[^>]*\bid="([^"]+)"/, 1]
      assert_includes updated_template["data-ruby-portal-content"], ">1</span>"
    end
  end

  def test_symbol_target_and_nested_portal_contents_match_browser_updates
    source = <<~'RBX'
      class NestedPortalCounter
        def initialize(value = 0)
          @value = value
        end

        def increment
          @value += 1
        end

        def render
          <div>
            <label id={uid(:target)}>Anchor</label>
            <button on_click={:increment}>+</button>
            <Portal to={:target}>
              <Portal to=".inner">
                <i id={uid(:field)} data-uid={uid(:field)}>{@value}</i>
              </Portal>
            </Portal>
          </div>
        end
      end
    RBX
    Dir.mktmpdir do |directory|
      compiled = RBX.new(source, "nested_portal_counter.client.rbx")
                          .compile(client: "nested_portal_counter",
                                   browser_output: File.join(directory, "nested_portal_counter.rb"))
      namespace = Module.new
      namespace.module_eval(compiled.server_source, "nested_portal_counter.client.rbx", 1)
      markup = namespace.const_get(:NestedPortalCounter).render(value: 0).markup
      scope = markup[/\bdata-ruby-scope="([^"]+)"/, 1]
      refute_nil scope, markup
      props = client_props(markup)
      target_id = markup[/<label\b[^>]*\bid="([^"]+)"/, 1]
      refute_nil target_id, markup
      server_outer = portal_templates(markup).first
      refute_nil server_outer, markup
      assert_equal "id", server_outer["data-ruby-portal-kind"]
      assert_equal target_id, server_outer["data-ruby-portal-target"]
      server_inner = portal_templates(server_outer["data-ruby-portal-content"]).first
      refute_nil server_inner, server_outer
      assert_equal "selector", server_inner["data-ruby-portal-kind"]
      assert_equal ".inner", server_inner["data-ruby-portal-target"]
      server_inner_id = server_inner["data-ruby-portal-content"][/<i\b[^>]*\bid="([^"]+)"/, 1]
      refute_nil server_inner_id
      refute_equal target_id, server_inner_id

      initial, updated = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount_scoped(#{props.dump}, #{scope.dump})
        initial = FacetClient.value(handle)
        payload = {"type" => "click", "handler" => "increment", "value" => "", "checked" => false, "key" => ""}
        updated = JSON.parse(FacetClient.update(handle, JSON.generate(payload))).fetch("markup")
        puts JSON.generate([initial, updated])
      RUBY

      browser_outer = portal_templates(initial).first
      assert_equal server_outer, browser_outer
      assert_equal target_id, initial[/<label\b[^>]*\bid="([^"]+)"/, 1]

      updated_outer = portal_templates(updated).first
      refute_nil updated_outer, updated
      assert_equal target_id, updated_outer["data-ruby-portal-target"]
      assert_equal target_id, updated[/<label\b[^>]*\bid="([^"]+)"/, 1]
      updated_inner = portal_templates(updated_outer["data-ruby-portal-content"]).first
      refute_nil updated_inner, updated_outer
      assert_equal server_inner["data-ruby-portal"], updated_inner["data-ruby-portal"]
      assert_equal server_inner_id, updated_inner["data-ruby-portal-content"][/<i\b[^>]*\bid="([^"]+)"/, 1]
      assert_includes updated_inner["data-ruby-portal-content"], ">1</i>"
    end
  end
end
