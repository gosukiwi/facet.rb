require_relative "support/route_fixture"

class RouteConstraintsTest < Minitest::Test
  include RouteFixture

  def test_shared_constraint_is_initialized_once_outside_dispatch
    write("app/route.rb", "module RootRoute\n  SETTINGS = {constraints: {id: /[0-9]+/}}\nend\n")
    page("app/first/[id]/page.rbx", "FirstPage", "<p>first</p>")
    page("app/second/[id]/page.rbx", "SecondPage", "<p>second</p>")
    build!

    source = File.read(File.join(@root, "build/server.rb"))
    initialization, dispatch_source = source.split("  def self.dispatch", 2)
    names = initialization.scan(/\b([A-Z][A-Z0-9_]*) = Regexp\.new\(/).flatten
    assert_equal 1, names.size
    assert_equal 2, dispatch_source.scan(/\b#{Regexp.escape(names.first)}\.match\?\(/).size
    refute_includes dispatch_source, "Regexp.new("
    assert_equal 200, dispatch("GET", "/first/42").first
    assert_equal 404, dispatch("GET", "/second/no").first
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

end
