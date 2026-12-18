require "minitest/autorun"
require "fileutils"
require "stringio"
require "tmpdir"
require "timeout"
require_relative "../framework/http"
require_relative "../framework/response"

module Routes
  def self.dispatch(method, path, form, operations, accept, cookies, _report = nil)
    return Response.text(Request.new(accept, cookies).cookie("session")) if path == "/cookie"
    return Response.text("ignored", 204) if path == "/no-content"
    if path == "/tags"
      return Response.json([form["tag"], form.fetch("missing", "fallback"), form.get_all("tag"), form.get_all("missing")])
    end
    return Response.new(422, "text/html", "<body>Invalid</body>") if path == "/html"
    Response.json({"method" => method, "path" => path, "form" => form, "operations" => operations, "accept" => accept})
  end
end

class HTTPTest < Minitest::Test
  HOST = "127.0.0.1:3000"
  ORIGIN = "http://#{HOST}"

  def test_mount_dispatches_only_paths_inside_the_base_path
    Facet::BasePath.configure("/my-app")
    ["/my-app", "/my-app/"].each do |path|
      assert_equal "/", JSON.parse(read("GET #{path} HTTP/1.1\r\nHost: #{HOST}\r\n\r\n").body).fetch("path")
    end
    response = read("GET /my-app/items/23?sort=post+title HTTP/1.1\r\nHost: #{HOST}\r\n\r\n")
    assert_equal ["/items/23", {"sort" => "post title"}], JSON.parse(response.body).values_at("path", "form")
    ["/items", "/my-application/items"].each do |path|
      result = read("GET #{path} HTTP/1.1\r\nHost: #{HOST}\r\n\r\n")
      assert_equal [404, "Not found"], [result.code, result.body]
    end
    assert_includes HTTP.with_live_reload(Response.new(200, "text/html", "hi"), "abc").body, "/my-app/__facet/version"
  ensure
    Facet::BasePath.configure("/") if defined?(Facet::BasePath)
  end

  def test_base_path_validation
    ["", "my-app", "/my-app/", "/a//b", "/.", "/a/..", "/a%20b", "/a?b", "/é"].each do |value|
      error = assert_raises(ArgumentError) { Facet::BasePath.configure(value) }
      assert_includes error.message, "FACET_BASE_PATH"
    end
    assert_equal "/a-b/_~.123", Facet::BasePath.configure("/a-b/_~.123")
    assert_equal "/other", Facet::BasePath.parse("/other")
    assert_equal "/a-b/_~.123", Facet::BasePath.current
  ensure
    Facet::BasePath.configure("/")
  end

  def test_mount_applies_to_writes_assets_and_reload_endpoint
    Facet::BasePath.configure("/my-app")
    body = "name=hello+world"
    result = read("POST /my-app/items/7 HTTP/1.1\r\nHost: #{HOST}\r\nOrigin: #{ORIGIN}\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}")
    assert_equal ["/items/7", {"name" => "hello world"}], JSON.parse(result.body).values_at("path", "form")
    Dir.mktmpdir do |build|
      FileUtils.mkdir_p(File.join(build, "assets"))
      File.write(File.join(build, "assets", "global.css"), "body {}")
      request = "GET /my-app/assets/global.css HTTP/1.1\r\nHost: #{HOST}\r\n\r\n"
      assert_equal "body {}", HTTP.read_request(StringIO.new(request), build, ORIGIN, "fixture").body
    end
    request = "GET /my-app/__facet/version HTTP/1.1\r\nHost: #{HOST}\r\n\r\n"
    assert_equal "abc", HTTP.read_request(StringIO.new(request), ".", ORIGIN, "fixture", "abc").body
  ensure
    Facet::BasePath.configure("/")
  end

  def test_write_method_framing_and_origin
    %w[PUT PATCH DELETE].each do |method|
      base = "#{method} /items HTTP/1.1\r\nHost: #{HOST}\r\n"
      assert_equal 403, read(base + "\r\n").code
      assert_equal 403, read(base + "Origin: http://wrong\r\n\r\n").code
      headers = base + "Origin: #{ORIGIN}\r\n"
      if method != "DELETE"
        assert_equal 400, read(headers + "Content-Type: application/x-www-form-urlencoded\r\n\r\n").code
        assert_equal 415, read(headers + "Content-Length: 0\r\n\r\n").code
      else
        assert_equal 200, read(headers + "\r\n").code
        assert_equal 200, read(headers + "Content-Length: 0\r\n\r\n").code
      end
      assert_equal 415, read(headers + "Content-Length: 1\r\n\r\nx").code
      response = read(headers + "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: 7\r\n\r\na=x%2By")
      assert_equal "x+y", JSON.parse(response.body).fetch("form").fetch("a")
      head = HTTP::RequestHead.new(headers + "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: 0", ORIGIN, HOST)
      assert head.keep_alive?
    end
  end

  def test_https_origin_uses_configured_public_host
    response = HTTP.read_request(StringIO.new("GET /items HTTP/1.1\r\nHost: blog.example\r\n\r\n"), ".", "https://blog.example", "fixture")
    assert_equal 200, response.code
    assert_equal "/items", JSON.parse(response.body).fetch("path")
  end

  def test_cookie_boundary
    assert_equal "123", read("GET /cookie HTTP/1.1\r\nHost: #{HOST}\r\nCookie: theme=light; session=123\r\n\r\n").body
    assert_equal "", Request.new("", "session=123; session=456").cookie("session")
    socket = StringIO.new
    response = Response.redirect("/").with_cookie("session=123; Path=/; HttpOnly")
    HTTP.write_response(socket, response)
    assert_includes socket.string.lines, "Set-Cookie: session=123; Path=/; HttpOnly\r\n"
    assert_raises(ArgumentError) { Response.redirect("/").with_cookie("ok\r\nInjected: bad") }
  end

  def test_multiple_cookies_survive_response_copies_reload_and_https
    response = Response.new(200, 'text/html', '<p>ok</p>')
      .with_cookie('theme=dark; Path=/')
      .with_session_cookie('session=abc; Path=/')
      .no_store
    response = HTTP.with_live_reload(response, 'abc')
    server, client = Socket.pair(:UNIX, :STREAM, 0)
    connection = HTTP::Connection.new(server, 'https://example.test', nil, nil, 0)
    connection.finish(response)
    connection.write
    output = client.read
    assert_includes output, "Set-Cookie: theme=dark; Path=/; Secure\r\n"
    assert_includes output, "Set-Cookie: session=abc; Path=/; Secure\r\n"
    assert_includes output, "Cache-Control: no-store\r\n"
  ensure
    server&.close unless server&.closed?
    client&.close
  end

  def test_response_like_objects_serialize_and_support_live_reload
    response = Struct.new(:code, :type, :body, :location, :set_cookie, :cache_control, :session_cookie)
      .new(422, "text/html", "<p>Invalid</p>", "/next", "theme=dark", "no-store", "session=abc")

    head = HTTP.response_head(response, false)
    refute_includes head, "Vary: Accept"
    assert_includes head, "Set-Cookie: theme=dark\r\n"
    page = HTTP.with_live_reload(response, "abc")
    assert_instance_of Response, page
    assert_equal 422, page.code
    assert_includes page.body, "/__facet/version"
    assert_includes HTTP.response_head(page, false), "Set-Cookie: session=abc\r\n"
    refute_includes HTTP.response_head(page, false), "Vary: Accept"
  end

  def test_private_response_keeps_no_store_after_live_reload
    response = Response.new(200, "text/html", "<main>Draft</main>").no_store
    socket = StringIO.new
    HTTP.write_response(socket, HTTP.with_live_reload(response, "abc"))
    assert_includes socket.string.lines, "Cache-Control: no-store\r\n"
  end

  def test_reload_version_is_only_reserved_in_development
    request = "GET /__facet/version HTTP/1.1\r\nHost: #{HOST}\r\n\r\n"
    assert_equal "abc", HTTP.read_request(StringIO.new(request), ".", ORIGIN, "fixture", "abc").body
    assert_equal "/__facet/version", JSON.parse(read(request).body).fetch("path")
  end

  def test_live_reload_preserves_html_errors_and_leaves_json_alone
    response = Response.new(422, "text/html", "<body>Invalid</body>")
    page = HTTP.with_live_reload(response, "abc")
    assert_equal 422, page.code
    assert_includes page.body, response.body
    json = Response.json({"error" => "Invalid"}, 422)
    assert_same json, HTTP.with_live_reload(json, "abc")
  end

  def test_reload_is_added_to_get_html_but_never_post_html
    get = HTTP.read_request(StringIO.new("GET /html HTTP/1.1\r\nHost: #{HOST}\r\n\r\n"), ".", ORIGIN, "fixture", "abc")
    body = "title=hello"
    request = "POST /html HTTP/1.1\r\nHost: #{HOST}\r\nOrigin: #{ORIGIN}\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"
    post = HTTP.read_request(StringIO.new(request), ".", ORIGIN, "fixture", "abc")
    assert_includes get.body, "/__facet/version"
    assert_equal "<body>Invalid</body>", post.body
  end

  def test_live_reload_preserves_inline_scripts_and_comments
    html = <<~HTML
      <!doctype html>
      <html><body><script>const closingTag = "</body>";</script></body></html>
      <!-- literal </body> in a trailing comment -->
    HTML
    response = Response.new(200, "text/html", html)

    page = HTTP.with_live_reload(response, "abc")

    assert_includes page.body, '<script>const closingTag = "</body>";</script>'
    assert_includes page.body, "<!-- literal </body> in a trailing comment -->"
    assert_includes page.body, "/__facet/version"
  end

  def test_dispatches_the_path_and_decoded_query_separately
    response = read("GET /items/23?sort=post+title HTTP/1.1\r\nHost: #{HOST}\r\n\r\n")

    assert_equal 200, response.code
    assert_equal({"method" => "GET", "path" => "/items/23", "form" => {"sort" => "post title"}, "operations" => "fixture", "accept" => ""},
                 JSON.parse(response.body))
  end

  def test_decodes_a_same_origin_urlencoded_post_with_a_charset
    response = post("title=Hello+world&body=caf%C3%A9",
                    type: "application/x-www-form-urlencoded; charset=UTF-8", accept: "application/json")

    assert_equal 200, response.code
    assert_equal({"title" => "Hello world", "body" => "café"}, JSON.parse(response.body).fetch("form"))
    assert_equal "application/json", JSON.parse(response.body).fetch("accept")
  end

  def test_unescaped_form_keeps_literal_equals_and_empty_fields
    assert_equal({"title" => "a=b"}, JSON.parse(post("title=a=b").body).fetch("form"))
    assert_equal({"title" => ""}, JSON.parse(post("title").body).fetch("form"))
    assert_equal({"" => ""}, JSON.parse(post("=").body).fetch("form"))
    response = read("GET /items?title=a=b HTTP/1.1\r\nHost: #{HOST}\r\n\r\n")
    assert_equal({"title" => "a=b"}, JSON.parse(response.body).fetch("form"))
  end

  def test_get_all_reads_the_original_submission_after_a_scalar_edit
    form = Facet::FormData.new([["tag", +" one "], ["tag", +" two "]])
    form["tag"].strip!
    form.get_all("tag").first.strip!
    assert_equal "two", form["tag"]
    assert_equal [" one ", " two "], form.get_all("tag")
  end

  def test_preserves_repeated_post_fields_in_submission_order
    data = "tag=ruby&other=x&tag=&tag=web%2Bassembly&tag=ruby"
    request = "POST /tags HTTP/1.1\r\nHost: #{HOST}\r\nOrigin: #{ORIGIN}\r\n" +
              "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: #{data.bytesize}\r\n\r\n#{data}"
    response = read(request)
    assert_equal 200, response.code
    assert_equal ["ruby", "fallback", ["ruby", "", "web+assembly", "ruby"], []], JSON.parse(response.body)
  end

  def test_rejects_a_different_host_or_missing_or_foreign_origin
    assert_equal 403, post("title=hello", host: "localhost:3000").code
    assert_equal 403, post("title=hello", origin: nil).code
    assert_equal 403, post("title=hello", origin: "http://example.invalid").code
  end

  def test_rejects_unsupported_or_incomplete_request_bodies
    assert_equal 415, post("{}", type: "application/json").code
    assert_equal 400, post("title=hello", length: 50).code
    assert_equal 413, post("", length: 65_537).code
  end

  def test_rejects_duplicate_headers_and_transfer_encoding
    assert_equal 400, read("GET / HTTP/1.1\r\nHost: #{HOST}\r\nhost: #{HOST}\r\n\r\n").code
    assert_equal 400, read("POST / HTTP/1.1\r\nHost: #{HOST}\r\nTransfer-Encoding: chunked\r\n\r\n").code
  end

  def test_rejects_ambiguous_request_and_header_separators
    assert_equal 400, read("GET\t/ HTTP/1.1\r\nHost: #{HOST}\r\n\r\n").code
    assert_equal 400, read("GET / HTTP/1.1\r\nHost : #{HOST}\r\n\r\n").code
    assert_equal 400, read("GET / HTTP/1.1\r\nHost: #{HOST}\x00\r\n\r\n").code
    assert_equal 400, read("GET / HTTP/1.1\r\nHost: #{HOST}\r\nContent-Length: 1\r\n\r\na").code
  end

  def test_serves_only_framework_and_compiled_client_assets
    Dir.mktmpdir("facet-assets") do |build|
      FileUtils.mkdir_p(File.join(build, "assets", "client"))
      wasm = "\x00asm\xFF".b
      File.binwrite(File.join(build, "assets", "client", "component.wasm"), wasm)
      File.write(File.join(build, "assets", "private.txt"), "fixture")
      File.write(File.join(build, "assets", "facet.js"), "export const facet = true;\n")
      File.write(File.join(build, "assets", "ruby-jsx.js"), "retired")
      File.write(File.join(build, "assets", "enhanced_form.mjs"), "export const form = true;\n")
      File.write(File.join(build, "assets", "focus_ref.mjs"), "export const focus = true;\n")
      File.write(File.join(build, "assets", "js_interop.mjs"), "export const jsInterop = true;\n")
      File.write(File.join(build, "assets", "client_tree.mjs"), "export const clientTree = true;\n")
      File.write(File.join(build, "assets", "stderr.mjs"), "export function routeStderr() {}\n")
      File.write(File.join(build, "assets", "dom_keys.mjs"), "export function nodeKey() {}\n")
      File.write(File.join(build, "assets", "ownership.mjs"), "export function ownedBy() {}\n")
      File.write(File.join(build, "assets", "portal.mjs"), "export function createPortalManager() {}\n")
      File.write(File.join(build, "assets", "portal_runtime.mjs"), "export function createPortalTargetListeners() {}\n")
      File.write(File.join(build, "assets", "portal_target.mjs"), "export function resolvePortalTarget() {}\n")
      File.write(File.join(build, "assets", "portal_content.mjs"), "export function createPortalContent() {}\n")
      File.write(File.join(build, "assets", "range_patch.mjs"), "export function patchRange() {}\n")

      request = ->(path) { HTTP.read_request(StringIO.new("GET #{path} HTTP/1.1\r\nHost: #{HOST}\r\n\r\n"), build, ORIGIN, "fixture") }
      script = request.call("/assets/facet.js")
      assert_equal 200, script.code
      assert_equal "text/javascript; charset=utf-8", script.type
      assert_equal "export const facet = true;\n", script.body
      focus = request.call("/assets/focus_ref.mjs")
      assert_equal 200, focus.code
      assert_equal "text/javascript; charset=utf-8", focus.type
      assert_equal "export const focus = true;\n", focus.body
      form = request.call("/assets/enhanced_form.mjs")
      assert_equal 200, form.code
      assert_equal "text/javascript; charset=utf-8", form.type
      assert_equal "export const form = true;\n", form.body
      interop = request.call("/assets/js_interop.mjs")
      assert_equal 200, interop.code
      assert_equal "text/javascript; charset=utf-8", interop.type
      assert_equal "export const jsInterop = true;\n", interop.body
      tree = request.call("/assets/client_tree.mjs")
      assert_equal 200, tree.code
      assert_equal "text/javascript; charset=utf-8", tree.type
      assert_equal "export const clientTree = true;\n", tree.body
      stderr = request.call("/assets/stderr.mjs")
      assert_equal 200, stderr.code
      assert_equal "text/javascript; charset=utf-8", stderr.type
      assert_equal "export function routeStderr() {}\n", stderr.body
      keys = request.call("/assets/dom_keys.mjs")
      assert_equal 200, keys.code
      assert_equal "text/javascript; charset=utf-8", keys.type
      assert_equal "export function nodeKey() {}\n", keys.body
      ownership = request.call("/assets/ownership.mjs")
      assert_equal 200, ownership.code
      assert_equal "text/javascript; charset=utf-8", ownership.type
      assert_equal "export function ownedBy() {}\n", ownership.body
      portal = request.call("/assets/portal.mjs")
      assert_equal 200, portal.code
      assert_equal "text/javascript; charset=utf-8", portal.type
      assert_equal "export function createPortalManager() {}\n", portal.body
      portal_runtime = request.call("/assets/portal_runtime.mjs")
      assert_equal 200, portal_runtime.code
      assert_equal "text/javascript; charset=utf-8", portal_runtime.type
      assert_equal "export function createPortalTargetListeners() {}\n", portal_runtime.body
      portal_target = request.call("/assets/portal_target.mjs")
      assert_equal 200, portal_target.code
      assert_equal "text/javascript; charset=utf-8", portal_target.type
      assert_equal "export function resolvePortalTarget() {}\n", portal_target.body
      portal_content = request.call("/assets/portal_content.mjs")
      assert_equal 200, portal_content.code
      assert_equal "text/javascript; charset=utf-8", portal_content.type
      assert_equal "export function createPortalContent() {}\n", portal_content.body
      range_patch = request.call("/assets/range_patch.mjs")
      assert_equal 200, range_patch.code
      assert_equal "text/javascript; charset=utf-8", range_patch.type
      assert_equal "export function patchRange() {}\n", range_patch.body
      assert_equal 404, request.call("/assets/ruby-jsx.js").code

      asset = HTTP.asset(build, "client/component.wasm")
      assert_equal 200, asset.code
      assert_equal "application/wasm", asset.type
      assert_equal wasm, asset.body
      %w[client/missing.wasm private.txt client/../private.txt].each do |name|
        assert_equal 404, HTTP.asset(build, name).code
      end
    end
  end

  def test_serves_built_app_adapters_as_javascript
    Dir.mktmpdir("facet-adapters") do |build|
      FileUtils.mkdir_p(File.join(build, "assets/adapters"))
      script = "export function mount() {}"
      File.write(File.join(build, "assets/adapters/markdown_preview.js"), script)
      File.write(File.join(build, "assets/adapters/internal.txt"), "fixture")

      response = HTTP.asset(build, "adapters/markdown_preview.js")
      assert_equal 200, response.code
      assert_equal "text/javascript; charset=utf-8", response.type
      assert_equal script, response.body
      assert_equal 404, HTTP.asset(build, "adapters/missing.js").code
      assert_equal 404, HTTP.asset(build, "adapters/../facet.js").code
      assert_equal 404, HTTP.asset(build, "adapters/internal.txt").code
    end
  end

  def test_serves_the_two_css_assets_only_when_built
    Dir.mktmpdir("facet-style-assets") do |build|
      FileUtils.mkdir_p(File.join(build, "assets"))
      request = ->(name) do
        stream = StringIO.new("GET /assets/#{name} HTTP/1.1\r\nHost: #{HOST}\r\n\r\n")
        HTTP.read_request(stream, build, ORIGIN, "fixture")
      end

      %w[global.css modules.css].each do |name|
        assert_equal 404, request.call(name).code
        File.write(File.join(build, "assets", name), "body { color: red }")
        response = request.call(name)
        assert_equal 200, response.code
        assert_equal "text/css; charset=utf-8", response.type
        assert_equal "body { color: red }", response.body
      end
      File.write(File.join(build, "assets", "other.css"), "body { color: blue }")
      assert_equal 404, request.call("other.css").code
    end
  end

  def test_writes_the_byte_length_and_location
    socket = StringIO.new
    HTTP.write_response(socket, Response.text("café", 201))

    assert_equal "HTTP/1.1 201 Created\r\nContent-Type: text/plain; charset=utf-8\r\n" \
                 "Content-Length: 5\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\ncafé",
                 socket.string

    socket = StringIO.new
    HTTP.write_response(socket, Response.redirect("/items/42"))
    assert_includes socket.string.lines, "Location: /items/42\r\n"
  end

  def test_response_rejects_control_characters_in_content_type
    ["\r", "\n", "\x00", "\x1f", "\x7f"].each do |control|
      error = assert_raises(ArgumentError) { Response.new(200, "text/plain#{control}", "") }
      assert_includes error.message, "Content-Type"
    end
  end

  def test_redirect_rejects_control_characters_in_location
    ["\r", "\n", "\x00", "\x1f", "\x7f"].each do |control|
      error = assert_raises(ArgumentError) { Response.redirect("/items/42#{control}") }
      assert_includes error.message, "Location"
    end
  end

  def test_response_keeps_validated_header_values
    type = +"text/plain;\tcharset=utf-8"
    location = +"/items/42"
    response = Response.new(303, type, "", location)
    type.replace("text/html")
    location.replace("/items/43")

    assert_equal "text/plain;\tcharset=utf-8", response.type
    assert_equal "/items/42", response.location
    assert_predicate response.type, :frozen?
    assert_predicate response.location, :frozen?
  end

  def test_persistent_connections_handle_idle_clients_and_partial_requests
    with_server do |port|
      host = "127.0.0.1:#{port}"
      TCPSocket.open("127.0.0.1", port) do |held|
        held.write("GET /held HTTP/1.1\r\nHost: #{host}\r\n")

        TCPSocket.open("127.0.0.1", port) do |active|
          active.write("GET /first HTTP/1.1\r\nHost: #{host}\r\n\r\n")
          headers, body = socket_response(active)
          assert_equal "keep-alive", headers.fetch("connection")
          assert_equal "/first", JSON.parse(body).fetch("path")

          held.write("\r\n")
          _headers, body = socket_response(held)
          assert_equal "/held", JSON.parse(body).fetch("path")

          active.write("POST /tags HTTP/1.1\r\nHost: #{host}\r\nOrigin: http://#{host}\r\n" \
                       "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: 8\r\n\r\n" \
                       "tag=rubyGET /last HTTP/1.1\r\nHost: #{host}\r\nConnection: keep-alive, CLOSE\r\n\r\n")
          headers, body = socket_response(active)
          assert_equal "keep-alive", headers.fetch("connection")
          assert_equal "ruby", JSON.parse(body).first

          headers, body = socket_response(active)
          assert_equal "/last", JSON.parse(body).fetch("path")
          assert_equal "close", headers.fetch("connection")
          assert_nil active.read(1)
        end
      end
    end
  end

  def test_large_response_finishes_before_the_next_pipelined_response
    Dir.mktmpdir("facet-large-asset") do |build|
      FileUtils.mkdir_p(File.join(build, "assets"))
      asset = (0...100_000).map { |i| (i % 251).chr }.join.b
      File.binwrite(File.join(build, "assets", "facet.js"), asset)

      with_server(build) do |port|
        host = "127.0.0.1:#{port}"
        TCPSocket.open("127.0.0.1", port) do |client|
          client.write("GET /assets/facet.js HTTP/1.1\r\nHost: #{host}\r\n\r\n" \
                       "GET /next HTTP/1.1\r\nHost: #{host}\r\nConnection: close\r\n\r\n")
          headers, body = socket_response(client)
          assert_equal "HTTP/1.1 200 OK\r\n", headers.fetch("status")
          assert_equal asset, body.b
          assert_equal "keep-alive", headers.fetch("connection")

          headers, body = socket_response(client)
          assert_equal "HTTP/1.1 200 OK\r\n", headers.fetch("status")
          assert_equal "/next", JSON.parse(body).fetch("path")
          assert_equal "close", headers.fetch("connection")
          assert_nil client.read(1)
        end
      end
    end
  end

  def test_no_content_response_can_precede_another_response_on_the_same_socket
    with_server do |port|
      host = "127.0.0.1:#{port}"
      TCPSocket.open("127.0.0.1", port) do |client|
        client.write("GET /no-content HTTP/1.1\r\nHost: #{host}\r\n\r\n" \
                     "GET /next HTTP/1.1\r\nHost: #{host}\r\nConnection: close\r\n\r\n")
        headers, body = socket_response(client)
        assert_equal "HTTP/1.1 204 No Content\r\n", headers.fetch("status")
        refute headers.key?("content-length")
        assert_empty body

        _headers, body = socket_response(client)
        assert_equal "/next", JSON.parse(body).fetch("path")
      end
    end
  end

  def test_rejected_request_writes_once_before_closing
    server, client = Socket.pair(:UNIX, :STREAM, 0)
    writes_after_close = 0
    original_write = server.method(:write_nonblock)
    server.define_singleton_method(:write_nonblock) do |*args, **kwargs|
      writes_after_close += 1 if closed?
      original_write.call(*args, **kwargs)
    end
    supervisor = Object.new
    supervisor.define_singleton_method(:stopping?) { false }
    supervisor.define_singleton_method(:schedule) do |connection, head, body|
      HTTP::ProductionJob.new(connection, head, body, 0).reject
    end
    connection = HTTP::Connection.new(server, ORIGIN, HTTP::Dispatcher.new(".", "fixture"), supervisor, 0)
    client.write("GET / HTTP/1.1\r\nHost: #{HOST}\r\n\r\n")
    connection.read

    headers, body = socket_response(client)
    assert_match(/503/, headers.fetch("status"))
    assert_equal "Service unavailable", body
    assert_equal 0, writes_after_close
  ensure
    server&.close unless server&.closed?
    client&.close unless client&.closed?
  end

  def test_request_duration_stops_before_delivery_and_serialization
    [true, false].each do |production|
      server, client = Socket.pair(:UNIX, :STREAM, 0)
      job = nil
      pool = nil
      if production
        pool = Object.new
        pool.define_singleton_method(:schedule) do |connection, head, body|
          job = HTTP::ProductionJob.new(connection, head, body, 0)
        end
        pool.define_singleton_method(:stopping?) { false }
      end
      connection = HTTP::Connection.new(server, ORIGIN, HTTP::Dispatcher.new(".", "fixture"), pool, 0)
      now = 10.0
      response_head = HTTP.method(:response_head)
      serialize = lambda do |*args, **kwargs|
        now += 2
        response_head.call(*args, **kwargs)
      end

      output, = capture_io do
        with_stub(Process, :clock_gettime, ->(_clock) { now }) do
          with_stub(HTTP, :response_head, serialize) do
            client.write("GET / HTTP/1.1\r\nHost: #{HOST}\r\nConnection: close\r\n\r\n")
            connection.read
            if production
              now += 1
              job.run(".", "fixture")
              now += 3
              job.deliver(false)
            end
          end
        end
      end
      headers, _body = socket_response(client)
      assert_equal "HTTP/1.1 200 OK\r\n", headers.fetch("status")
      event = JSON.parse(output)
      assert_equal headers.fetch("x-request-id"), event.fetch("request_id")
      assert_equal(production ? 1000.0 : 0.0, event.fetch("duration_ms"))
    ensure
      server&.close unless server&.closed?
      client&.close
    end
  end

  def test_new_request_gets_one_completion_window_after_idle
    server, client = Socket.pair(:UNIX, :STREAM, 0)
    connection = HTTP::Connection.new(server, ORIGIN, HTTP::Dispatcher.new(".", "fixture"), nil, 0)
    with_clock(10.0) do
      client.write("GET /first HTTP/1.1\r\nHost: #{HOST}\r\n\r\n")
      connection.read
      socket_response(client)
    end

    with_clock(14.0) do
      client.write("GET /next")
      connection.read
      assert_equal 19.0, connection.deadline
    end
    with_clock(18.0) do
      client.write(" HTTP/1.1\r\n")
      connection.read
      assert_equal 19.0, connection.deadline
    end
  ensure
    server&.close
    client&.close
  end

  def test_pipelined_partial_request_keeps_its_existing_deadline
    server, client = Socket.pair(:UNIX, :STREAM, 0)
    connection = HTTP::Connection.new(server, ORIGIN, HTTP::Dispatcher.new(".", "fixture"), nil, 0)
    with_clock(10.0) do
      client.write("GET /first HTTP/1.1\r\nHost: #{HOST}\r\n\r\nGET /next")
      connection.read
      socket_response(client)
    end
    with_clock(14.0) do
      client.write(" HTTP/1.1\r\n")
      connection.read
      assert_equal 15.0, connection.deadline
    end
  ensure
    server&.close
    client&.close
  end

  def test_accept_sets_deadline_from_accept_time
    server, client = Socket.pair(:UNIX, :STREAM, 0)
    listener = Object.new
    listener.define_singleton_method(:accept_nonblock) { |exception:| server }
    http_server = HTTP::Server.new(listener, ORIGIN, HTTP::Dispatcher.new(".", "fixture"))
    with_clock(20.0) do
      http_server.send(:accept_connection)
      connections = http_server.instance_variable_get(:@connections)
      assert_equal 25.0, connections.fetch(server.fileno).deadline
    end
  ensure
    server&.close
    client&.close
  end

  def test_ready_connections_expiring_during_a_batch_are_closed_before_io
    [:read, :write].each do |action|
      listener, listener_peer = Socket.pair(:UNIX, :STREAM, 0)
      first, first_peer = Socket.pair(:UNIX, :STREAM, 0)
      expired, expired_peer = Socket.pair(:UNIX, :STREAM, 0)
      sockets = [first, expired]
      now = 0.0
      selected = false
      calls = []
      connections = sockets.map do |socket|
        connection = Object.new
        connection.define_singleton_method(:socket) { socket }
        connection.define_singleton_method(:deadline) { 5.0 }
        connection.define_singleton_method(:waiting?) { false }
        connection.define_singleton_method(:writing?) { action == :write }
        connection.define_singleton_method(:read) do |*|
          if selected
            calls << socket
            now = 5.0
          end
        end
        connection.define_singleton_method(:write) do |*|
          calls << socket
          now = 5.0
        end
        connection
      end
      listener.define_singleton_method(:accept_nonblock) { |exception:| sockets.shift }
      select_count = 0
      select_ready = lambda do |*_args|
        select_count += 1
        if select_count <= 2
          [[listener], []]
        elsif select_count == 3
          selected = true
          action == :read ? [[first, expired], []] : [[], [first, expired]]
        else
          throw :finished
        end
      end
      clock = ->(_clock) { now }
      factory = ->(*_args) { connections.shift }
      catch(:finished) do
        with_stub(Process, :clock_gettime, clock) do
          with_stub(IO, :select, select_ready) do
            with_stub(HTTP::Connection, :new, factory) do
              HTTP.serve(listener, ".", ORIGIN, "fixture", "")
            end
          end
        end
      end
      assert_equal [first], calls, "expired socket received #{action}"
      assert_predicate expired, :closed?
    ensure
      [listener, listener_peer, first, first_peer, expired, expired_peer].each { |socket| socket&.close unless socket&.closed? }
    end
  end

  private

  def with_stub(object, name, replacement)
    original = object.method(name)
    object.define_singleton_method(name, replacement)
    yield
  ensure
    object.define_singleton_method(name, original)
  end

  def with_clock(now)
    original = Process.method(:clock_gettime)
    Process.define_singleton_method(:clock_gettime) { |_clock| now }
    yield
  ensure
    Process.define_singleton_method(:clock_gettime, original)
  end

  def with_server(build = ".")
    listener = TCPServer.new("127.0.0.1", 0)
    port = listener.addr[1]
    thread = Thread.new { HTTP.serve(listener, build, "http://127.0.0.1:#{port}", "fixture", "") }
    Timeout.timeout(3) { yield port }
  ensure
    thread&.kill
    thread&.join
    listener&.close
  end

  def socket_response(socket)
    headers = {"status" => socket.gets}
    while (line = socket.gets) && line != "\r\n"
      key, value = line.split(":", 2)
      headers[key.downcase] = value.strip
    end
    [headers, socket.read(headers.fetch("content-length", "0").to_i)]
  end


  def read(request)
    HTTP.read_request(StringIO.new(request), ".", ORIGIN, "fixture")
  end

  def post(body, origin: ORIGIN, host: HOST, type: "application/x-www-form-urlencoded", length: body.bytesize, accept: nil)
    headers = ["Host: #{host}", "Content-Type: #{type}", "Content-Length: #{length}"]
    headers << "Origin: #{origin}" if origin
    headers << "Accept: #{accept}" if accept
    read((["POST /items HTTP/1.1"] + headers).join("\r\n") + "\r\n\r\n" + body)
  end
end
