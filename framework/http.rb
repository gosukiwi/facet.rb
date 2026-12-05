require "socket"
require "uri"
require_relative "request"
require_relative "form_data"

# HTTP adapter. Serves one request per connection.
module HTTP
  def self.run(build, requested_port, operations, dev_version = "")
    production = ENV.fetch("FACET_ENV", "") == "production"
    bind = "127.0.0.1"
    configured_origin = ""
    if production
      raise "Production requires a release build" unless dev_version.empty?
      bind = ENV.fetch("FACET_BIND")
      raise "FACET_BIND must name a bind address" if bind.strip.empty?
      configured_origin = ENV.fetch("FACET_ORIGIN")
      unless configured_origin.match?(%r{\Ahttps?://[a-zA-Z0-9.\-]+(:[0-9]+)?\z})
        raise "FACET_ORIGIN must contain an HTTP(S) scheme and host with optional port"
      end
      port_setting = ENV.fetch("FACET_PORT")
      unless port_setting.match?(/\A[0-9]{1,5}\z/) && port_setting.to_i.between?(1, 65535)
        raise "FACET_PORT must be between 1 and 65535"
      end
      requested_port = port_setting.to_i
    end
    server = TCPServer.new(bind, requested_port)
    port = server.addr[1].to_i
    origin = configured_origin.empty? ? "http://127.0.0.1:#{port}" : configured_origin
    $stdout.sync = true
    puts "Facet.rb at #{origin}"

    while true
      socket = server.accept
      begin
        response = read_request(socket, build, origin, operations, dev_version)
        unless response.nil?
          puts "request status=#{response.code}" if production
          if origin.start_with?("https://") && !response.set_cookie.empty?
            response = response.with_cookie(response.set_cookie + "; Secure")
          end
          write_response(socket, response)
        end
      rescue IOError, SystemCallError
        # A client can close the connection before the response is written.
      rescue StandardError => error
        warn(production ? "request status=500" : error.message)
        write_response(socket, Response.text("Internal server error", 500))
      ensure
        socket.close
      end
    end
  end

  def self.read_request(socket, build, origin, operations, dev_version = "", routes = Routes)
    line = socket.gets(8192)
    return nil if line.nil?
    return Response.text("Bad request", 400) unless line.end_with?("\r\n")

    request = line.strip.split(" ")
    return Response.text("Bad request", 400) unless request.length == 3 && request[2] == "HTTP/1.1"
    method, target = request
    path, query = target.split("?", 2)
    return Response.text("Bad request", 400) unless path.start_with?("/")

    headers = {}
    header_bytes = 0
    while true
      line = socket.gets(8192)
      return Response.text("Bad request", 400) if line.nil? || !line.end_with?("\r\n")
      break if line == "\r\n"

      header_bytes += line.bytesize
      return Response.text("Bad request", 400) if header_bytes > 16_384

      key, value = line.split(":", 2)
      return Response.text("Bad request", 400) if value.nil? || headers.key?(key.downcase)

      headers[key.downcase] = value.strip
    end

    expected_host = origin.delete_prefix("https://").delete_prefix("http://")
    return Response.text("Forbidden", 403) unless headers["host"] == expected_host
    return Response.text("Bad request", 400) if headers.key?("transfer-encoding")

    if !dev_version.empty? && method == "GET" && path == "/__facet/version"
      return Response.text(dev_version)
    end

    if method == "POST"
      return Response.text("Forbidden", 403) unless headers["origin"] == origin
      media_type = headers.fetch("content-type", "").split(";", 2).first.to_s.strip.downcase
      return Response.text("Unsupported media type", 415) unless media_type == "application/x-www-form-urlencoded"

      length = headers.fetch("content-length", "")
      return Response.text("Bad request", 400) unless length.match?(/\A[0-9]{1,6}\z/)
      size = length.to_i
      return Response.text("Request too large", 413) if size > 65_536

      body = socket.read(size)
      return Response.text("Bad request", 400) if body.nil? || body.bytesize != size
      begin
        form = Facet::FormData.new(URI.decode_www_form(body))
      rescue ArgumentError
        return Response.text("Invalid form data", 400)
      end
      return routes.dispatch(method, path, form, operations, headers.fetch("accept", ""), headers.fetch("cookie", ""))
    end

    if method == "GET" && path.start_with?("/assets/")
      return asset(build, path.delete_prefix("/assets/"))
    end

    begin
      fields = URI.decode_www_form(query.to_s).to_h
    rescue ArgumentError
      return Response.text("Invalid query", 400)
    end
    response = routes.dispatch(method, path, fields, operations, headers.fetch("accept", ""), headers.fetch("cookie", ""))
    method == "GET" && !dev_version.empty? ? with_live_reload(response, dev_version) : response
  end

  def self.with_live_reload(response, version)
    return response unless response.type.start_with?("text/html")

    script = "<script>setInterval(async()=>{try{const r=await fetch('/__facet/version',{cache:'no-store'});if(r.ok && await r.text()!=='#{version}') location.reload()}catch{}},500)</script>"
    # The HTML parser handles trailing scripts in the document body.
    Response.new(response.code, response.type, response.body + script, response.location, response.set_cookie, response.cache_control)
  end

  def self.asset(build, name)
    allowed = ["facet.js", "component_request.mjs", "morphdom.js", "wasi/index.js", "wasi/wasi.js", "wasi/wasi_defs.js",
               "wasi/fd.js", "wasi/fs_mem.js", "wasi/fs_opfs.js", "wasi/debug.js", "wasi/strace.js"]
    client_module = name.match?(%r{\Aclient/[a-z][a-z0-9_]*\.wasm\z})
    stylesheet = name == "global.css" || name == "modules.css"
    return Response.text("Not found", 404) unless allowed.include?(name) || client_module || stylesheet

    file = File.join(build, "assets", name)
    return Response.text("Not found", 404) unless File.file?(file)

    type = if stylesheet
      "text/css; charset=utf-8"
    elsif client_module
      "application/wasm"
    else
      "text/javascript; charset=utf-8"
    end
    Response.new(200, type, File.binread(file))
  end

  def self.write_response(socket, response)
    reasons = {200 => "OK", 201 => "Created", 303 => "See Other", 400 => "Bad Request", 401 => "Unauthorized", 403 => "Forbidden",
               404 => "Not Found", 413 => "Content Too Large", 415 => "Unsupported Media Type",
               422 => "Unprocessable Content", 500 => "Internal Server Error"}
    reason = reasons.fetch(response.code, "")
    head = "HTTP/1.1 #{response.code} #{reason}\r\n" +
           "Content-Type: #{response.type}\r\n" +
           "Content-Length: #{response.body.bytesize}\r\n" +
           "X-Content-Type-Options: nosniff\r\nConnection: close\r\n"
    head += "Location: #{response.location}\r\n" unless response.location.empty?
    head += "Set-Cookie: #{response.set_cookie}\r\n" unless response.set_cookie.empty?
    head += "Cache-Control: #{response.cache_control}\r\n" unless response.cache_control.empty?
    socket.write(head + "\r\n")
    socket.write(response.body)
  end
end
