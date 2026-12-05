require "minitest/autorun"
require "fileutils"
require "stringio"
require "tmpdir"
require "timeout"
require_relative "../framework/http"
require_relative "../framework/response"

module Routes
  def self.dispatch(method, path, form, operations, accept, cookies)
    return Response.text(Request.new(accept, cookies).cookie("session")) if path == "/cookie"
    return Response.text("ignored", 204) if path == "/no-content"
    if path == "/held-handler"
      operations.fetch("started") << operations.fetch("slot")
      operations.fetch("release").pop
      return Response.text(operations.fetch("slot"))
    end
    return Response.text(operations.fetch("slot")) if path == "/handler-slot"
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

      request = ->(path) { HTTP.read_request(StringIO.new("GET #{path} HTTP/1.1\r\nHost: #{HOST}\r\n\r\n"), build, ORIGIN, "fixture") }
      script = request.call("/assets/facet.js")
      assert_equal 200, script.code
      assert_equal "text/javascript; charset=utf-8", script.type
      assert_equal "export const facet = true;\n", script.body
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

  def test_handler_pool_bounds_dispatch_and_preserves_response_order
    started = Queue.new
    release = Queue.new
    operations = %w[first second].map { |slot| {"slot" => slot, "started" => started, "release" => release} }

    with_server(operations) do |port|
      host = "127.0.0.1:#{port}"
      hold = "GET /held-handler HTTP/1.1\r\nHost: #{host}\r\n\r\n"
      fast = "GET /handler-slot HTTP/1.1\r\nHost: #{host}\r\n\r\n"
      TCPSocket.open("127.0.0.1", port) do |first|
        first.write(hold + fast)
        first_slot = started.pop

        TCPSocket.open("127.0.0.1", port) do |second|
          second.write(fast)
          assert_includes operations.map { |slot| slot.fetch("slot") } - [first_slot], socket_response(second)[1]
          assert_nil IO.select([first], nil, nil, 0)

          second.write(hold)
          second_slot = started.pop
          refute_equal first_slot, second_slot

          TCPSocket.open("127.0.0.1", port) do |queued|
            queued.write(fast)
            assert_nil IO.select([queued], nil, nil, 0.05)
            2.times { release << true }
            assert_equal first_slot, socket_response(first)[1]
            assert_equal second_slot, socket_response(second)[1]
            assert_includes %w[first second], socket_response(first)[1]
            assert_includes %w[first second], socket_response(queued)[1]
          end
        end
      end
    ensure
      2.times { release << true }
    end
  end

  private

  def with_server(operations = ["fixture"])
    listener = TCPServer.new("127.0.0.1", 0)
    port = listener.addr[1]
    thread = Thread.new { HTTP.serve(listener, ".", "http://127.0.0.1:#{port}", operations, "", false) }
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
