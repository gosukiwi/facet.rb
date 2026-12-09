# frozen_string_literal: false

# Starts the posts server and makes requests for HTTP integration tests.
module PostsHTTPServer
  include DisposableDatabase

  APP = File.expand_path('../..', __dir__)
  SERVER = File.join(APP, 'build/server')
  MAIL_FROM = 'posts@example.org'.freeze

  private

  def assert_default_metadata(html)
    head = html[%r{<head>(.*?)</head>}m, 1]
    assert_equal 1, head.scan(/<title>/).length
    assert_includes head, '<title>Facet.rb Posts</title>'
    refute_match(/<meta (?:name="description"|property="og:)/, head)
  end

  def with_running_posts_server(environment: 'production', base_path: '/', loopback: false)
    with_database do |database|
      @database = database
      migrate_database
      start_server(environment: environment, base_path: base_path, loopback: loopback)
      yield
      stop_server
    ensure
      stop_server(verify: false)
    end
  end

  def migrate_database
    command = ENV['FACET_TEST_PG_URL'] ? 'facet' : SERVER
    output, status = Open3.capture2e({ 'FACET_DATABASE' => @database }, command, 'migrate', chdir: APP)
    assert status.success?, output
  end

  def start_server(loopback: false, mail: {}, environment: 'production', base_path: '/')
    @production_server = environment == 'production'
    @port = TCPServer.open('127.0.0.1', 0) { |socket| socket.addr[1] }
    @origin = loopback || !@production_server ? "http://127.0.0.1:#{@port}" : 'https://authors.example'
    env = { 'FACET_ENV' => environment, 'FACET_WORKER' => nil, 'FACET_BIND' => '127.0.0.1', 'FACET_PORT' => @port.to_s,
            'FACET_ORIGIN' => @origin, 'FACET_BASE_PATH' => base_path, 'FACET_DATABASE' => @database,
            'FACET_MAIL_MODE' => nil }.merge(mail)
    args = @production_server ? [] : [@port.to_s]
    @server = IO.popen([env, [SERVER, SERVER], *args], err: %i[child out])
    startup = @production_server ? "Facet.rb at #{@origin} (4 workers)" : "Facet.rb at #{@origin}"
    assert_equal startup, Timeout.timeout(10) { @server.gets&.chomp }
  end

  def stop_server(verify: true)
    server = @server
    return unless server

    @server = nil
    terminate_server(server)
    logs = server.read
    return unless verify && @production_server

    verify_server_logs(logs)
  ensure
    server&.close
  end

  def terminate_server(server)
    Process.kill('TERM', server.pid)
  rescue Errno::ESRCH
    # A failed startup can exit before cleanup signals the server.
  end

  def verify_server_logs(logs)
    refute_empty logs
    requests = logs.lines.map { |line| JSON.parse(line) }.select { |event| event['event'] == 'request' }
    refute_empty requests
    assert(requests.all? { |event| event['status'].is_a?(Integer) && (100..599).cover?(event['status']) })
    refute_match(%r{log-secret|example\.org|correct(?: |\+)horse|password=|session=|postgres(?:ql)?://}i, logs)
    requests
  end

  def get(path, cookie = '', accept: '')
    Net::HTTP.start('127.0.0.1', @port) do |http|
      http.response_body_encoding = Encoding::UTF_8
      http.get(path, { 'Cookie' => cookie, 'Host' => @origin.split('://', 2).last, 'Accept' => accept })
    end
  end

  def authenticate(path, email, password, cookie = '')
    post(path, { 'email' => email, 'password' => password }, cookie)
  end

  def post(path, fields, cookie, origin = @origin, accept: nil)
    uri = URI(@origin + path)
    request = Net::HTTP::Post.new(uri)
    request['Host'] = @origin.split('://', 2).last
    request['Origin'] = origin
    request['Cookie'] = cookie
    request['Accept'] = accept if accept
    request.set_form_data(fields)
    Net::HTTP.start('127.0.0.1', @port) { |http| http.request(request) }
  end
end
