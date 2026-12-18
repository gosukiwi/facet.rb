# frozen_string_literal: true

require 'socket'
require 'uri'
require_relative 'facet/base_path'
require_relative 'facet/dev_version'
require_relative 'request'
require_relative 'form_data'
require_relative 'http_request'
require_relative 'http_dispatcher'
require_relative 'http_reporting'
require_relative 'http_server'
require_relative 'http_loop'
require_relative 'socket_handoff'
require_relative 'production_worker'
require_relative 'production'

# HTTP/1.1 adapter for routes and built assets.
module HTTP # rubocop:disable Metrics/ModuleLength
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

  def self.read_request(socket, build, origin, operations, dev_version = '')
    Dispatcher.new(build, operations, dev_version).read_request(socket, origin)
  end

  def self.dispatch(head, body, build, operations, dev_version)
    Dispatcher.new(build, operations, dev_version).dispatch(head, body)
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
    script = "<script>setInterval(async()=>{try{const r=await fetch('#{version_path}',{cache:'no-store'});" \
             "if(r.ok && await r.text()!=='#{version}') location.reload()}catch{}},500)</script>"
    # The HTML parser handles trailing scripts in the document body.
    Response.copy(response, body: response.body + script)
  end

  JAVASCRIPT_ASSETS = %w[
    facet.js enhanced_form.mjs component_request.mjs native_event.mjs focus_ref.mjs client_tree.mjs dom.mjs dom_keys.mjs
    range_patch.mjs stderr.mjs javascript_adapters.mjs js_interop.mjs ownership.mjs portal.mjs portal_target.mjs
    portal_content.mjs portal_runtime.mjs morphdom.js
    wasi/index.js wasi/wasi.js wasi/wasi_defs.js wasi/fd.js wasi/fs_mem.js wasi/fs_opfs.js wasi/debug.js wasi/strace.js
  ].freeze

  def self.asset(build, name)
    type = asset_type(name)
    return Response.text('Not found', 404) unless type

    file = File.join(build, 'assets', name)
    return Response.text('Not found', 404) unless File.file?(file)

    Response.new(200, type, File.binread(file))
  end

  def self.asset_type(name)
    return 'text/css; charset=utf-8' if %w[global.css modules.css].include?(name)
    return 'application/wasm' if name.match?(%r{\Aclient/[a-z][a-z0-9_]*\.wasm\z})
    return 'text/javascript; charset=utf-8' if JAVASCRIPT_ASSETS.include?(name) ||
                                               name.match?(%r{\Aadapters/[a-z][a-z0-9_]*\.js\z})

    nil
  end
  private_class_method :asset_type

  def self.write_response(socket, response)
    socket.write(response_head(response, false))
    socket.write(response.body) if Response.body_allowed?(response)
  end

  REASONS = {
    200 => 'OK', 201 => 'Created', 204 => 'No Content', 303 => 'See Other', 304 => 'Not Modified',
    400 => 'Bad Request', 401 => 'Unauthorized', 403 => 'Forbidden', 404 => 'Not Found', 413 => 'Content Too Large',
    415 => 'Unsupported Media Type', 417 => 'Expectation Failed', 422 => 'Unprocessable Content',
    429 => 'Too Many Requests',
    500 => 'Internal Server Error', 503 => 'Service Unavailable'
  }.freeze

  def self.response_head(response, keep_alive, secure_cookies: false, request_id: nil)
    head = initial_headers(response, keep_alive, request_id)
    append_header(head, 'Location', response.location)
    append_cookie(head, response.set_cookie, secure_cookies)
    append_cookie(head, response.session_cookie, secure_cookies)
    append_header(head, 'Cache-Control', response.cache_control)
    append_header(head, 'Retry-After', Response.retry_after(response))
    head << "Vary: Accept\r\n" if Response.vary_accept?(response)
    head << "\r\n"
  end

  def self.initial_headers(response, keep_alive, request_id)
    reason = REASONS.fetch(response.code, '')
    head = "HTTP/1.1 #{response.code} #{reason}\r\nContent-Type: ".b
    head << response.type.b << "\r\n"
    head << "Content-Length: #{response.body.bytesize}\r\n" if Response.body_allowed?(response)
    connection = keep_alive ? 'keep-alive' : 'close'
    head << "X-Content-Type-Options: nosniff\r\nConnection: #{connection}\r\n"
    head << "X-Request-Id: #{request_id}\r\n" if request_id
    head
  end
  private_class_method :initial_headers

  def self.append_header(head, name, value)
    head << "#{name}: ".b << value.b << "\r\n" unless value.empty?
  end
  private_class_method :append_header

  def self.append_cookie(head, cookie, secure_cookies)
    return if cookie.empty?

    head << 'Set-Cookie: '.b << cookie.b
    head << '; Secure' if secure_cookies
    head << "\r\n"
  end
  private_class_method :append_cookie
end
