require_relative "support/route_fixture"

class RoutesTest < Minitest::Test
  include RouteFixture

  def test_page_metadata_passes_through_nested_layouts_and_plain_pages_use_defaults
    write("app/layout.rbx", <<~RBX)
      module RootLayout
        def self.render(content, _request, metadata: {"title" => "Default"})
          <main><h1>{metadata.fetch("title")}</h1>{content}</main>
        end
      end
    RBX
    layout("app/nested/layout.rbx", "MiddleLayout", "article")
    write("app/nested/route.rb", "module NestedRoute\n  SETTINGS = {cache_control: \"public, max-age=60\"}\nend\n")
    write("app/nested/deep/layout.rbx", <<~RBX)
      module InnerLayout
        def self.render(content, _request, metadata: {"title" => "Inner default"})
          <section data-description={metadata.fetch("description")}><h2>{metadata.fetch("title")}</h2>{content}</section>
        end
      end
    RBX
    write("app/nested/deep/page.rbx", <<~RBX)
      module MetadataPage
        def self.render(request)
          <p><Metadata title="Earlier title" />Content<Metadata title={request.params.fetch("title")} description="Nested description" /></p>
        end
      end
    RBX
    page("app/page.rbx", "HomePage", "<p>Home</p>")
    write("app/nil/page.rbx", "module NilPage\n  def self.render(_request); nil; end\nend\n")
    build!

    response = dispatch("GET", "/nested/deep", {"title" => "Custom"})
    assert_equal "public, max-age=60", response.last
    assert_equal "<!doctype html>\n<main><h1>Custom</h1><article><section data-description=\"Nested description\"><h2>Custom</h2><p>Content</p></section></article></main>", response[2]
    assert_equal "<!doctype html>\n<main><h1>Default</h1><p>Home</p></main>", dispatch("GET", "/")[2]
    assert_equal 404, dispatch("GET", "/nil").first
    assert_equal 404, dispatch("GET", "/missing").first

    File.unlink(File.join(@root, "app/layout.rbx"))
    build!
    assert_equal "<!doctype html>\n<p>Home</p>", dispatch("GET", "/")[2]
    write("app/page.rbx", <<~RBX)
      module HomePage
        def self.render(_request)
          <p><Metadata title="Unused" />Unwrapped</p>
        end
      end
    RBX
    build!
    assert_equal "<!doctype html>\n<p>Unwrapped</p>", dispatch("GET", "/")[2]
  end

  def test_route_settings_inherit_override_clear_and_apply_to_responses
    write("app/route.rb", "module RootRoute\n  SETTINGS = {cache_control: \"public, max-age=60\"}\nend\n")
    page("app/page.rbx", "HomePage", "<p>Home</p>")
    write("app/child/route.rb", <<~RUBY)
      module ChildRoute
        SETTINGS = {cache_control: "private"}.freeze
        def self.post(_request)
          Response.redirect("/")
        end
        def self.put(_request)
          Response.text("error", 404).no_store
        end
        def self.delete(_request)
          Response.text("error", 422)
        end
      end
    RUBY
    page("app/child/page.rbx", "ChildPage", "<p>Child</p>")
    write("app/child/clear/route.rb", "module ClearRoute\n  SETTINGS = {cache_control: nil}\nend\n")
    page("app/child/clear/page.rbx", "ClearPage", "<p>Clear</p>")
    page("app/child/clear/deep/page.rbx", "DeepPage", "<p>Deep</p>")
    write("app/child/clear/deep/again/route.rb", "module AgainRoute\n  SETTINGS = {cache_control: \"no-cache\"}\nend\n")
    page("app/child/clear/deep/again/page.rbx", "AgainPage", "<p>Again</p>")
    write("app/sibling/route.rb", "module SiblingRoute\n  SETTINGS = {}\nend\n")
    page("app/sibling/page.rbx", "SiblingPage", "<p>Sibling</p>")
    write("app/nil/page.rbx", "module NilPage\n  def self.render(_request); nil; end\nend\n")
    build!
    {"/" => "public, max-age=60", "/child" => "private", "/child/clear" => "",
     "/child/clear/deep" => "", "/child/clear/deep/again" => "no-cache", "/sibling" => "public, max-age=60",
     "/nil" => "public, max-age=60", "/missing" => ""}.each do |path, expected|
      assert_equal expected, dispatch("GET", path).last, path
    end
    assert_equal "private", dispatch("POST", "/child").last
    assert_equal "no-store", dispatch("PUT", "/child").last
    assert_equal "private", dispatch("DELETE", "/child").last
    assert_equal 404, dispatch("GET", "/child/clear/unknown").first
  end

  def test_route_parameter_constraints_match_decoded_segments
    write("app/items/route.rb", "module ItemsRoute\n  SETTINGS = {constraints: {id: /[1-9][0-9]*/}}\nend\n")
    page("app/items/[id]/page.rbx", "ItemPage", '<p>{request.params.fetch("id")}</p>')
    build!
    assert_equal "<!doctype html>\n<p>42</p>", dispatch("GET", "/items/%34%32")[2]
    assert_equal 404, dispatch("GET", "/items/a42").first
  end

  def test_constraints_override_clear_and_fall_back
    write("app/route.rb", "module RootRoute\n  SETTINGS = {constraints: {id: /[0-9]+/, slug: /[a-z]+/}}\nend\n")
    write("app/items/[id]/route.rb", <<~RUBY)
      module ItemRoute
        SETTINGS = {constraints: {id: /[A-Z]+/}}
        def self.post(request); Response.text(request.params.fetch("id")); end
      end
    RUBY
    page("app/items/[id]/[slug]/page.rbx", "ItemPage", '<p>{request.params.fetch("id")} {request.params.fetch("slug")}</p>')
    write("app/items/[id]/clear/route.rb", "module ClearRoute\n  SETTINGS = {constraints: {id: nil}}\nend\n")
    page("app/items/[id]/clear/[slug]/page.rbx", "ClearPage", "<p>clear</p>")
    write("app/items/[id]/all/route.rb", "module AllRoute\n  SETTINGS = {constraints: nil}\nend\n")
    page("app/items/[id]/all/[slug]/page.rbx", "AllPage", "<p>all</p>")
    write("app/choices/route.rb", "module ChoicesRoute\n  SETTINGS = {constraints: {id: /[0-9]+/}}\nend\n")
    page("app/choices/[id]/fixed/page.rbx", "ChoicePage", "<p>choice</p>")
    page("app/choices/[other]/[name]/page.rbx", "FallbackPage", "<p>fallback</p>")
    build!
    assert_equal "ABC", dispatch("POST", "/items/%41BC")[2]
    assert_equal 404, dispatch("POST", "/items/12").first
    assert_equal 200, dispatch("GET", "/items/ABC/word").first
    assert_equal 404, dispatch("GET", "/items/ABC/123").first
    assert_equal 200, dispatch("GET", "/items/12/clear/word").first
    assert_equal 404, dispatch("GET", "/items/12/clear/123").first
    assert_equal 200, dispatch("GET", "/items/12/all/123").first
    assert_equal "<!doctype html>\n<p>fallback</p>", dispatch("GET", "/choices/abc/fixed")[2]
  end

  def test_constraint_extended_regex_with_trailing_comment
    write("app/route.rb", "module RootRoute\n  SETTINGS = {constraints: {id: /a(?x) # comment/}}\nend\n")
    page("app/[id]/page.rbx", "ItemPage", "<p>matched</p>")
    build!
    assert_equal 200, dispatch("GET", "/a").first
    assert_equal 404, dispatch("GET", "/ab").first
  end

  def test_constraint_custom_delimiter_backtracking_and_named_recursion
    write("app/choices/route.rb", <<~'RUBY')
      module ChoicesRoute
        SETTINGS = {constraints: {id: %r?a|ab?io}}
      end
    RUBY
    page("app/choices/[id]/fixed/page.rbx", "ChoicePage", "<p>choice</p>")
    page("app/choices/[other]/[name]/page.rbx", "FallbackPage", "<p>fallback</p>")
    write("app/nested/route.rb", <<~'RUBY')
      module NestedRoute
        SETTINGS = {constraints: {id: /(?<x>a\g<x>?)/u}}
      end
    RUBY
    page("app/nested/[id]/page.rbx", "NestedPage", "<p>nested</p>")
    build!
    assert_equal "<!doctype html>\n<p>choice</p>", dispatch("GET", "/choices/AB/fixed")[2]
    assert_equal "<!doctype html>\n<p>fallback</p>", dispatch("GET", "/choices/ac/fixed")[2]
    assert_equal 200, dispatch("GET", "/nested/aaa").first
  end

  def test_constraint_hash_delimiter_preserves_escaped_interpolation
    write("app/route.rb", <<~'RUBY')
      module RootRoute
        SETTINGS = {constraints: {id: %r#\#{1}#}}
      end
    RUBY
    page("app/[id]/page.rbx", "ItemPage", "<p>matched</p>")
    write("app/extended/route.rb", <<~'RUBY')
      module ExtendedRoute
        SETTINGS = {constraints: {id: %r#\#{1}#x}}
      end
    RUBY
    page("app/extended/[id]/page.rbx", "ExtendedPage", "<p>extended</p>")
    write("app/comment/route.rb", <<~'RUBY')
      module CommentRoute
        SETTINGS = {constraints: {id: %r#a\# trailing#x}}
      end
    RUBY
    page("app/comment/[id]/page.rbx", "CommentPage", "<p>comment</p>")
    build!
    assert_equal 200, dispatch("GET", "/%23").first
    assert_equal 404, dispatch("GET", "/1").first
    assert_equal 404, dispatch("GET", "/extended/%23").first
    assert_equal 404, dispatch("GET", "/extended/1").first
    assert_equal 200, dispatch("GET", "/comment/a").first
    assert_equal 404, dispatch("GET", "/comment/ab").first
  end

  def test_constraint_rejects_legacy_encoding_and_full_pattern_recursion
    ['/a/e', '/a/s', '/a/n', '/a\\g<0>?/', "/a\\g'0'?/"].each do |pattern|
      write("app/route.rb", "module RootRoute\n  SETTINGS = {constraints: {id: #{pattern}}}\nend\n")
      output, status = build
      refute status.success?, pattern
      assert_includes output, "app/route.rb", pattern
      assert_match(/constraint.*(encoding|recursion)/i, output, pattern)
    end
  end

  def test_constraint_allows_escaped_recursion_text
    write("app/route.rb", <<~'RUBY')
      module RootRoute
        SETTINGS = {constraints: {id: /\\g<0>/}}
      end
    RUBY
    page("app/[id]/page.rbx", "ItemPage", "<p>matched</p>")
    build!
  end

  def test_invalid_constraint_declarations_report_source
    ['{constraints: []}', '{constraints: {id: "x"}}', '{constraints: {id: /a/, id: /b/}}',
     '{constraints: {"id" => /a/}}', '{constraints: {:"bad-name" => /a/}}',
     '{constraints: {id: /#{1}/}}', '{constraints: {id: Regexp.new("a")}}', '{constraints: {id: /[a-/}}'].each do |value|
      write("app/route.rb", "module RootRoute\n  SETTINGS = #{value}\nend\n")
      output, status = build
      refute status.success?, value
      assert_includes output, "app/route.rb", value
    end
  end

  def test_invalid_route_settings_fail_build_with_source
    ["some_method", "some_method.freeze", "{}.freeze(1)", "{}.freeze {}", "{}.freeze.freeze", "{unknown: \"x\"}", "{cache_control: 1}", "{cache_control: \" \"}",
     "{cache_control: \"bad\\nheader\"}", "{cache_control: \"a\", cache_control: \"b\"}",
     "{cache_control: \"a\"}\n  SETTINGS = {}", "{cache_control: \"#{1}\".upcase}"].each do |value|
      write("app/route.rb", "module RootRoute\n  SETTINGS = #{value}\nend\n")
      output, status = build
      refute status.success?, value
      assert_includes output, "app/route.rb", value
    end
  end

  def test_rejects_nonliteral_settings_assignment_forms
    ["::RootRoute::SETTINGS = {}", "::RootRoute::SETTINGS ||= {}", "OTHER, ::RootRoute::SETTINGS = 1, {}",
     "self::SETTINGS = {}", "RootRoute::SETTINGS = {}", "SETTINGS += {}",
     "SETTINGS ||= {}", "SETTINGS &&= {}", "self::SETTINGS += {}",
     "self::SETTINGS ||= {}", "self::SETTINGS &&= {}",
     "SETTINGS, OTHER = {}, 1", "OTHER, self::SETTINGS = 1, {}",
     "SETTINGS = {}\n  self::SETTINGS = {}"].each do |assignment|
      write("app/route.rb", "module RootRoute\n  #{assignment}\n  def self.get(_request); Response.text('ok'); end\nend\n")
      output, status = build
      refute status.success?, assignment
      assert_includes output, "app/route.rb", assignment
    end
  end

  def test_rejects_settings_writes_in_module_control_flow_and_reopened_module
    ["SETTINGS = {} if true", "SETTINGS = {}\n  if true\n    SETTINGS = {}\n  end",
     "if true\n    self::SETTINGS ||= {}\n  end"].each do |source|
      write("app/route.rb", "module RootRoute\n  #{source}\n  def self.get(_request); Response.text('ok'); end\nend\n")
      output, status = build
      refute status.success?, source
      assert_includes output, "app/route.rb", source
    end
  end

  def test_invalid_settings_string_encoding_reports_source
    write("app/route.rb", 'module RootRoute' + "\n" + '  SETTINGS = {cache_control: "\\xFF"}' + "\nend\n")
    output, status = build
    refute status.success?
    assert_includes output, "app/route.rb: invalid SETTINGS declaration"
  end

  def test_reopened_route_module_does_not_register_handler_twice
    write("app/route.rb", <<~RUBY)
      module RootRoute
        def self.get(_request); Response.text("first"); end
      end
      module RootRoute
        def self.get(_request); Response.text("second"); end
      end
    RUBY
    build!
    assert_equal "second", dispatch("GET", "/")[2]
  end

  def test_rejects_settings_writes_outside_first_route_module
    ["::RootRoute::SETTINGS = {cache_control: 'no-store'}",
     "module RootRoute\n  SETTINGS = {cache_control: 'no-store'}\nend",
     "module ::RootRoute\n  SETTINGS = {cache_control: 'no-store'}\nend",
     "module Other\n  module ::RootRoute\n    SETTINGS = {cache_control: 'no-store'}\n  end\nend",
     "begin\n  module RootRoute\n    SETTINGS = {cache_control: 'no-store'}\n  end\nend"].each do |later|
      write("app/route.rb", "module RootRoute\n  SETTINGS = {cache_control: 'public'}\n  def self.get(_request); Response.text('ok'); end\nend\n#{later}\n")
      output, status = build
      refute status.success?, later
      assert_includes output, "app/route.rb", later
    end
  end

  def test_route_settings_reads_are_not_writes
    write("app/route.rb", <<~RUBY)
      module RootRoute
        SETTINGS = {cache_control: "public"}
        def self.get(_request); Response.text("ok"); end
      end
      first, second = ::RootRoute::SETTINGS
    RUBY
    build!
  end

  def test_rejects_settings_writes_nested_in_other_assignments
    ["first, second = (::RootRoute::SETTINGS = {})",
     "Other::CONSTANT = (::RootRoute::SETTINGS = {})"].each do |assignment|
      write("app/route.rb", "module RootRoute\n  SETTINGS = {cache_control: 'public'}\n  def self.get(_request); Response.text('ok'); end\nend\n#{assignment}\n")
      output, status = build
      refute status.success?, assignment
      assert_includes output, "app/route.rb", assignment
    end
  end

  def test_route_settings_in_implicit_rescue_reports_source
    write("app/route.rb", <<~RUBY)
      module RootRoute
        SETTINGS = {cache_control: "no-store"}
      rescue StandardError
        nil
      end
    RUBY
    output, status = build
    refute status.success?
    assert_includes output, "app/route.rb: invalid SETTINGS declaration"
  end

  def test_unrelated_module_with_rescue_builds
    write("app/route.rb", <<~RUBY)
      module RootRoute
        def self.get(_request); Response.text("ok"); end
      end
      module Helper
        VALUE = 1
      rescue StandardError
        nil
      end
    RUBY
    build!
  end

  def test_rejects_absolute_settings_write_inside_unrelated_module
    ["module Helper", "class Helper", "class << Object.new"].each do |scope|
      write("app/route.rb", <<~RUBY)
        module RootRoute
          SETTINGS = {cache_control: "public"}
          def self.get(_request); Response.text("ok"); end
        end
        #{scope}
          ::RootRoute::SETTINGS = {cache_control: "no-store"}
        end
      RUBY
      output, status = build
      refute status.success?, scope
      assert_includes output, "app/route.rb", scope
    end
  end

  def test_unrelated_constant_assignments_are_not_route_settings
    write("app/route.rb", <<~RUBY)
      module RootRoute
        module Other
          SETTINGS = {}
          module RootRoute
            SETTINGS = {}
          end
        end
        OTHER = 1
        OTHER += 1
        Other::SETTINGS = {}
        ::Other::SETTINGS = {}
        def self.other_method
          self::SETTINGS ||= {}
        end
        def self.get(_request); Response.text("ok"); end
      end
    RUBY
    build!
  end

  def test_not_found_view_wraps_unmatched_and_nil_pages_and_respects_json
    write("application.rb", <<~RUBY)
      class Store
        def replace(_old_digest, _new_digest, data, _expires_at)
          raise "duplicate session commit" if @committed
          raise "early session commit" if data["source"] == "handler" && !data["handled"]
          @committed = true
        end
      end

      Application = Facet::Application.new(operations: ->(_services) { "repository" },
        session: ->(_services) { Facet::SessionConfig.new(Store.new, 300) })
    RUBY
    write("app/not-found.rbx", <<~RBX)
      module MissingView
        def self.render
          <p>Recovery</p>
        end
      end
    RBX
    write("app/layout.rbx", <<~RBX)
      module RootLayout
        def self.render(content, request)
          source = request.session.fetch("source", request.params.fetch("source"))
          request.session["rendered"] = true
          <main data-source={source}>{content}</main>
        end
      end
    RBX
    layout("app/nested/layout.rbx", "NestedLayout", "article")
    write("app/nested/page.rbx", <<~RBX)
      module NestedPage
        def self.render(request)
          request.session["source"] = "page"
          nil
        end
      end
    RBX
    write("app/opt/route.rb", <<~RUBY)
      module OptRoute
        def self.get(request)
          request.session["source"] = "handler"
          response = request.not_found.no_store
          request.session["handled"] = true
          response
        end
      end
    RUBY
    build!
    {"/missing" => "query", "/nested" => "page", "/opt" => "handler"}.each do |path, source|
      response = dispatch("GET", path, {"source" => "query"})
      assert_equal [404, "text/html; charset=utf-8", "<!doctype html>\n<main data-source=\"#{source}\"><p>Recovery</p></main>"], response.take(3)
      assert_match(/\Asession=[0-9a-f]{64};/, response[4])
      assert_equal "no-store", response.last if path == "/opt"
      assert_equal [404, "text/plain; charset=utf-8", "Not found"], dispatch("GET", path, accept: "application/json").take(3)
    end
  end

  def test_negotiated_not_found_serializes_vary_for_both_representations
    write("app/not-found.rbx", <<~RBX)
      module MissingView
        def self.render
          <p>Recovery</p>
        end
      end
    RBX
    write("app/opt/route.rb", <<~RUBY)
      module OptRoute
        def self.get(request)
          request.not_found.no_store
        end
      end
    RUBY
    write("app/explicit/route.rb", <<~RUBY)
      module ExplicitRoute
        def self.get(_request)
          Response.json({"error" => "Not found"}, 404)
        end
      end
    RUBY
    build!
    explicit_json = dispatch("GET", "/explicit", accept: "application/json")
    assert_equal [404, "application/json", JSON.generate({"error" => "Not found"})], explicit_json.take(3)
    ["/missing", "/opt"].each do |path|
      ["text/html", "application/json"].each do |accept|
        headers = dispatch("GET", path, accept: accept, serialize: true)
        assert_includes headers, "Vary: Accept\r\n"
        assert_includes headers, "Cache-Control: no-store\r\n"
        assert_includes headers, "Set-Cookie: theme=dark\r\n"
        assert_includes headers, "Set-Cookie: session=abc\r\n"
      end
    end
    refute_includes dispatch("GET", "/explicit", serialize: true), "Vary:"
    File.unlink(File.join(@root, "app/not-found.rbx"))
    build!
    refute_includes dispatch("GET", "/missing", serialize: true), "Vary:"
  end

  def test_layout_embeds_the_recorded_import_map_before_the_module_script
    page("app/page.rbx", "HomePage", "<p>Home</p>")
    write("app/layout.rbx", <<~RBX)
      module RootLayout
        def self.render(content, _request)
          <html>
            <head>
              <JavaScriptImportMap />
              <script type="module" src="/assets/facet.js"></script>
            </head>
            <body>{content}</body>
          </html>
        end
      end
    RBX
    url = "https://cdn.jsdelivr.net/npm/sample@1.2.3/main.mjs"
    integrity = "sha384-" + "A" * 64
    write("config/javascript.json", JSON.generate("pins" => {"sample" => {
      "requested" => "^1.0.0", "path" => "main.mjs", "version" => "1.2.3", "url" => url, "integrity" => integrity
    }}))

    build!
    File.unlink(File.join(@root, "config/javascript.json"))
    _, _, html = dispatch("GET", "/")
    scripts = html.scan(%r{<script\b[^>]*>.*?</script>})
    assert_equal 2, scripts.size
    json = scripts.first[%r{\A<script type="importmap">(.+)</script>\z}, 1]
    assert_equal({"imports" => {"sample" => url}, "integrity" => {url => integrity}}, JSON.parse(json))
    assert_equal '<script type="module" src="/assets/facet.js"></script>', scripts.last

    build!
    _, _, html = dispatch("GET", "/")
    refute_includes html, 'type="importmap"'
  end

  def test_build_rejects_a_tampered_import_map_url
    write("config/javascript.json", JSON.generate("pins" => {"sample" => {
      "requested" => "1.2.3", "path" => "main.mjs", "version" => "1.2.3",
      "url" => "</script><script>unexpected</script>", "integrity" => "sha384-" + "A" * 64
    }}))

    output, status = build
    refute status.success?
    assert_includes output, 'config/javascript.json: Invalid URL or integrity for "sample"'
  end

  def test_pages_use_components_and_wrap_inner_then_outer_layouts
    write("components/label.rbx", <<~RUBY)
      require_relative "format"
      module Label
        def self.render(text:)
          <b>{LabelFormat.apply(text)}</b>
        end
      end
    RUBY
    write("components/format.rb", <<~'RUBY')
      module LabelFormat
        def self.apply(value)
          "Item #{value}"
        end
      end
    RUBY
    layout("app/layout.rbx", "OuterLayout", "main")
    layout("app/items/layout.rbx", "InnerLayout", "section")
    write("app/items/[id]/page.rbx", <<~'RBX')
      require_relative "../../../components/label.rbx"
      module ItemPage
        def self.render(request)
          <Label text={request.params.fetch("id")} />
        end
      end
    RBX
    page("app/items/shared.rbx", "NotAPage", '<p>Ignored</p>')
    write("components/unused.rbx", "<broken")

    build!
    status, type, body, = dispatch("GET", "/items/42")

    assert_equal 200, status
    assert_equal "text/html; charset=utf-8", type
    assert_equal "<!doctype html>\n<main><section><b>Item 42</b></section></main>", body
    refute_path_exists File.join(@root, "build", "views", "app", "items", "shared.rb")
    refute_path_exists File.join(@root, "build", "views", "components", "unused.rb")
  end

  def test_form_flash_reaches_generated_pages_and_layouts_at_the_redirect_path
    write("application.rb", <<~'RUBY')
      class Store
        def initialize
          @path = File.join(Facet::BUILD_DIR, "session.json")
        end

        def load(digest)
          saved_digest, record = JSON.parse(File.read(@path))
          record if saved_digest == digest
        end

        def replace(_old_digest, new_digest, data, expires_at)
          File.write(@path, JSON.generate([new_digest, {"data" => data, "expires_at" => expires_at}]))
        end

        def delete_value_if_active(digest, key, expected, now)
          record = load(digest)
          return false unless record && record["expires_at"] > now && record["data"][key] == expected

          record["data"].delete(key)
          File.write(@path, JSON.generate([digest, record]))
          true
        end
      end

      Application = Facet::Application.new(operations: ->(_services) {},
        session: ->(_services) { Facet::SessionConfig.new(Store.new, 300) })
    RUBY
    write("app/route.rb", <<~'RUBY')
      module RootRoute
        SETTINGS = {cache_control: "private"}

        def self.post(request)
          request.flash[:notice] = "Draft"
          Facet::FormResponse.redirect(request, "/items/42?tab=draft#title").with_cookie("theme=dark")
        end
      end
    RUBY
    write("app/items/[id]/page.rbx", <<~'RBX')
      module ItemPage
        def self.render(request)
          return nil if request.params["missing"]

          <p>{request.flash.fetch(:notice, "none")} {request.params.fetch("id")}</p>
        end
      end
    RBX
    write("app/not-found.rbx", <<~'RBX')
      module NotFound
        def self.render
          <p>Missing</p>
        end
      end
    RBX
    write("app/layout.rbx", <<~'RBX')
      module RootLayout
        def self.render(content, request)
          <main data-notice={request.flash.fetch("notice", "none")}>{content}</main>
        end
      end
    RBX

    build!
    ["", "application/json"].each do |accept|
      response = dispatch("POST", "/", accept: accept)
      assert_equal "private", response.last
      cookie = response[4].split(";").first
      assert_match(/\Asession=[0-9a-f]{64}\z/, cookie)
      assert_equal %(<main data-notice="none"><p>none 41</p></main>), dispatch("GET", "/items/41", cookie: cookie)[2].split("\n").last
      missing = dispatch("GET", "/items/42", {"missing" => "yes"}, cookie: cookie)
      assert_equal [404, %(<main data-notice="none"><p>Missing</p></main>)], [missing.first, missing[2].split("\n").last]
      assert_equal %(<main data-notice="Draft"><p>Draft 42</p></main>), dispatch("GET", "/items/42", {"tab" => "draft"}, cookie: cookie)[2].split("\n").last
      assert_equal %(<main data-notice="none"><p>none 42</p></main>), dispatch("GET", "/items/42", cookie: cookie)[2].split("\n").last
    end
  end

  def test_request_carries_page_and_layout_session_changes_into_a_write_handler
    write("application.rb", <<~'RUBY')
      class Store
        def load(digest)
          saved_digest, record = JSON.parse(File.read(File.join(Facet::BUILD_DIR, "session.json")))
          record if saved_digest == digest
        end

        def replace(old_digest, new_digest, data, expires_at)
          path = File.join(Facet::BUILD_DIR, "session.json")
          raise "duplicate session commit" if File.exist?(path)
          File.write(path, JSON.generate([new_digest, {"data" => data, "expires_at" => expires_at}]))
        end
      end

      Application = Facet::Application.new(operations: ->(_services) { "repository" },
        session: ->(_services) { Facet::SessionConfig.new(Store.new, 300) })
    RUBY
    write("app/items/[id]/page.rbx", <<~'RBX')
      require_relative "../../../components/label.rbx"
      module ItemPage
        def self.render(request)
          request.session["page"] = request.params.fetch("id")
          raise "expected empty form" unless request.form.is_a?(Facet::FormData) && request.form.empty?
          <Label request={request} />
        end
      end
    RBX
    write("components/label.rbx", <<~'RBX')
      module Label
        def self.render(request:)
          request.session["component"] = request.params.fetch("tab")
          <b>{request.operations} {request.session.fetch("page")}</b>
        end
      end
    RBX
    write("app/items/layout.rbx", <<~'RBX')
      module InnerLayout
        def self.render(content, request)
          request.session["inner"] = request.session.fetch("component")
          <section>{content}</section>
        end
      end
    RBX
    write("app/layout.rbx", <<~'RBX')
      module RootLayout
        def self.render(content, request)
          request.session["root"] = request.session.fetch("inner")
          <main>{content}</main>
        end
      end
    RBX
    write("app/items/[id]/route.rb", <<~'RUBY')
      module ItemRoute
        def self.post(request)
          Response.json([request.session.fetch("page"), request.session.fetch("root"), request.params,
            request.form.fetch("tag"), request.form.get_all("tag")])
        end
      end
    RUBY

    build!
    _, _, html, _, cookie = dispatch("GET", "/items/42", {"id" => "query", "tab" => "draft & review"})
    assert_equal "<!doctype html>\n<main><section><b>repository 42</b></section></main>", html
    assert_match(/\Asession=[0-9a-f]{64};/, cookie)
    fields = [["tag", "ruby"], ["tag", ""], ["tag", "ruby"], ["tag", "wasm"]]
    _, _, json = dispatch("POST", "/items/42?id=query&tab=ignored", fields, cookie: cookie.split(";").first)
    assert_equal ["42", "draft & review", {"id" => "42"}, "wasm", ["ruby", "", "ruby", "wasm"]], JSON.parse(json)
  end

  def test_mail_styles_render_in_shared_component_without_an_asset
    write("shared/card.mail.css", ".Heading /* heading */ { color: red; font-family: \"A & B\"; background: url(https://example.com/api/*/image{b}.png); } /* later */ .body { color: blue; }\n")
    write("shared/card.rbx", <<~RBX)
      import_css "./card.mail.css", as: CardStyles
      module Card
        def self.render
          <h1 style={CardStyles.Heading}>Hello</h1>
        end
      end
    RBX
    write("mailers/welcome.rbx", <<~RBX)
      require_relative "../shared/card.rbx"
      module WelcomeMail
        def self.render
          <div><style>.x { color: red }</style><Card /></div>
        end
      end
    RBX
    write("app/page.rbx", <<~RBX)
      require_relative "../shared/card.rbx"
      module HomePage
        def self.render(_request)
          <Card />
        end
      end
    RBX
    build!
    _, _, html = dispatch("GET", "/")
    assert_includes html, 'style="color: red; font-family: &quot;A &amp; B&quot;; background: url(https://example.com/api/*/image{b}.png);"'
    refute_path_exists File.join(@root, "build/assets/modules.css")
    program = 'require "facet"; load ARGV.first; puts WelcomeMail.render.markup'
    output, status = Open3.capture2e(RbConfig.ruby, "-I", FRAMEWORK, "-e", program, File.join(@root, "build/views/mailers/welcome.rb"))
    assert status.success?, output
    assert_includes output, '<style>.x { color: red }</style>'
    assert_includes output, 'style="color: red; font-family: &quot;A &amp; B&quot;; background: url(https://example.com/api/*/image{b}.png);"'
  end

  def test_mail_style_urls_preserve_quotes_case_and_escaped_parentheses
    write("mailers/card.mail.css", <<~'CSS')
      .photo {
        background: URL("https://example.com/*/image.png");
        mask: url(https://example.com/a\)/*/image.png);
        border-image: url(a\));
      }
      /* later */
      .body { color: blue; }
    CSS
    write("mailers/welcome.rbx", <<~RBX)
      import_css "./card.mail.css", as: CardStyles
      module WelcomeMail
        def self.render
          <p style={CardStyles.photo}>Hello</p>
        end
      end
    RBX
    build!
    program = 'require "facet"; load ARGV.first; puts WelcomeMail.render.markup'
    output, status = Open3.capture2e(RbConfig.ruby, "-I", FRAMEWORK, "-e", program, File.join(@root, "build/views/mailers/welcome.rb"))
    assert status.success?, output
    assert_includes output, 'URL(&quot;https://example.com/*/image.png&quot;)'
    assert_includes output, 'url(https://example.com/a\)/*/image.png)'
    assert_includes output, 'border-image: url(a\));'
  end

  def test_mail_style_url_requires_an_unescaped_closing_parenthesis
    write("mailers/card.mail.css", '.button { background: url(a\); color: red; }')
    write("mailers/welcome.rbx", "import_css \"./card.mail.css\", as: CardStyles\nmodule WelcomeMail; end\n")
    output, status = build
    refute status.success?
    assert_includes output, "card.mail.css:1: expected the end of the declaration block"
  end

  def test_mail_styles_reject_unsupported_rules_and_duplicate_exports
    { ".a, .b { color: red }" => 1, ".a:hover { color: red }" => 1,
      "@media screen { .a { color: red } }" => 1, ".a { .b { color: red } }" => 1,
      ".a { color:red }\n.a { color:blue }" => 2 }.each do |css, line|
      write("mailers/card.mail.css", css)
      write("mailers/welcome.rbx", "import_css \"./card.mail.css\", as: CardStyles\nmodule WelcomeMail; end\n")
      output, status = build
      refute status.success?, css
      assert_match(/card\.mail\.css:#{line}:/, output, css)
    end
  end

  def test_mail_template_rejects_literal_script
    ["script", "sCrIpT"].each do |tag|
      write("mailers/welcome.rbx", "module WelcomeMail\n  def self.render\n    <#{tag}>alert(1)</#{tag}>\n  end\nend\n")
      output, status = build
      refute status.success?
      assert_match(/welcome\.rbx:3:.*script.*not allowed/i, output)
    end
  end

  def test_shared_literal_script_fails_only_when_rendered_in_mail
    write("shared/script.rbx", <<~RBX)
      module SharedScript
        BOOT =
          <script>boot()</script>
        def self.render
          BOOT
        end
      end
      module SharedOrder
        def self.render
          parts = ["first"]
          <div>{parts}{(parts << "second"; nil)}</div>
        end
      end
    RBX
    write("mailers/welcome.rbx", <<~RBX)
      require_relative "../shared/script.rbx"
      module Script
        def self.render
          <p>Component</p>
        end
      end
      module WelcomeMail
        def self.render
          <div><Script /><SharedScript /></div>
        end
      end
    RBX
    write("app/page.rbx", <<~RBX)
      require_relative "../shared/script.rbx"
      module HomePage
        def self.render(_request)
          <div><Script /><SharedScript /><SharedOrder /></div>
        end
      end
    RBX
    build!
    _, _, html = dispatch("GET", "/")
    assert_equal "<!doctype html>\n<div><p>Component</p><script>boot()</script><div>first</div></div>", html
    program = 'require "facet"; load ARGV.first; begin; WelcomeMail.render; rescue => e; puts e.message; end; puts SharedScript.render.markup'
    output, status = Open3.capture2e(RbConfig.ruby, "-I", FRAMEWORK, "-e", program, File.join(@root, "build/views/mailers/welcome.rb"))
    assert status.success?, output
    assert_includes output, '<script>boot()</script>'
    assert_match(/shared\/script\.rbx:3:.*script.*not allowed/i, output)
  end

  def test_web_loaded_component_rejects_script_in_mail
    write("shared/web_script.rbx", <<~RBX)
      module WebScript
        def self.render
          <script>boot()</script>
        end
      end
    RBX
    write("app/page.rbx", <<~RBX)
      require_relative "../shared/web_script.rbx"
      module HomePage
        def self.render(_request)
          <WebScript />
        end
      end
    RBX
    write("mailers/welcome.rbx", <<~RBX)
      module WelcomeMail
        def self.render
          <WebScript />
        end
      end
    RBX
    build!
    _, _, html = dispatch("GET", "/")
    assert_includes html, "<script>boot()</script>"
    program = 'require "facet"; load ARGV[0]; load ARGV[1]; begin; WelcomeMail.render; rescue => e; puts e.message; end; puts WebScript.render.markup'
    output, status = Open3.capture2e(RbConfig.ruby, "-I", FRAMEWORK, "-e", program, File.join(@root, "build/views/app/page.rb"), File.join(@root, "build/views/mailers/welcome.rb"))
    assert status.success?, output
    assert_match(/shared\/web_script\.rbx:3:.*script.*not allowed/i, output)
    assert_includes output, "<script>boot()</script>"
  end

  def test_cached_script_fragment_is_rejected_in_mail
    write("shared/cached.rbx", "module CachedScript\n  BOOT =\n    <script>boot()</script>\n  WRAPPED =\n    <div>{[BOOT]}</div>\n  def self.render = WRAPPED\nend\n")
    write("mailers/welcome.rbx", "require_relative \"../shared/cached.rbx\"\nmodule WelcomeMail\n  def self.render\n    <CachedScript />\n  end\nend\n")
    page("app/page.rbx", "HomePage", "<p>Home</p>")
    build!
    program = 'require "facet"; load ARGV.first; begin; WelcomeMail.render; rescue => e; puts e.message; end'
    output, status = Open3.capture2e(RbConfig.ruby, "-I", FRAMEWORK, "-e", program, File.join(@root, "build/views/mailers/welcome.rb"))
    assert status.success?, output
    assert_match(/shared\/cached\.rbx:3:.*script.*not allowed/i, output)
  end

  def test_css_modules_scope_classes_per_file_and_use_the_same_class_in_browser_output
    write("components/label.module.css", <<~CSS)
      /*! Reference syntax:
      @import "example.css";
      @namespace svg "http://www.w3.org/2000/svg";
      */
      .field { color: blue }
    CSS
    write("components/badge.module.css", <<~CSS)
      .base { font-weight: bold }
      .control { composes: base; text-align: center }
      .field { composes: control; color: red }
    CSS
    write("components/label.rbx", <<~RBX)
      import_css "./label.module.css", as: Styles
      module StyledLabel
        def self.render
          <p class={Styles.field}>Label</p>
        end
      end
    RBX
    write("components/badge.client.rbx", <<~RBX)
      import_css "./badge.module.css", as: Styles
      class Badge
        def render(classes: Styles.field)
          <p class={Styles.
            field + " additional"} title={Styles.
            field == classes ? "Match" : "Mismatch"}>Badge</p>
        end
      end
    RBX
    write("app/page.rbx", <<~RBX)
      require_relative "../components/label.rbx"
      require_relative "../components/badge.client.rbx"
      module HomePage
        def self.render(_request)
          <main><StyledLabel /><Badge /></main>
        end
      end
    RBX

    build!
    status, _, html, = dispatch("GET", "/")
    assert_equal 200, status
    assert_includes html, 'title="Match">Badge'
    label_class, badge_classes = html.scan(/class="([^"]+)"/).flatten
    assert_equal 1, label_class.split.size
    assert_equal 4, badge_classes.split.size
    refute_includes badge_classes.split, label_class
    css = File.read(File.join(@root, "build/assets/modules.css"))
    assert_match(/\.#{Regexp.escape(label_class)} \{\s*color: #00f;/, css)
    badge_field, badge_control, badge_base, additional_class = badge_classes.split
    assert_equal "additional", additional_class
    assert_match(/\.#{Regexp.escape(badge_field)} \{\s*color: red;/, css)
    assert_match(/\.#{Regexp.escape(badge_control)} \{\s*text-align: center;/, css)
    assert_match(/\.#{Regexp.escape(badge_base)} \{\s*font-weight: bold;/, css)
    browser = File.join(@root, "build/views/components/badge.client.rb.browser.rb")
    program = 'require "facet"; load ARGV.first; puts Badge.new.render.markup'
    rendered, browser_status = Open3.capture2e(RbConfig.ruby, "-I", FRAMEWORK, "-e", program, browser)
    assert browser_status.success?, rendered
    assert_includes rendered, 'title="Match">Badge'
    assert_equal badge_classes, rendered[/class="([^"]+)"/, 1]
  end

  def test_css_import_reports_a_missing_source_at_the_declaration
    write("app/page.rbx", <<~RBX)
      # source view
      import_css "./missing.module.css", as: Sheet
      module HomePage
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:2: cannot find CSS module "./missing.module.css"'
  end

  def test_css_import_reports_an_unknown_export_at_the_use
    write("app/present.module.css", ".present { color: red }")
    write("app/page.rbx", <<~RBX)
      import_css "./present.module.css", as: Sheet
      module HomePage
        def self.render(_request)
          <p
            title="Example"
            class={Sheet.missing}
          >Example</p>
        end
      end
    RBX

    output, status = build

    refute status.success?
    assert_match(/app\/page\.rbx:6: CSS module .*present\.module\.css.*has no export "missing"/, output)
  end

  def test_css_module_reports_a_top_level_import
    write("app/styles.module.css", <<~'CSS')
      @layer layer\";
      @IMPORT url("./elsewhere.css");
      .field { color: red }
    CSS
    write("app/page.rbx", <<~RBX)
      import_css "./styles.module.css", as: Styles
      module HomePage
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:1: CSS module "app/styles.module.css" cannot use @import'
  end

  def test_css_module_reports_a_top_level_namespace
    write("app/styles.module.css", <<~'CSS')
      @layer layer\";
      @namespace svg url(http://www.w3.org/2000/svg);
      svg|a.field { color: red }
    CSS
    write("app/page.rbx", <<~RBX)
      import_css "./styles.module.css", as: Styles
      module HomePage
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:1: CSS module "app/styles.module.css" cannot use @namespace'
  end

  def test_css_module_reports_composing_an_unknown_local_export
    write("app/styles.module.css", ".field { composes: missing; color: red }")
    write("app/page.rbx", <<~RBX)
      import_css "./styles.module.css", as: Styles
      module HomePage
        def self.render(_request)
          <p class={Styles.field}>Example</p>
        end
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:1: CSS module "app/styles.module.css" export "field" composes unknown local export "missing"'
  end

  def test_css_import_requires_a_literal_top_level_declaration
    write("app/page.rbx", <<~RBX)
      module HomePage
        import_css "./present.module.css", as: Styles
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:2: import_css must be a top-level declaration'
  end

  def test_reports_missing_rbx_imports_at_the_source_line
    write("app/page.rbx", <<~RUBY)
      # source view
      require_relative "../components/missing.rbx"
      module HomePage
      end
    RUBY

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:2: cannot find require_relative "../components/missing.rbx"'
  end

  def test_instance_render_uses_a_default_or_prefilled_value_on_the_server
    write("components/counter.client.rbx", <<~RUBY)
      class Counter
        def initialize(value = "hi")
          @value = value
        end

        def label
          @value.length.to_s
        end

        def render(name:, caption: "Count")
          field = render_input(name)
          <section>
            {field}
            <output aria-label={caption}>{label}</output>
          </section>
        end

        def render_input(name)
          <input name={name} value={@value} />
        end
      end
    RUBY
    write("app/page.rbx", <<~RUBY)
      require_relative "../components/counter.client.rbx"
      module HomePage
        def self.render(_request)
          <main><Counter name="title" /><Counter name="body" caption="Body count" value="asd" /></main>
        end
      end
    RUBY

    build!

    body = dispatch("GET", "/")[2]
    assert_includes body, '<input name="title" value="hi"><output aria-label="Count">2</output>'
    assert_includes body, '<input name="body" value="asd"><output aria-label="Body count">3</output>'
    assert_equal 2, body.scan('data-ruby-component="counter"').size
  end

  def test_static_ruby_get_takes_precedence_over_a_dynamic_page
    page("app/items/[id]/page.rbx", "ItemPage", '<p>{request.params.fetch("id")}</p>')
    write("app/items/search/route.rb", <<~RUBY)
      module SearchRoute
        def self.get(_request)
          Response.text("search endpoint")
        end
      end
    RUBY

    build!

    assert_equal [200, "text/plain; charset=utf-8", "search endpoint", "", "", ""], dispatch("GET", "/items/search")
    assert_equal [200, "text/plain; charset=utf-8", "search endpoint", "", "", ""], dispatch("GET", "/items/%73earch")
    assert_equal 404, dispatch("GET", "/missing").first
  end

  def test_url_path_segments_decode_once_without_turning_separators_into_path_boundaries
    page("app/items/[id]/page.rbx", "ItemPage", '<p>{request.params.fetch("id")}</p>')
    page("app/items/café/page.rbx", "CafePage", "<p>Static café</p>")
    page("app/items/[team-west]/page.rbx", "WestPage", "<p>West team</p>")
    build!

    assert_equal "<!doctype html>\n<p>Static café</p>", dispatch("GET", "/items/caf%C3%A9")[2]
    assert_equal "<!doctype html>\n<p>West team</p>", dispatch("GET", "/items/%5Bteam-west%5D")[2]
    assert_equal "<!doctype html>\n<p>café/blue+green%2F</p>",
                 dispatch("GET", "/items/caf%C3%A9%2Fblue+green%252F")[2]
    assert_equal 400, dispatch("GET", "/items/bad%ZZ").first
    assert_equal 400, dispatch("GET", "/items/%FF").first
  end

  def test_write_methods_dispatch_to_dynamic_routes
    page("app/items/[id]/page.rbx", "ItemPage", '<p>item {request.params.fetch("id")}</p>')
    write("app/items/[id]/route.rb", <<~RUBY)
      module ItemRoute
        def self.post(request)
          Response.text("dynamic post " + request.params.fetch("id"))
        end
        def self.put(request)
          Response.json([request.operations, request.params["id"], request.form["id"]], 201)
        end
        def self.patch(request)
          Response.json([request.params["id"], request.form["id"], request.accepts_json?], 202)
        end
        def self.delete(request)
          Response.json([request.params["id"], request.form["id"]], 200)
        end
      end
    RUBY
    write("app/items/special/route.rb", <<~RUBY)
      module SpecialRoute
        def self.get(_request)
          Response.text("static get")
        end
        def self.post(_request)
          Response.text("static post")
        end
      end
    RUBY
    build!
    assert_equal "<!doctype html>\n<p>item a/b</p>", dispatch("GET", "/items/a%2Fb")[2]
    assert_equal "static get", dispatch("GET", "/items/special")[2]
    assert_equal "static post", dispatch("POST", "/items/special")[2]
    assert_equal "dynamic post other", dispatch("POST", "/items/other")[2]
    assert_equal ["repository", "special", "field"], JSON.parse(dispatch("PUT", "/items/special", {"id" => "field"})[2])
    assert_equal ["repository", "a/b", "field"], JSON.parse(dispatch("PUT", "/items/a%2Fb", {"id" => "field"})[2])
    assert_equal ["a/b", "field", true], JSON.parse(dispatch("PATCH", "/items/a%2Fb", {"id" => "field"}, accept: "application/json")[2])
    assert_equal ["a/b", nil], JSON.parse(dispatch("DELETE", "/items/a%2Fb")[2])
    assert_equal 404, dispatch("GET", "/missing").first
    assert_equal 404, dispatch("PUT", "/missing", {"id" => "field"}).first
    assert_equal 404, dispatch("OPTIONS", "/items/special").first
  end

  def test_http_without_jobs_accepts_a_nil_database_connection
    write("application.rb", <<~RUBY)
      Application = Facet::Application.new(database: ->(_build, _args) { nil },
        operations: ->(services) { services.database.nil? ? "no database" : "unexpected" })
    RUBY
    write("app/route.rb", <<~RUBY)
      module Index
        def self.get(request); Response.text(request.operations); end
      end
    RUBY
    build!
    assert_equal "no database", dispatch("GET", "/")[2]
  end

  def test_plain_post_gets_operations_path_params_and_form_data
    write("app/items/[id]/route.rb", <<~RUBY)
      module ItemRoute
        def self.post(request)
          Response.json({"operations" => request.operations, "id" => request.params["id"], "title" => request.form["title"]}, 201)
        end
      end
    RUBY

    build!
    status, type, body, = dispatch("POST", "/items/42", {"title" => "new title"})

    assert_equal 201, status
    assert_equal "application/json", type
    assert_equal({"operations" => "repository", "id" => "42", "title" => "new title"}, JSON.parse(body))
    assert_equal 404, dispatch("GET", "/items/42").first
  end

  def test_page_and_post_handler_share_a_dynamic_path
    page("app/items/[id]/page.rbx", "ItemPage", '<p>{request.params.fetch("id")}</p>')
    write("app/items/[id]/route.rb", <<~RUBY)
      module ItemRoute
        def self.post(request)
          Response.redirect("/items/" + request.params.fetch("id") + "/" + request.form.fetch("tab"))
        end
      end
    RUBY

    build!

    assert_equal "<!doctype html>\n<p>42</p>", dispatch("GET", "/items/42")[2]
    assert_equal [303, "text/plain; charset=utf-8", "", "/items/42/details", "", ""],
                 dispatch("POST", "/items/42", {"tab" => "details"})
  end

  def test_rejects_competing_dynamic_routes_for_the_same_verb
    page("app/items/[id]/page.rbx", "ItemPage", "<p>Page</p>")
    write("app/items/[id]/route.rb", "module IdRoute\n  SETTINGS = {constraints: {id: /[0-9]+/}}\nend\n")
    write("app/items/[slug]/route.rb", <<~RUBY)
      module ItemRoute
        SETTINGS = {constraints: {slug: /[a-z]+/}}
        def self.get(_request)
          Response.text("competing endpoint")
        end
      end
    RUBY

    output, status = build

    refute status.success?
    assert_includes output, "Duplicate GET route in items/[id]/page.rbx and items/[slug]/route.rb"
  end

  def test_route_can_choose_json_or_native_navigation_for_the_same_post
    write("app/items/[id]/route.rb", <<~RUBY)
      module ItemRoute
        def self.post(request)
          if request.accepts_json?
            Response.json({"id" => request.params.fetch("id"), "title" => request.form.fetch("title")}, 201)
          else
            Response.redirect("/items/" + request.params.fetch("id"))
          end
        end
      end
    RUBY

    build!
    status, type, body, = dispatch("POST", "/items/42", {"title" => "Draft"}, accept: "application/json")
    assert_equal [201, "application/json", {"id" => "42", "title" => "Draft"}], [status, type, JSON.parse(body)]
    assert_equal 303, dispatch("POST", "/items/42").first
    assert_equal 303, dispatch("POST", "/items/42", accept: "text/html, application/json;q=0").first
  end

  def test_opted_in_handler_commits_session_before_redirect
    assert_session_hook(<<~RUBY)
      Application = Facet::Application.new(database: ->(_build, _args) { Store.new },
        operations: ->(_services) { Object.new },
        session: ->(services) { Facet::SessionConfig.new(services.database, 300) })
    RUBY
  end

  def test_generated_imports_work_through_an_app_directory_symlink
    page("app/page.rbx", "HomePage", "<p>Home</p>")
    link_directory = File.join(@root, "aliases", "nested")
    FileUtils.mkdir_p(link_directory)
    symlink = File.join(link_directory, "app-root")
    File.symlink(@root, symlink)

    build!(symlink)

    assert_equal "<!doctype html>\n<p>Home</p>", dispatch("GET", "/", root: symlink)[2]
  end

  def test_development_exposes_generated_assets_with_a_stable_application_build_directory
    write("application.rb", <<~RUBY)
      Application = Facet::Application.new(database: ->(build, _args) { build }, operations: ->(services) {
        asset = File.read(File.join(Facet::BUILD_DIR, "assets/sample.txt"))
        {"build" => services.database, "asset" => asset}
      })
    RUBY
    write("app/route.rb", <<~RUBY)
      module Index
        def self.get(request)
          Response.json(request.operations)
        end
      end
    RUBY
    stage = File.join(@root, "build", "stage")
    runtime = File.join(File.realpath(@root), "build", "runtime")
    FileUtils.mkdir_p(stage)
    write("build/runtime/assets/sample.txt", "candidate asset")
    log, status = Open3.capture2e(RbConfig.ruby, File.join(FRAMEWORK, "build_routes.rb"), @root, stage, runtime, "abc")
    assert status.success?, log
    env = {"ROUTE_REQUEST" => JSON.generate(["GET", "/", {}, ""])}
    log, status = Open3.capture2e(env, RbConfig.ruby, "-I", FRAMEWORK, "-e", DISPATCH, File.join(stage, "server.rb"))
    assert status.success?, log
    body = JSON.parse(JSON.parse(log)[2])
    assert_equal({"build" => File.dirname(runtime), "asset" => "candidate asset"}, body)
  end

  private

  def assert_session_hook(application)
    store = <<~RUBY
      class Store
        def replace(old_digest, new_digest, data, expires_at); end
      end
    RUBY
    write("application.rb", store + application)
    write("app/route.rb", <<~RUBY)
      module Index
        def self.post(request)
          request.session["user"] = "42"
          Response.redirect("/")
        end
      end
    RUBY

    build!
    status, _, _, _, cookie = dispatch("POST", "/")
    assert_equal 303, status
    assert_match(/\Asession=[0-9a-f]{64};/, cookie)
  end

end
