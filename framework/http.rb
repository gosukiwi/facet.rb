require 'socket'
require 'uri'
require_relative 'facet/base_path'
require_relative 'facet/dev_version'
require_relative 'request'
require_relative 'form_data'
require_relative 'http_request'
require_relative 'http_reporting'
require_relative 'http_server'
require_relative 'socket_handoff'
require_relative 'production_worker'
require_relative 'production'

# HTTP/1.1 adapter for routes and built assets.
module HTTP
  def self.run(build, requested_port, operations, dev_version = '')
    server = TCPServer.new('127.0.0.1', requested_port)
    port = server.addr[1].to_i
    origin = "http://127.0.0.1:#{port}"
    $stdout.sync = true
    puts "Facet.rb at #{origin}"
    serve(server, build, origin, operations, dev_version)
  ensure
    server&.close
  end

  def self.read_request(socket, build, origin, operations, dev_version = '', routes = Routes)
    input = RequestBuffer.new(origin)
    loop do
      head = input.next_head
      if head && input.ready?(head)
        return head.error || dispatch(head, input.take_body(head), build, operations, dev_version, routes)
      end

      input.append(socket.readpartial(8192))
    end
  rescue EOFError
    input.empty? ? nil : Response.text('Bad request', 400)
  end

  def self.error_response(head, routes = Routes)
    fallback = Response.text('Internal server error', 500)
    return fallback if head.nil? || Request.new(head.headers.fetch('accept', '')).accepts_json?
    return fallback unless routes.respond_to?(:error_view)

    content = routes.error_view
    content ? Response.html(content, 500) : fallback
  rescue StandardError, ScriptError
    fallback
  end

  def self.dispatch(head, body, build, operations, dev_version, routes = Routes, report = nil)
    method = head.method
    path, query = head.target.split('?', 2)
    path = Facet::BasePath.strip(path)
    unless path
      report.route = 'rejected' if report
      return Response.text('Not found', 404)
    end
    accept = head.headers.fetch('accept', '')
    cookie = head.headers.fetch('cookie', '')
    if !dev_version.empty? && method == 'GET' && path == Facet::DevVersion::PATH
      report.route = 'asset' if report
      return Response.text(dev_version)
    end

    if RequestHead::WRITE_METHODS.include?(method)
      begin
        form = Facet::FormData.new(form_pairs(body))
      rescue ArgumentError
        report.route = 'rejected' if report
        return Response.text('Invalid form data', 400)
      end
      if report && query
        begin
          report.query_pairs = form_pairs(query)
        rescue ArgumentError
          # The query does not affect write dispatch.
        end
      end
      return dispatch_route(routes, method, path, form, operations, accept, cookie, report)
    end

    if method == 'GET' && path.start_with?('/assets/')
      report.route = 'asset' if report
      return asset(build, path.delete_prefix('/assets/'))
    end

    begin
      pairs = query.nil? ? [] : form_pairs(query)
    rescue ArgumentError
      report.route = 'rejected' if report
      return Response.text('Invalid query', 400)
    end
    report.query_pairs = pairs if report
    response = dispatch_route(routes, method, path, pairs.to_h, operations, accept, cookie, report)
    method == 'GET' && !dev_version.empty? ? with_live_reload(response, dev_version) : response
  end

  def self.dispatch_route(routes, method, path, fields, operations, accept, cookie, report)
    if report
      routes.dispatch(method, path, fields, operations, accept, cookie, report)
    else
      routes.dispatch(method, path, fields, operations, accept, cookie)
    end
  end
  private_class_method :dispatch_route

  def self.form_pairs(encoded)
    return [] if encoded.empty?
    return URI.decode_www_form(encoded) unless encoded.ascii_only? && !encoded.match?(/[&+%]/)

    # For one unescaped field, splitting once preserves literal "=" signs.
    key, value = encoded.split('=', 2)
    [[key.force_encoding(Encoding::UTF_8), (value || +'').force_encoding(Encoding::UTF_8)]]
  end

  def self.with_live_reload(response, version)
    return response unless response.type.start_with?('text/html')

    version_path = Facet::DevVersion.path(Facet::BasePath.current)
    script = "<script>setInterval(async()=>{try{const r=await fetch('#{version_path}',{cache:'no-store'});if(r.ok && await r.text()!=='#{version}') location.reload()}catch{}},500)</script>"
    # The HTML parser handles trailing scripts in the document body.
    Response.copy(response, body: response.body + script)
  end

  def self.asset(build, name)
    allowed = ['facet.js', 'enhanced_form.mjs', 'component_request.mjs', 'native_event.mjs', 'focus_ref.mjs', 'javascript_adapters.mjs', 'morphdom.js', 'wasi/index.js', 'wasi/wasi.js', 'wasi/wasi_defs.js',
               'wasi/fd.js', 'wasi/fs_mem.js', 'wasi/fs_opfs.js', 'wasi/debug.js', 'wasi/strace.js']
    client_module = name.match?(%r{\Aclient/[a-z][a-z0-9_]*\.wasm\z})
    adapter = name.match?(%r{\Aadapters/[a-z][a-z0-9_]*\.js\z})
    stylesheet = ['global.css', 'modules.css'].include?(name)
    return Response.text('Not found', 404) unless allowed.include?(name) || client_module || adapter || stylesheet

    file = File.join(build, 'assets', name)
    return Response.text('Not found', 404) unless File.file?(file)

    type = if stylesheet
             'text/css; charset=utf-8'
           elsif client_module
             'application/wasm'
           else
             'text/javascript; charset=utf-8'
           end
    Response.new(200, type, File.binread(file))
  end

  def self.response_has_body?(response)
    Response.body_allowed?(response)
  end

  def self.write_response(socket, response)
    socket.write(response_head(response, false))
    socket.write(response.body) if response_has_body?(response)
  end

  REASONS = { 200 => 'OK', 201 => 'Created', 204 => 'No Content', 303 => 'See Other', 304 => 'Not Modified', 400 => 'Bad Request', 401 => 'Unauthorized', 403 => 'Forbidden',
              404 => 'Not Found', 413 => 'Content Too Large', 415 => 'Unsupported Media Type',
              417 => 'Expectation Failed', 422 => 'Unprocessable Content', 500 => 'Internal Server Error',
              503 => 'Service Unavailable' }.freeze

  def self.response_head(response, keep_alive, secure_cookies = false, request_id = nil)
    reason = REASONS.fetch(response.code, '')
    head = "HTTP/1.1 #{response.code} #{reason}\r\nContent-Type: ".b
    head << response.type.b << "\r\n"
    head << "Content-Length: #{response.body.bytesize}\r\n" if response_has_body?(response)
    head << "X-Content-Type-Options: nosniff\r\nConnection: #{keep_alive ? 'keep-alive' : 'close'}\r\n"
    head << "X-Request-Id: #{request_id}\r\n" if request_id
    head << 'Location: '.b << response.location.b << "\r\n" unless response.location.empty?
    append_cookie(head, response.set_cookie, secure_cookies)
    append_cookie(head, response.session_cookie, secure_cookies)
    head << 'Cache-Control: '.b << response.cache_control.b << "\r\n" unless response.cache_control.empty?
    head << "Vary: Accept\r\n" if Response.vary_accept?(response)
    head << "\r\n"
  end

  def self.append_cookie(head, cookie, secure_cookies)
    return if cookie.empty?

    head << 'Set-Cookie: '.b << cookie.b
    head << '; Secure' if secure_cookies
    head << "\r\n"
  end
  private_class_method :append_cookie
end
