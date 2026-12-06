require_relative "support/route_fixture"
require_relative "../framework/facet"

class RoutePathsTest < Minitest::Test
  include RouteFixture

  def test_helpers_and_link_use_the_runtime_mount
    page("app/my-app/page.rbx", "MountedPage", "<p>Page</p>")
    page("app/page.rbx", "HomePage", '<Link to="/my-app" query={{q: "a & b"}}>Go</Link>')
    build!
    Facet::BasePath.configure("/my-app")
    ENV["FACET_BASE_PATH"] = "/my-app"
    assert_equal "/my-app?q=a+b", Facet.path("/", query: {q: "a b"})
    assert_equal "/my-app/my-app", Facet.path("/my-app")
    assert_equal "/my-app/assets/global.css", Facet.asset_path("global.css")
    assert_equal "/my-app/assets/adapters/markdown_preview.js", Facet.asset_path("adapters/markdown_preview.js")
    assert_includes dispatch("GET", "/my-app")[2], '<a href="/my-app/my-app?q=a+%26+b">Go</a>'
  ensure
    Facet::BasePath.configure("/")
    ENV.delete("FACET_BASE_PATH")
  end

  def test_load_time_urls_use_the_configured_mount
    page("app/items/[id]/page.rbx", "ItemPage", "<p>Item</p>")
    write("app/route.rb", <<~'RUBY')
      module RootRoute
        ITEM = Facet.path("/items/[id]", params: {id: 7})
        CSS = Facet.asset_path("global.css")
        def self.get(_request)
          Response.text("#{ITEM} #{CSS}")
        end
      end
    RUBY
    build!
    ENV["FACET_BASE_PATH"] = "/my-app"
    assert_equal "/my-app/items/7 /my-app/assets/global.css", dispatch("GET", "/my-app")[2]
  ensure
    ENV.delete("FACET_BASE_PATH")
  end

  def test_mounted_root_path_is_an_independent_mutable_string
    Facet::BasePath.configure("/my-app")
    path = Facet.path("/")
    path << "/changed"
    assert_equal "/my-app/changed", path
    assert_equal "/my-app", Facet.path("/")
  ensure
    Facet::BasePath.configure("/")
  end

  def test_posts_search_results_include_mounted_public_paths
    page("app/posts/[id]/page.rbx", "PostPage", "<p>Post</p>")
    write("app/api/search/route.rb", File.read(File.expand_path("../examples/posts/app/api/search/route.rb", __dir__)))
    write("application.rb", <<~RUBY)
      Post = Struct.new(:id, :title)
      Posts = Struct.new(:unused) do
        def search_posts(query, limit)
          [Post.new(42, "Ruby")]
        end
      end
      Operations = Struct.new(:posts)
      Application = Facet::Application.new(operations: ->(_) { Operations.new(Posts.new) })
    RUBY
    build!
    ENV["FACET_BASE_PATH"] = "/my-app"
    response = dispatch("GET", "/my-app/api/search", {"q" => "Ruby"})
    assert_equal 200, response.first
    assert_equal [{"id" => 42, "title" => "Ruby", "path" => "/my-app/posts/42"}], JSON.parse(response[2])
  ensure
    ENV.delete("FACET_BASE_PATH")
  end

  def test_root_asset_path
    assert_equal "/assets/global.css", Facet.asset_path("global.css")
  end

  def test_route_paths_encode_segments_and_query
    page("app/posts/[id]/page.rbx", "PostPage", "<p>{request.params[\"id\"]}</p>")
    write("app/links/route.rb", <<~RUBY)
      module LinksRoute
        def self.get(_request)
          Response.text(Facet.path("/posts/[id]", params: {id: "a/b + café"}, query: {tab: "comments", q: "ruby & wasm"}))
        end
      end
    RUBY
    build!
    assert_equal "/posts/a%2Fb%20%2B%20caf%C3%A9?tab=comments&q=ruby+%26+wasm", dispatch("GET", "/links")[2]
  end

  def test_link_renders_native_anchor_with_encoded_path_and_escaped_attributes
    page("app/posts/[id]/page.rbx", "PostPage", "<p>Post</p>")
    page("app/page.rbx", "HomePage", <<~'RBX'.strip)
      <Link to="/posts/[id]" params={{id: "a/b + café"}} query={{q: "ruby & wasm"}} class="post" target="_blank" aria-label={"Open & read"}><strong>{"Read <post>"}</strong></Link>
    RBX
    build!
    assert_equal "<!doctype html>\n" + '<a href="/posts/a%2Fb%20%2B%20caf%C3%A9?q=ruby+%26+wasm" class="post" target="_blank" aria-label="Open &amp; read"><strong>Read &lt;post&gt;</strong></a>', dispatch("GET", "/")[2]
  end

  def test_link_evaluates_attributes_in_source_order_and_omits_empty_query
    page("app/posts/[id]/page.rbx", "PostPage", "<p>Post</p>")
    page("app/page.rbx", "HomePage", <<~'RBX'.strip)
      <Link class={identifier = "first"} to="/posts/[id]" params={{id: identifier}} query={{}}>Post</Link>
    RBX
    build!
    assert_includes dispatch("GET", "/")[2], '<a href="/posts/first" class="first">Post</a>'
  end

  def test_link_formats_attributes_before_later_expressions_mutate_values
    page("app/page.rbx", "HomePage", <<~'RBX'.strip)
      <Link to="/" title={title = +"Before"} data-change={title.replace("After")}>Home</Link>
    RBX
    build!
    assert_includes dispatch("GET", "/")[2], '<a href="/" title="Before" data-change="After">Home</a>'
  end

  def test_link_accepts_multiline_params_with_following_attribute
    page("app/posts/[id]/page.rbx", "PostPage", "<p>Post</p>")
    page("app/page.rbx", "HomePage", <<~'RBX'.strip)
      <Link to="/posts/[id]" params={
        {id: "42"} # route segment
      } class="post">Post</Link>
    RBX
    build!
    assert_includes dispatch("GET", "/")[2], '<a href="/posts/42" class="post">Post</a>'
  end

  def test_link_params_use_render_method_scope
    page("app/posts/[id]/[part]/page.rbx", "PostPage", "<p>Post</p>")
    write("app/page.rbx", <<~'RBX')
      module HomePage
        def self.render(_request)
          link(12)
        end

        def self.link(rate)
          <Link to="/posts/[id]/[part]" params={{id: rate /2, part: rate /3}}>Post</Link>
        end
      end
    RBX
    build!
    assert_includes dispatch("GET", "/")[2], '<a href="/posts/6/4">Post</a>'
  end

  def test_consecutive_multiline_links_preserve_ruby_source_lines
    write("app/page.rbx", <<~'RBX')
      module HomePage
        def self.render(_request)
          <main>
            <Link
              title={__LINE__} to="/">
              <span>{__LINE__}</span>
            </Link>
            <Link
              title={__LINE__} to="/">
              {__LINE__}
            </Link>
            <p>{__LINE__}</p>
          </main>
        end
      end
    RBX
    build!
    assert_includes dispatch("GET", "/")[2], '<main><a href="/" title="5"><span>6</span></a><a href="/" title="9">10</a><p>12</p></main>'
  end

  def test_link_requires_literal_params_hash
    page("app/posts/[id]/page.rbx", "PostPage", "<p>Post</p>")
    page("app/page.rbx", "HomePage", '<Link to="/posts/[id]" params={values}>Post</Link>')
    output, status = build
    refute status.success?
    assert_match(/params must be a literal hash/, output)
  end

  def test_link_accepts_a_ruby_literal_route_pattern
    page("app/page.rbx", "HomePage", '<Link to={"/"}>Home</Link>')
    build!
    assert_includes dispatch("GET", "/")[2], '<a href="/">Home</a>'
  end

  def test_unrelated_html_link_open_calls_are_not_route_links
    page("app/page.rbx", "HomePage", '<p>Home</p>')
    write("lib/custom.rb", <<~RUBY)
      module AppViews
        module HTML
          def self.link_open(attrs); attrs.fetch(:markup); end
        end
        MARKUP = HTML.link_open({markup: "<a>"})
      end
    RUBY
    write("shared/custom.rbx", <<~RBX)
      module OtherViews
        module HTML
          def self.link_open(attrs); attrs.fetch(:markup); end
        end
        MARKUP = HTML.link_open({markup: "<a>"})
      end
    RBX
    write("app/page.rbx", "require_relative \"../shared/custom.rbx\"\nmodule HomePage\n  def self.render(a, b)\n    <p>Home</p>\n  end\nend\n")
    build!
  end

  def test_link_rejects_computed_patterns
    page("app/page.rbx", "HomePage", '<Link to={path}>Home</Link>')
    output, status = build
    refute status.success?
    assert_match(/Link requires a literal route pattern/, output)
  end

  def test_authored_dynamic_absolute_link_helper_builds_and_renders
    write("app/page.rbx", <<~'RBX')
      module HomePage
        def self.render(_request)
          props = {"to" => "/"}
          HTML::Fragment.new(::HTML.link_open({**props}) + "Home</a>")
        end
      end
    RBX
    build!
    assert_includes dispatch("GET", "/")[2], '<a href="/">Home</a>'
  end

  def test_link_rejects_href_overrides
    ["href", "HREF"].each do |attribute|
      page("app/page.rbx", "HomePage", "<Link to=\"/\" #{attribute}=\"/elsewhere\">Home</Link>")
      output, status = build
      refute status.success?
      assert_match(/Link owns href/, output)
    end
  end

  def test_invalid_link_reports_opening_line_in_imported_view
    page("app/posts/[id]/page.rbx", "PostPage", "<p>Post</p>")
    write("app/page.rbx", "require_relative \"../shared/links.rbx\"\nmodule HomePage\n  def self.render(a, b)\n    <p>Home</p>\n  end\nend\n")
    [ ['to="/missing"', 'unknown route'], ['to="/posts/[id]" params={{wrong: 1}}', 'params'] ].each do |props, message|
      write("shared/links.rbx", "module Links\n  def self.render\n    <div>\n      <Link\n        #{props}>Link</Link>\n    </div>\n  end\nend\n")
      output, status = build
      refute status.success?
      assert_match %r{shared/links.rbx:4:.*#{message}}, output
    end
  end

  def test_invalid_route_path_reports_original_ruby_location
    write("app/links/route.rb", <<~RUBY)
      module LinksRoute
        def self.get(_request)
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
        def self.render(_request)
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

  def test_route_path_requires_a_page_or_handler_in_a_directory_with_settings
    write("app/private/route.rb", <<~RUBY)
      module PrivateRoute
        SETTINGS = {cache_control: "no-store"}
      end
    RUBY
    write("lib/link.rb", "Facet.path('/private')\n")
    output, status = build
    refute status.success?
    assert_match %r{lib/link.rb:1: unknown route pattern "/private"}, output

    page("app/private/page.rbx", "PrivatePage", "<p>Private</p>")
    build!
    status, _, _, _, _, cache_control = dispatch("GET", "/private")
    assert_equal 200, status
    assert_equal "no-store", cache_control
  end

  def test_route_path_requires_literal_patterns_and_exact_parameter_names
    write("app/posts/[id]/route.rb", <<~RUBY)
      module PostRoute
        def self.post(_request)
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
        def self.get(_request)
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
        def self.get(_request)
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
        def self.get(_request)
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

  def test_route_path_validates_app_ruby_with_computed_import
    write("app/links/route.rb", <<~RUBY)
      require File.expand_path('../../vendor/links', __dir__)
      module LinksRoute
        def self.get(_request)
          Response.text('ok')
        end
      end
    RUBY
    write("vendor/links.rb", "Facet.path('/missing')\n")
    output, status = build
    refute status.success?
    assert_match %r{vendor/links.rb:1:.*unknown route}, output
    write("app/links/route.rb", "module LinksRoute\n  def self.get(_request)\n    Response.text('ok')\n  end\nend\n")
    output, status = build
    refute status.success?
    assert_match %r{vendor/links.rb:1:.*unknown route}, output
  end

  def test_route_path_validation_excludes_root_tests_and_generated_files
    write("test/fixture.rb", "Facet.path('/missing')\n")
    write("node_modules/package/source.rb", "Facet.path('/missing')\n")
    write("build/generated.rb", "Facet.path('/missing')\n")
    page("app/page.rbx", "HomePage", "<p>Home</p>")
    build!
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

end
