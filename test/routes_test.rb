require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

class RoutesTest < Minitest::Test
  FRAMEWORK = File.expand_path("../framework", __dir__)
  DISPATCH = <<~'RUBY'
    require "json"
    require "facet"

    # Let the generated entry point call into the route table without opening a socket.
    module HTTP
      def self.run(_build, _port, operations, _dev_version = nil)
        method, path, form, accept = JSON.parse(ENV.fetch("ROUTE_REQUEST"))
        response = Routes.dispatch(method, path, form, operations, accept)
        if ENV["SERIALIZE_RESPONSE"]
          response = response.with_cookie("theme=dark").with_session_cookie("session=abc").no_store
          response = HTTP.with_live_reload(response, "dev")
          puts JSON.generate(HTTP.response_head(response, false))
          return
        end
        puts JSON.generate([response.code, response.type, response.body, response.location, response.session_cookie, response.cache_control])
      end
    end

    $PROGRAM_NAME = ARGV.shift
    load $PROGRAM_NAME
  RUBY

  def setup
    @root = Dir.mktmpdir("facet-routes")
    FileUtils.mkdir_p(File.join(@root, "build"))
    write("application.rb", <<~RUBY)
      Application = Facet::Application.new(operations: ->(_services) { "repository" })
    RUBY
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_route_paths_encode_segments_and_query
    page("app/posts/[id]/page.rbx", "PostPage", "<p>{params[\"id\"]}</p>")
    write("app/links/route.rb", <<~RUBY)
      module LinksRoute
        def self.get(_operations, _params)
          Response.text(Facet.path("/posts/[id]", params: {id: "a/b + café"}, query: {tab: "comments", q: "ruby & wasm"}))
        end
      end
    RUBY
    build!
    assert_equal "/posts/a%2Fb%20%2B%20caf%C3%A9?tab=comments&q=ruby+%26+wasm", dispatch("GET", "/links")[2]
  end

  def test_invalid_route_path_reports_original_ruby_location
    write("app/links/route.rb", <<~RUBY)
      module LinksRoute
        def self.get(_operations, _params)
          Response.text(Facet.path("/missing"))
        end
      end
    RUBY
    output, status = build
    refute status.success?
    assert_match %r{app/links/route.rb:3:}, output
  end

  def test_route_path_validation_covers_ruby_and_imported_rbx
    page("app/posts/[id]/page.rbx", "PostPage", "<p>Post</p>")
    write("app/page.rbx", <<~RBX)
      require_relative "../shared/link.rbx"
      module HomePage
        def self.render(_operations, _params)
          <p>Home</p>
        end
      end
    RBX
    write("shared/link.rbx", <<~RBX)
      module Link
        def self.render
          <a
            href={\n              ::Facet.path("/posts/[id]", params: { wrong: 1 })}>
            Link
          </a>
        end
      end
    RBX
    output, status = build
    refute status.success?
    assert_match %r{shared/link.rbx:5:.*params}, output
    write("shared/link.rbx", "module Link\nend\n")
    write("lib/helper.rb", "Facet.path('/posts/[id]', params: {})\n")
    output, status = build
    refute status.success?
    assert_match %r{lib/helper.rb:1:.*params}, output
  end

  def test_route_path_requires_literal_patterns_and_exact_parameter_names
    write("app/posts/[id]/route.rb", <<~RUBY)
      module PostRoute
        def self.post(_operations, _params, _form)
          Response.text("ok")
        end
      end
    RUBY
    ["Facet.path(route)", "Facet.path('/posts/[id]')", "Facet.path('/posts/[id]', params: {id: 1, extra: 2})", "Facet.path('/posts/[id]', params: values)"].each do |call|
      write("lib/link.rb", "#{call}\n")
      output, status = build
      refute status.success?, call
      assert_match %r{lib/link.rb:1:}, output
    end
    write("lib/link.rb", "Facet.path('/posts/[id]', params: {id: 1}, query: {q: 'x'})\n")
    build!
  end

  def test_route_path_validation_scans_routes_named_like_excluded_directories
    write("app/test/route.rb", <<~RUBY)
      module TestRoute
        def self.get(_operations, _params)
          Response.text(Facet.path("/missing"))
        end
      end
    RUBY
    output, status = build
    refute status.success?
    assert_match %r{app/test/route.rb:3:.*unknown route}, output
  end

  def test_route_path_encodes_static_segments_and_dispatches_them
    require_relative "../framework/route_paths"
    ["50%", "what?", "hash#"].each_with_index do |segment, index|
      page("app/offers/#{segment}/page.rbx", "Offer#{index}", "<p>Offer</p>")
    end
    write("app/links/route.rb", <<~RUBY)
      module LinksRoute
        def self.get(_operations, _params)
          Response.text(Facet.path("/offers/50%"))
        end
      end
    RUBY
    build!
    assert_equal "/offers/50%25", dispatch("GET", "/links")[2]
    ["50%25", "what%3F", "hash%23"].each do |encoded|
      assert_equal 200, dispatch("GET", "/offers/#{encoded}")[0]
    end
    assert_equal "/offers/what%3F", Facet.path("/offers/what?")
    assert_equal "/offers/hash%23", Facet.path("/offers/hash#")
  end

  def test_route_path_accepts_repeated_segment_name_once
    require_relative "../framework/route_paths"
    page("app/groups/[id]/posts/[id]/page.rbx", "GroupPost", "<p>Post</p>")
    write("app/links/route.rb", <<~RUBY)
      module LinksRoute
        def self.get(_operations, _params)
          Response.text(Facet.path("/groups/[id]/posts/[id]", params: {id: 42}))
        end
      end
    RUBY
    build!
    assert_equal "/groups/42/posts/42", Facet.path("/groups/[id]/posts/[id]", params: {id: 42})
    write("lib/duplicate.rb", "Facet.path('/groups/[id]/posts/[id]', params: {id: 42, 'id' => 43})\n")
    output, status = build
    refute status.success?
    assert_match %r{lib/duplicate.rb:1:.*params}, output
  end

  def test_route_path_validates_imported_ruby_from_excluded_directories
    write("app/links/route.rb", <<~RUBY)
      require_relative "../../vendor/links"
      module LinksRoute
        def self.get(_operations, _params)
          Response.text("ok")
        end
      end
    RUBY
    write("vendor/links.rb", "require_relative 'nested'\n")
    write("vendor/nested.rb", "require_relative 'links'\nFacet.path('/missing')\n")
    output, status = build
    refute status.success?
    assert_match %r{vendor/nested.rb:2:.*unknown route}, output
    write("vendor/nested.rb", "require_relative 'links'\n")
    write("app/page.rbx", "require_relative '../vendor/links'\nmodule Home\n  def self.render(*args)\n    <p>Home</p>\n  end\nend\n")
    write("app/links/route.rb", "module LinksRoute\n  def self.get(a, b)\n    Response.text('ok')\n  end\nend\n")
    write("vendor/links.rb", "Facet.path('/missing')\n")
    output, status = build
    refute status.success?
    assert_match %r{vendor/links.rb:1:.*unknown route}, output
    write("app/page.rbx", "module Home\n  def self.render(*args)\n    <p>Home</p>\n  end\nend\n")
    write("app/links/route.rb", "require 'vendor/links'\nmodule LinksRoute\n  def self.get(a, b)\n    Response.text('ok')\n  end\nend\n")
    output, status = build
    refute status.success?
    assert_match %r{vendor/links.rb:1:.*unknown route}, output
    write("app/links/route.rb", "module LinksRoute\n  def self.get(a, b)\n    Response.text('ok')\n  end\nend\n")
    build!
  end

  def test_route_path_validates_kernel_imports_and_autoloads
    write("vendor/links.rb", "Facet.path('/missing')\n")
    imports = [
      "autoload :Links, 'vendor/links'",
      "Kernel.require_relative '../../vendor/links'",
      "::Kernel.require_relative '../../vendor/links'",
      "Kernel.require 'vendor/links'",
      "::Kernel.require 'vendor/links'",
      "self.autoload :Links, 'vendor/links'",
      "SomeModule.autoload :Links, 'vendor/links'"
    ]
    imports.each do |import|
      write("app/links/route.rb", "#{import}\nmodule LinksRoute\n  def self.get(a, b)\n    Response.text('ok')\n  end\nend\n")
      output, status = build
      refute status.success?, import
      assert_match %r{vendor/links.rb:1:.*unknown route}, output
    end
  end

  def test_route_path_runtime_edges
    require_relative "../framework/route_paths"
    assert_equal "/", Facet.path("/")
    assert_equal "/items/%5BID%5D", Facet.path("/items/[ID]")
    assert_equal "/items/42", Facet.path("/items/[id]", params: {id: 42}, query: {})
    assert_equal "/items/value?q=other", Facet.path("/items/[query]", params: {query: "value"}, query: {q: "other"})
    ["", ".", ".."].each do |value|
      assert_raises(ArgumentError) { Facet.path("/items/[id]", params: {id: value}) }
    end
  end

  def test_not_found_view_wraps_unmatched_and_nil_pages_and_respects_json
    write("app/not-found.rbx", <<~RBX)
      module MissingView
        def self.render
          <p>Recovery</p>
        end
      end
    RBX
    layout("app/layout.rbx", "RootLayout", "main")
    layout("app/nested/layout.rbx", "NestedLayout", "article")
    write("app/nested/page.rbx", <<~RBX)
      module NestedPage
        def self.render(_operations, _params)
          nil
        end
      end
    RBX
    write("app/opt/route.rb", <<~RUBY)
      module OptRoute
        def self.get(_operations, _params, request)
          request.not_found.no_store
        end
      end
    RUBY
    build!
    opted = dispatch("GET", "/opt")
    assert_equal [404, "text/html; charset=utf-8", "<!doctype html>\n<main><p>Recovery</p></main>"], opted.take(3)
    assert_equal "no-store", opted.last
    assert_equal [404, "text/plain; charset=utf-8", "Not found"], dispatch("GET", "/opt", accept: "application/json").take(3)
    ["/missing", "/nested"].each do |path|
      assert_equal [404, "text/html; charset=utf-8", "<!doctype html>\n<main><p>Recovery</p></main>"], dispatch("GET", path).take(3)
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
        def self.get(_operations, _params, request)
          request.not_found.no_store
        end
      end
    RUBY
    write("app/explicit/route.rb", <<~RUBY)
      module ExplicitRoute
        def self.get(_operations, _params)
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
        def self.render(content)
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
        def self.render(_operations, params)
          <Label text={params.fetch("id")} />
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
        def self.render(_operations, _params)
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
      .photo { background: URL("https://example.com/*/image.png"); mask: url(https://example.com/a\)/*/image.png); }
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
        def self.render(_operations, _params)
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
        def self.render(_operations, _params)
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
        def self.render(_operations, _params)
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
        def self.render(_operations, _params)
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
        def self.render(_operations, _params)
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
        def self.render(_operations, _params)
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
    page("app/items/[id]/page.rbx", "ItemPage", '<p>{params.fetch("id")}</p>')
    write("app/items/search/route.rb", <<~RUBY)
      module SearchRoute
        def self.get(_operations, _params)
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
    page("app/items/[id]/page.rbx", "ItemPage", '<p>{params.fetch("id")}</p>')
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
    page("app/items/[id]/page.rbx", "ItemPage", '<p>item {params.fetch("id")}</p>')
    write("app/items/[id]/route.rb", <<~RUBY)
      module ItemRoute
        def self.post(_operations, params, _form)
          Response.text("dynamic post " + params.fetch("id"))
        end
        def self.put(operations, params, form)
          Response.json([operations, params["id"], form["id"]], 201)
        end
        def self.patch(operations, params, form, request)
          Response.json([params["id"], form["id"], request.accepts_json?], 202)
        end
        def self.delete(operations, params, form)
          Response.json([params["id"], form["id"]], 200)
        end
      end
    RUBY
    write("app/items/special/route.rb", <<~RUBY)
      module SpecialRoute
        def self.get(_operations, _params)
          Response.text("static get")
        end
        def self.post(_operations, _params, _form)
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
        def self.get(operations, _params); Response.text(operations); end
      end
    RUBY
    build!
    assert_equal "no database", dispatch("GET", "/")[2]
  end

  def test_plain_post_gets_operations_path_params_and_form_data
    write("app/items/[id]/route.rb", <<~RUBY)
      module ItemRoute
        def self.post(operations, params, form)
          Response.json({"operations" => operations, "id" => params["id"], "title" => form["title"]}, 201)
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
    page("app/items/[id]/page.rbx", "ItemPage", '<p>{params.fetch("id")}</p>')
    write("app/items/[id]/route.rb", <<~RUBY)
      module ItemRoute
        def self.post(_operations, params, form)
          Response.redirect("/items/" + params.fetch("id") + "/" + form.fetch("tab"))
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
    write("app/items/[slug]/route.rb", <<~RUBY)
      module ItemRoute
        def self.get(_operations, _params)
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
        def self.post(_operations, params, form, request)
          if request.accepts_json?
            Response.json({"id" => params.fetch("id"), "title" => form.fetch("title")}, 201)
          else
            Response.redirect("/items/" + params.fetch("id"))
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
        def self.get(operations, _params)
          Response.json(operations)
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
        def self.post(_operations, _params, _form, request)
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

  def write(relative_path, source)
    path = File.join(@root, relative_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, source)
  end

  def page(path, name, markup)
    write(path, <<~RUBY)
      module #{name}
        def self.render(_operations, params)
          #{markup}
        end
      end
    RUBY
  end

  def layout(path, name, tag)
    write(path, <<~RUBY)
      module #{name}
        def self.render(content)
          <#{tag}>{content}</#{tag}>
        end
      end
    RUBY
  end

  def build(root = @root)
    Open3.capture2e(RbConfig.ruby, File.join(FRAMEWORK, "build_routes.rb"), root)
  end

  def build!(root = @root)
    output, status = build(root)
    assert status.success?, output
  end

  def dispatch(method, path, form = {}, root: @root, accept: "", serialize: false)
    env = {"ROUTE_REQUEST" => JSON.generate([method, path, form, accept])}
    env["SERIALIZE_RESPONSE"] = "1" if serialize
    output, status = Open3.capture2e(env, RbConfig.ruby, "-I", FRAMEWORK, "-e", DISPATCH, File.join(root, "build", "server.rb"))
    assert status.success?, output
    JSON.parse(output)
  end
end
