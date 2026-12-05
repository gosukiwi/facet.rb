require "socket"
require "uri"
require_relative "request"
require_relative "form_data"
require_relative "http_request"
require_relative "http_server"
require_relative "http_handlers"

# HTTP/1.1 adapter for routes and built assets.
module HTTP
  def self.run(build, requested_port, handler_operations, dev_version = "")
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

    serve(server, build, origin, handler_operations, dev_version, production)
  end

  def self.request_concurrency
    value = ENV.fetch("FACET_REQUEST_CONCURRENCY", "1")
    unless value.match?(/\A[0-9]{1,3}\z/) && value.to_i.between?(1, MAX_CONNECTIONS)
      raise "FACET_REQUEST_CONCURRENCY must be between 1 and #{MAX_CONNECTIONS}"
    end
    value.to_i
  end

  def self.route_response(head, body, build, origin, operations, dev_version, production)
    response = head.error || dispatch(head, body, build, operations, dev_version)
    if origin.start_with?("https://") && !response.set_cookie.empty?
      response = response.with_cookie(response.set_cookie + "; Secure")
    end
    puts "request status=#{response.code}" if production
    response
  end

  def self.route_error(error, production)
    warn(production ? "request status=500" : error.message)
    Response.text("Internal server error", 500)
  end

  def self.read_request(socket, build, origin, operations, dev_version = "", routes = Routes)
    input = RequestBuffer.new(origin)
    loop do
      head = input.next_head
      if head && input.ready?(head)
        return head.error || dispatch(head, input.take_body(head), build, operations, dev_version, routes)
      end
      input.append(socket.readpartial(8192))
    end
  rescue EOFError
    input.empty? ? nil : Response.text("Bad request", 400)
  end

  def self.dispatch(head, body, build, operations, dev_version, routes = Routes)
    method = head.method
    path, query = head.target.split("?", 2)
    accept = head.headers.fetch("accept", "")
    cookie = head.headers.fetch("cookie", "")

    if !dev_version.empty? && method == "GET" && path == "/__facet/version"
      return Response.text(dev_version)
    end

    if method == "POST"
      begin
        form = Facet::FormData.new(form_pairs(body))
      rescue ArgumentError
        return Response.text("Invalid form data", 400)
      end
      return routes.dispatch(method, path, form, operations, accept, cookie)
    end

    return asset(build, path.delete_prefix("/assets/")) if method == "GET" && path.start_with?("/assets/")

    begin
      fields = query.nil? ? {} : form_pairs(query).to_h
    rescue ArgumentError
      return Response.text("Invalid query", 400)
    end
    response = routes.dispatch(method, path, fields, operations, accept, cookie)
    method == "GET" && !dev_version.empty? ? with_live_reload(response, dev_version) : response
  end

  def self.form_pairs(encoded)
    return [] if encoded.empty?
    return URI.decode_www_form(encoded) unless encoded.ascii_only? && !encoded.match?(/[&+%]/)

    # For one unescaped field, splitting once preserves literal "=" signs.
    key, value = encoded.split("=", 2)
    [[key.force_encoding(Encoding::UTF_8), (value || +"").force_encoding(Encoding::UTF_8)]]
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

  def self.response_has_body?(response)
    response.code >= 200 && response.code != 204 && response.code != 304
  end

  def self.write_response(socket, response)
    socket.write(response_head(response, false))
    socket.write(response.body) if response_has_body?(response)
  end

  REASONS = {200 => "OK", 201 => "Created", 204 => "No Content", 303 => "See Other", 304 => "Not Modified", 400 => "Bad Request", 401 => "Unauthorized", 403 => "Forbidden",
               404 => "Not Found", 413 => "Content Too Large", 415 => "Unsupported Media Type",
               417 => "Expectation Failed", 422 => "Unprocessable Content", 500 => "Internal Server Error"}.freeze

  def self.response_head(response, keep_alive)
    reason = REASONS.fetch(response.code, "")
    head = "HTTP/1.1 #{response.code} #{reason}\r\nContent-Type: #{response.type}\r\n"
    head << "Content-Length: #{response.body.bytesize}\r\n" if response_has_body?(response)
    head << "X-Content-Type-Options: nosniff\r\nConnection: #{keep_alive ? 'keep-alive' : 'close'}\r\n"
    head << "Location: #{response.location}\r\n" unless response.location.empty?
    head << "Set-Cookie: #{response.set_cookie}\r\n" unless response.set_cookie.empty?
    head << "Cache-Control: #{response.cache_control}\r\n" unless response.cache_control.empty?
    head << "\r\n"
  end
end
