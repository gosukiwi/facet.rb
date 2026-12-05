require "minitest/autorun"
require "socket"
require "tmpdir"
require "json"
require "timeout"
require_relative "../framework/test_server"

class WriteRoutesTest < Minitest::Test
  def test_compiled_write_routes_over_http
    skip "Set SPINEL_DIR for the compiled route test" unless ENV["SPINEL_DIR"]

    app = File.expand_path("fixtures/write_routes", __dir__)
    Dir.mktmpdir("facet-write-routes") do |workspace|
      Facet::TestServer.new(app, workspace).run do |origin|
        host = origin.delete_prefix("http://")
        _, port = host.split(":")
        TCPSocket.open("127.0.0.1", port.to_i) do |socket|
          cases = [
            ["PUT", "id=first&id=second", 201, ["fixture", "a/b", ["first", "second"], "yes", true]],
            ["PATCH", "id=hello%2Bworld", 202, ["a/b", "hello+world"]],
            ["DELETE", nil, 200, ["a/b", []]]
          ]
          cases.each do |method, body, status, expected|
            headers = ["#{method} /items/a%2Fb HTTP/1.1", "Host: #{host}", "Origin: #{origin}",
                       "Accept: application/json", "Cookie: token=yes", "Connection: keep-alive"]
            headers.concat(["Content-Type: application/x-www-form-urlencoded", "Content-Length: #{body.bytesize}"]) if body
            socket.write(headers.join("\r\n") + "\r\n\r\n" + body.to_s)
            result = read_response(socket)
            assert_equal status, result[0]
            assert_equal expected, JSON.parse(result[1])
            assert_equal "keep-alive", result[2]["connection"]
          end
        end
        status, = request(host, "DELETE /items/a HTTP/1.1\r\nHost: #{host}\r\nConnection: close\r\n\r\n")
        assert_equal 403, status
      end
    end
  end

  private

  def request(host, data)
    _, port = host.split(":")
    TCPSocket.open("127.0.0.1", port.to_i) do |socket|
      socket.write(data)
      status, body, = read_response(socket)
      [status, body]
    end
  end

  def read_response(socket)
    Timeout.timeout(5) do
      status_line = socket.gets("\r\n")
      raise "server closed before response" unless status_line
      headers = {}
      while (line = socket.gets("\r\n")) && line != "\r\n"
        name, value = line.split(":", 2)
        headers[name.downcase] = value.strip
      end
      length = Integer(headers.fetch("content-length", "0"))
      body = socket.read(length)
      raise "incomplete response body" unless body&.bytesize == length
      [status_line.split.fetch(1).to_i, body, headers]
    end
  end
end
