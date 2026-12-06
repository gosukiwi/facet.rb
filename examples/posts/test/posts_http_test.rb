# frozen_string_literal: false

require 'minitest/autorun'
require 'net/http'
require 'json'
require 'socket'
require 'open3'
require 'timeout'
require_relative 'disposable_database'
require 'sqlite3'
require_relative '../../../framework/test_web_driver'

class PostsHTTPTest < Minitest::Test
  include DisposableDatabase

  APP = File.expand_path('..', __dir__)
  SERVER = File.join(APP, 'build/server')
  MAIL_FROM = 'posts@example.org'.freeze

  def test_production_requires_an_explicit_bind_address
    skip 'Build the posts app first' unless File.executable?(SERVER)
    TCPServer.open('127.0.0.1', 0) do |reserved|
      env = { 'FACET_ENV' => 'production', 'FACET_BIND' => '', 'FACET_PORT' => reserved.addr[1].to_s,
              'FACET_ORIGIN' => 'https://authors.example', 'FACET_DATABASE' => ':memory:' }
      output, status = Open3.capture2e(env, [SERVER, SERVER])
      refute status.success?
      assert_includes output, 'FACET_BIND'
    end
  end

  def test_account_workflow_across_independent_clients_and_restart
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |database|
      @database = database
      migrate_database
      start_server
      assert_equal 'ok', get('/health?private=log-secret').body
      assert_equal '404', get('/__facet/version').code
      refute_includes get('/signup').body, '/__facet/version'
      assert_includes get('/signup').body, 'autocomplete="new-password"'
      assert_includes get('/login').body, 'autocomplete="current-password"'
      assert_includes authenticate('/signup', 'invalid', 'nothing').body, 'valid email'
      signup = authenticate('/signup', 'author@example.org', 'correct horse')
      assert_equal '303', signup.code
      first = signup.fetch('Set-Cookie').split(';').first
      assert_includes signup.fetch('Set-Cookie'), '; Secure'
      assert_match(/HttpOnly/, signup.fetch('Set-Cookie'))
      assert_includes get('/account', first).body, 'signed in as author'
      assert_includes get('/account').body, 'href="/signup"'
      assert_includes authenticate('/signup', 'AUTHOR@example.org', 'correct horse').body, 'already'
      assert_includes authenticate('/login', 'author@example.org', 'wrong').body, 'Invalid'
      rotated = authenticate('/login', 'author@example.org', 'correct horse',
                             first).fetch('Set-Cookie').split(';').first
      refute_equal first, rotated
      assert_includes get('/account', first).body, 'href="/signup"'
      stop_server
      start_server
      assert_includes get('/account', rotated).body, 'signed in as author'
      assert_equal '403', post('/logout', {}, rotated, 'http://other.invalid').code
      assert_includes get('/account', rotated).body, 'signed in as author'
      assert_includes post('/logout', {}, rotated).fetch('Set-Cookie'), 'Max-Age=0'
      assert_includes get('/account', rotated).body, 'href="/signup"'
      fresh = authenticate('/login', 'author@example.org', 'correct horse').fetch('Set-Cookie').split(';').first
      if ENV['FACET_TEST_PG_URL']
        PG.connect(@database) { |db| db.exec('UPDATE sessions SET expires_at = 0') }
      else
        SQLite3::Database.new(@database) { |db| db.execute('UPDATE sessions SET expires_at = 0') }
      end
      assert_includes get('/account', fresh).body, 'href="/signup"'
      stop_server
    ensure
      stop_server(verify: false)
    end
  end

  def test_native_draft_workflow_and_public_read_boundaries
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |database|
      @database = database
      migrate_database
      start_server
      owner = authenticate('/signup', 'owner@example.org', 'correct horse').fetch('Set-Cookie').split(';').first
      other = authenticate('/signup', 'other@example.org', 'correct horse').fetch('Set-Cookie').split(';').first
      assert_equal '404', get('/posts/999999999999999999').code
      guest_drafts = get('/posts/mine')
      assert_equal '/login', guest_drafts['Location']
      assert_equal 'no-store', guest_drafts.fetch('Cache-Control')
      owner_drafts = get('/posts/mine', owner)
      assert_includes owner_drafts.body, 'action="/posts"'
      assert_equal 'no-store', owner_drafts.fetch('Cache-Control')
      attributes = { 'title' => 'Private unique Éclair', 'body' => 'Owner draft' }
      assert_equal '401', post('/posts', attributes, '').code
      assert_equal '401', post('/api/posts', attributes, '').code
      assert_equal '422', post('/posts', { 'title' => 'Incomplete' }, owner).code
      created = post('/posts', attributes.merge('author_id' => '2', 'published' => '1'), owner)
      assert_equal '303', created.code
      detail = created.fetch('Location')
      api_detail = "/api#{detail}"
      assert_includes get('/posts/mine', owner).body, attributes.fetch('title')
      refute_includes get('/posts/mine', other).body, attributes.fetch('title')
      first_detail = get(detail, owner)
      assert_includes first_detail.body, attributes.fetch('body')
      assert_includes first_detail.body, 'Draft created.'
      reloaded_detail = get(detail, owner)
      refute_includes reloaded_detail.body, 'Draft created.'
      assert_equal 'no-store', reloaded_detail.fetch('Cache-Control')
      assert_equal '200', get(api_detail, owner).code
      ['', other].each do |visitor|
        missing = get('/posts/999999999999999999', visitor)
        hidden = get(detail, visitor)
        assert_equal '404', hidden.code
        assert_equal missing.body, hidden.body
        assert_includes missing.body, 'Page not found'
        assert_equal 'no-store', hidden.fetch('Cache-Control')
        assert_equal 'no-store', missing.fetch('Cache-Control')
        hidden_json = get(detail, visitor, accept: 'application/json')
        missing_json = get('/posts/999999999999999999', visitor, accept: 'application/json')
        assert_equal '404', hidden_json.code
        assert_equal missing_json.body, hidden_json.body
        assert_equal 'no-store', hidden_json.fetch('Cache-Control')
        assert_equal 'no-store', missing_json.fetch('Cache-Control')
        assert_equal 'Accept', hidden_json.fetch('Vary')
        assert_equal '404', get(api_detail, visitor).code
        %w[publish edit delete].each do |action|
          hidden_post = post(detail, { 'action' => action }, visitor)
          missing_post = post('/posts/999999999999999999', { 'action' => action }, visitor)
          assert_equal '404', hidden_post.code
          assert_equal missing_post.body, hidden_post.body
          assert_includes missing_post.body, 'Page not found'
          assert_equal 'no-store', hidden_post.fetch('Cache-Control')
          assert_equal 'no-store', missing_post.fetch('Cache-Control')
          assert_equal '404', post(api_detail, { 'action' => action }, visitor).code
        end
      end
      assert_equal [], JSON.parse(get('/api/posts', owner).body)
      assert_equal [], JSON.parse(get('/api/search?q=unique', owner).body)
      refute_includes get('/posts?q=unique', owner).body, 'Private unique Éclair'

      published = post(detail, { 'action' => 'publish' }, owner)
      assert_equal detail, published.fetch('Location')
      assert_equal 'no-store', published.fetch('Cache-Control')
      stop_server
      start_server
      assert_includes get(detail).body, 'Owner draft'
      assert_equal '200', get(api_detail).code
      assert_includes get('/posts?q=unique').body, detail
      assert_includes get('/api/search?q=unique').body, 'Private unique Éclair'
      assert_includes get('/api/search?q=%C3%89CLAIR').body, 'Private unique Éclair'
      assert_equal [], JSON.parse(get('/api/search?q=%C3%A9clair').body)
      assert_equal '404', post(api_detail, { 'action' => 'delete' }, other).code
      assert_equal '422', post(detail, { 'action' => 'edit', 'title' => '', 'body' => 'Invalid' }, owner).code
      assert_equal detail,
                   post(detail, { 'action' => 'edit', 'title' => 'Public update', 'body' => 'Current body' },
                        owner).fetch('Location')
      assert_includes get(detail).body, 'Public update'
      refute_includes get(detail, other).body, 'value="delete"'
      assert_equal 'Public update', JSON.parse(get(api_detail).body).fetch('title')
      assert_equal [], JSON.parse(get('/api/search?q=unique').body)
      assert_equal '/posts/mine', post(detail, { 'action' => 'delete' }, owner).fetch('Location')
      assert_equal '404', get(detail).code
      assert_equal '404', get(api_detail, owner).code
      assert_equal [], JSON.parse(get('/api/posts').body)
      assert_equal [], JSON.parse(get('/api/search?q=public').body)
      created_by_api = post('/api/posts', { 'title' => 'API draft', 'body' => 'API content' }, other)
      assert_equal '201', created_by_api.code
      api_created = "/api/posts/#{JSON.parse(created_by_api.body).fetch('id')}"
      assert_equal '404', get(api_created, owner).code
      assert_equal '200', post(api_created, { 'action' => 'publish' }, other).code
      assert_equal '200',
                   post(api_created, { 'action' => 'edit', 'title' => 'API published', 'body' => 'API content' },
                        other).code
      assert_equal 'API published', JSON.parse(get(api_created).body).fetch('title')
      assert_equal '200', post(api_created, { 'action' => 'delete' }, other).code
      assert_equal '404', get(api_created).code
      stop_server
    ensure
      stop_server(verify: false)
    end
  end

  def test_published_post_metadata_and_private_response_defaults
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |database|
      @database = database
      migrate_database
      start_server(environment: 'test')
      owner = authenticate('/signup', 'metadata@example.org', 'correct horse').fetch('Set-Cookie').split(';').first
      title = 'A <script> & "quoted" title'
      body = "  First <tag> & \"quote\"\n\t\u00a0\u2003" + ('x' * 170) + '  '
      detail = post('/posts', { 'title' => title, 'body' => body }, owner).fetch('Location')
      assert_default_metadata(get('/').body)
      browse_head = get('/posts').body[%r{<head>(.*?)</head>}m, 1]
      assert_includes browse_head, '<title>Browse posts | Facet.rb Posts</title>'
      assert_includes browse_head, '<meta name="description" content="Ideas, stories, and notes from our authors.">'
      assert_includes browse_head, '<meta property="og:title" content="Browse posts | Facet.rb Posts">'
      assert_includes browse_head,
                      '<meta property="og:description" content="Ideas, stories, and notes from our authors.">'
      assert_default_metadata(get(detail, owner).body)
      hidden = get(detail)
      assert_equal '404', hidden.code
      assert_default_metadata(hidden.body)
      invalid_draft = post(detail, { 'action' => 'edit', 'title' => '', 'body' => 'Private' }, owner)
      assert_equal '422', invalid_draft.code
      assert_default_metadata(invalid_draft.body)
      assert_equal '303', post(detail, { 'action' => 'publish' }, owner).code
      html = get(detail).body
      head = html[%r{<head>(.*?)</head>}m, 1]
      assert_equal 1, head.scan(/<title>/).length
      assert_includes head, '<title>A &lt;script&gt; &amp; &quot;quoted&quot; title</title>'
      description = 'First &lt;tag&gt; &amp; &quot;quote&quot; ' + ('x' * 138)
      assert_includes head, %(<meta name="description" content="#{description}">)
      assert_includes head, %(<meta property="og:title" content="A &lt;script&gt; &amp; &quot;quoted&quot; title">)
      assert_includes head, %(<meta property="og:description" content="#{description}">)
      refute_includes head, '<script> &'
      invalid_published = post(detail, { 'action' => 'edit', 'title' => '', 'body' => 'Submitted private' }, owner)
      assert_equal '422', invalid_published.code
      assert_default_metadata(invalid_published.body)
      stop_server
    ensure
      stop_server(verify: false)
    end
  end

  def test_sql_commands_report_missing_database
    skip 'Build the posts app first' unless File.executable?(SERVER)
    env = { 'FACET_DATABASE' => nil, 'FACET_ENV_FILE' => nil }
    { ['migrate'] => 'SQLite migrations require a database connection',
      ['worker'] => 'SQL jobs require a database connection',
      %w[jobs list] => 'SQL jobs require a database connection',
      %w[jobs prune] => 'SQL jobs require a database connection' }.each do |arguments, message|
      output, status = Open3.capture2e(env, SERVER, *arguments, chdir: APP)
      refute status.success?
      assert_includes output, message
    end
  end

  def test_migrations_and_job_inspection_do_not_boot_mail
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |database|
      env = { 'FACET_ENV' => 'test', 'FACET_DATABASE' => database,
              'POSTS_MAIL_MODE' => 'preview', 'POSTS_MAIL_FROM' => nil,
              'POSTS_MAIL_PREVIEW_DIR' => nil }
      migrate = ENV['FACET_TEST_PG_URL'] ? 'facet' : SERVER
      output, status = Open3.capture2e(env, migrate, 'migrate', chdir: APP)
      assert status.success?, output
      output, status = Open3.capture2e(env, SERVER, 'jobs', 'list', chdir: APP)
      assert status.success?, output
      assert_equal [], JSON.parse(output)
    end
  end

  def test_signup_queues_one_welcome_preview_for_the_author_in_the_selected_database
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |configured_database|
      @database = configured_database
      migrate_database
      start_server
      assert_equal '303', authenticate('/signup', 'configured@example.org', 'correct horse').code
      stop_server
      assert_empty query(configured_database, 'SELECT id FROM facet_jobs')

      with_database do |selected_database|
        @database = selected_database
        migrate_database
        Dir.mktmpdir('posts-welcome-preview') do |previews|
          mail = { 'POSTS_MAIL_MODE' => 'preview', 'POSTS_MAIL_FROM' => MAIL_FROM,
                   'POSTS_MAIL_PREVIEW_DIR' => previews }
          start_server(mail: { 'POSTS_MAIL_MODE' => 'preview', 'POSTS_MAIL_FROM' => nil,
                               'POSTS_MAIL_PREVIEW_DIR' => nil })
          assert_includes authenticate('/signup', 'invalid..address@example.org', 'correct horse').body, 'valid email'
          assert_equal '303', authenticate('/signup', 'selected@example.org', 'correct horse').code
          assert_includes authenticate('/signup', 'SELECTED@example.org', 'correct horse').body, 'already'
          stop_server
          assert_empty Dir.children(previews)

          arguments = queued_welcome
          author_ids = query(selected_database, 'SELECT id FROM authors')
          assert_equal [[arguments.fetch('author_id').to_s]], author_ids
          assert_equal author_ids, query(configured_database, 'SELECT id FROM authors')

          with_welcome_worker(mail.merge('FACET_ENV' => 'production', 'FACET_DATABASE' => selected_database),
                              configured_database) do
            wait_for_welcome_delivery(1)
          end
          files = Dir.glob(File.join(previews, '*.eml'))
          assert_equal 1, files.length
          message = File.binread(files.first)
          assert_includes message, "To: selected@example.org\r\n"
          assert_includes message, "Subject: Welcome to Posts\r\n"
          assert_includes message, 'Content-Type: multipart/alternative;'
          assert_equal arguments.fetch('message_id'), message[/^Message-ID: (.+)\r$/, 1]
        end
      ensure
        stop_server(verify: false)
      end
    ensure
      stop_server(verify: false)
    end
  end

  def test_welcome_smtp_retries_a_temporary_rejection_with_the_same_message_id
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |database|
      @database = database
      migrate_database
      TCPServer.open('127.0.0.1', 0) do |relay|
        recipient = 'retry@example.org'
        mail = { 'POSTS_MAIL_MODE' => 'smtp', 'POSTS_MAIL_FROM' => MAIL_FROM,
                 'POSTS_SMTP_HOST' => '127.0.0.1', 'POSTS_SMTP_PORT' => relay.addr[1].to_s,
                 'POSTS_SMTP_MODE' => 'plain', 'POSTS_SMTP_USERNAME' => nil,
                 'POSTS_SMTP_PASSWORD' => nil, 'POSTS_SMTP_CA_FILE' => nil }
        start_server(mail: mail, environment: 'test')
        assert_equal '303', authenticate('/signup', recipient, 'correct horse').code
        stop_server
        message_id = queued_welcome.fetch('message_id')

        with_welcome_worker(mail.merge('FACET_ENV' => 'test', 'FACET_DATABASE' => database)) do
          first = Timeout.timeout(6) { receive_welcome(relay, recipient, '451 Try again later') }
          second = Timeout.timeout(20) { receive_welcome(relay, recipient, '250 Accepted') }
          wait_for_welcome_delivery(2)
          [first, second].each do |message|
            assert_includes message, "To: #{recipient}\r\n"
            assert_equal message_id, message[/^Message-ID: (.+)\r$/, 1]
          end
        end
      end
    ensure
      stop_server(verify: false)
    end
  end

  def test_browser_validation_preserves_values_and_focuses_invalid_field
    skip 'Set FACET_BROWSER to run browser checks' unless ENV['FACET_BROWSER']
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |database|
      @database = database
      migrate_database
      start_server(loopback: true)
      driver = Facet::TestWebDriver.new(File.dirname(database)).start
      driver.navigate("#{@origin}/signup")
      driver.fill_in(driver.elements('[name="email"]').first, 'browser@example.org')
      driver.fill_in(driver.elements('[name="password"]').first, 'correct horse')
      driver.evaluate('document.querySelector("form button").click()')
      assert browser_wait(driver, 'location.pathname === "/account"'), 'Signup did not complete'

      [[' ', 'Draft body', 'title'], ['Draft title', ' ', 'body']].each do |title, body, field|
        driver.navigate("#{@origin}/posts/mine")
        driver.fill_in(driver.elements('[name="title"]').first, title)
        driver.fill_in(driver.elements('[name="body"]').first, body)
        assert browser_wait(driver, %q{document.querySelector('[aria-label="Body character count"]').textContent.startsWith(arguments[0] + " ")}, body.length),
               'Form did not mount'
        driver.evaluate(%q{document.querySelector('[name="title"]').focus()}) if field == 'body'
        driver.evaluate(%q{document.querySelector('form[action="/posts"] button[type="submit"]').click()})
        assert browser_wait(driver, 'document.querySelector("#draft-" + arguments[0] + "-errors").textContent.includes("Enter a " + arguments[0] + ".")', field),
               'Validation error did not appear'
        assert_equal [title, body, field], driver.evaluate(<<~JS)
          return [document.querySelector('[name="title"]').value,
                  document.querySelector('[name="body"]').value,
                  document.activeElement.name];
        JS
      end
      title = 'x' * 121
      body = ' '
      driver.navigate("#{@origin}/posts/mine")
      driver.fill_in(driver.elements('[name="title"]').first, title)
      driver.fill_in(driver.elements('[name="body"]').first, body)
      assert browser_wait(driver, %q{document.querySelector('[aria-label="Body character count"]').textContent.startsWith("1 ")}),
             'Form did not mount'
      driver.evaluate(%q{document.querySelector('[name="body"]').focus()})
      driver.evaluate(%q{document.querySelector('form[action="/posts"] button[type="submit"]').click()})
      assert browser_wait(driver, %q{document.querySelector('#draft-body-errors')?.textContent.includes("Enter a body.")}),
             'Validation errors did not appear'
      assert_equal [title, body, 'title'], driver.evaluate(<<~JS)
        return [document.querySelector('[name="title"]').value,
                document.querySelector('[name="body"]').value,
                document.activeElement.name];
      JS
      errors = driver.evaluate(<<~JS)
        return ["title", "body"].map(name => {
          const field = document.querySelector(`[name="${name}"]`);
          const error = document.getElementById(field.getAttribute("aria-describedby"));
          return [field.getAttribute("aria-invalid"), error && error.textContent];
        });
      JS
      assert_equal [['true', 'Use at most 120 characters for the title.'], ['true', 'Enter a body.']], errors

      logout_status = driver.evaluate(<<~JS, async: true)
        const done = arguments[arguments.length - 1];
        fetch('/logout', {method: 'POST', headers: {'Content-Type': 'application/x-www-form-urlencoded'}, body: ''})
          .then(response => done(response.status));
      JS
      assert_equal 200, logout_status
      driver.fill_in(driver.elements('[name="title"]').first, 'Valid title')
      valid_body = 'Valid body'
      driver.fill_in(driver.elements('[name="body"]').first, valid_body)
      assert browser_wait(driver, %q{document.querySelector('[aria-label="Body character count"]').textContent.startsWith(arguments[0] + " ")}, valid_body.length),
             'Form did not update'
      driver.evaluate(%q{document.querySelector('form[action="/posts"] button[type="submit"]').click()})
      assert browser_wait(driver, %q{document.querySelector('form[action="/posts"] [role="alert"]').textContent.includes("Could not submit the post.")}),
             'Submission failure did not appear'
      assert_equal [['false', ''], ['false', '']], driver.evaluate(<<~JS)
        return ["title", "body"].map(name => {
          const field = document.querySelector(`[name="${name}"]`);
          return [field.getAttribute("aria-invalid"), document.getElementById(field.getAttribute("aria-describedby")).textContent];
        });
      JS
      stop_server
    ensure
      driver&.close
      stop_server(verify: false)
    end
  end

  def test_browser_enhanced_draft_submission_navigates_to_created_post
    skip 'Set FACET_BROWSER to run browser checks' unless ENV['FACET_BROWSER']
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |database|
      @database = database
      migrate_database
      start_server(loopback: true)
      driver = Facet::TestWebDriver.new(File.dirname(database)).start
      driver.navigate("#{@origin}/signup")
      driver.fill_in(driver.elements('[name="email"]').first, 'browser-success@example.org')
      driver.fill_in(driver.elements('[name="password"]').first, 'correct horse')
      driver.evaluate('document.querySelector("form button").click()')
      assert browser_wait(driver, 'location.pathname === "/account"'), 'Signup did not complete'

      title = 'Browser draft title'
      body = 'Browser draft body'
      driver.navigate("#{@origin}/posts/mine")
      driver.fill_in(driver.elements('[name="title"]').first, title)
      driver.fill_in(driver.elements('[name="body"]').first, body)
      assert browser_wait(driver, %q{document.querySelector('[aria-label="Body character count"]').textContent.startsWith(arguments[0] + " ")}, body.length),
             'Form did not mount'
      driver.evaluate(%q{setTimeout(() => document.querySelector('form[action="/posts"] button[type="submit"]').click(), 0)})
      path = nil
      Timeout.timeout(10) do
        loop do
          path = driver.evaluate('return location.pathname')
          break if path.match?(%r{\A/posts/[1-9][0-9]*\z})

          sleep 0.05
        end
      end
      assert_match %r{\A/posts/[1-9][0-9]*\z}, path
      assert_equal title, driver.evaluate("return document.querySelector('article h1').textContent")
      assert_includes driver.evaluate("return document.querySelector('article').textContent"), body
      requests = stop_server
      assert requests.any? { |event|
        event['method'] == 'POST' && event['route'] == '/posts' && event['status'] == 200
      }, 'Expected an enhanced POST /posts response'
    ensure
      driver&.close
      stop_server(verify: false)
    end
  end

  private

  def assert_default_metadata(html)
    head = html[%r{<head>(.*?)</head>}m, 1]
    assert_equal 1, head.scan(/<title>/).length
    assert_includes head, '<title>Facet.rb Posts</title>'
    refute_match(/<meta (?:name="description"|property="og:)/, head)
  end

  def query(database, sql)
    return PG.connect(database) { |connection| connection.exec(sql).values } if ENV['FACET_TEST_PG_URL']

    db = SQLite3::Database.new(database)
    db.busy_timeout = 1_000
    db.execute(sql).map { |row| row.map(&:to_s) }
  ensure
    db&.close
  end

  def queued_welcome
    rows = query(@database, 'SELECT name, status, attempt, arguments_json FROM facet_jobs')
    assert_equal 1, rows.length
    name, status, attempt, arguments = rows.first
    assert_equal ['authors.welcome', 'queued', '0'], [name, status, attempt]
    JSON.parse(arguments)
  end

  def wait_for_welcome_delivery(attempt)
    Timeout.timeout(6) do
      sleep(0.05) until query(@database, 'SELECT status, attempt FROM facet_jobs') == [['succeeded', attempt.to_s]]
    end
  end

  def with_welcome_worker(env, *args)
    env = { 'FACET_WORKER' => nil, 'FACET_JOBS_POLL_SECONDS' => '0.05' }.merge(env)
    Open3.popen2e(env, SERVER, 'worker', *args) do |input, output, worker|
      input.close
      begin
        yield
      rescue Timeout::Error
        details = output.read_nonblock(4096, exception: false)
        rows = query(@database, 'SELECT status, attempt, last_error FROM facet_jobs')
        flunk "Welcome worker timed out. Jobs: #{rows.inspect}. Output: #{details if details.is_a?(String)}"
      ensure
        if worker.alive?
          Process.kill('TERM', worker.pid)
          unless worker.join(3)
            Process.kill('KILL', worker.pid)
            worker.join
          end
        end
      end
    end
  end

  def receive_welcome(relay, recipient, result)
    socket = relay.accept
    socket.write("220 Posts SMTP test\r\n")
    [
      ['EHLO ', '250 localhost'],
      ["MAIL FROM:<#{MAIL_FROM}>\r\n", '250 Sender OK'],
      ["RCPT TO:<#{recipient}>\r\n", '250 Recipient OK'],
      ["DATA\r\n", '354 Send message']
    ].each do |command, reply|
      assert socket.gets&.start_with?(command), "Expected SMTP command #{command.chomp}"
      socket.write("#{reply}\r\n")
    end
    message = +''
    while (line = socket.gets) != ".\r\n"
      raise EOFError, 'SMTP connection closed before the end of DATA' unless line

      message << line
    end
    socket.write("#{result}\r\n")
    socket.write("221 Goodbye\r\n") if socket.gets == "QUIT\r\n"
    message
  ensure
    socket&.close
  end

  def browser_wait(driver, condition, *args)
    driver.evaluate(<<~JS, *args, async: true)
      const args = arguments;
      const done = args[args.length - 1];
      const deadline = Date.now() + 5000;
      function poll() {
        if ((function() { return #{condition}; }).apply(null, args)) return done(true);
        if (Date.now() >= deadline) return done(false);
        setTimeout(poll, 25);
      }
      poll();
    JS
  end

  def migrate_database
    command = ENV['FACET_TEST_PG_URL'] ? 'facet' : SERVER
    output, status = Open3.capture2e({ 'FACET_DATABASE' => @database }, command, 'migrate', chdir: APP)
    assert status.success?, output
  end

  def start_server(loopback: false, mail: {}, environment: 'production')
    @production_server = environment == 'production'
    @port = TCPServer.open('127.0.0.1', 0) { |socket| socket.addr[1] }
    @origin = loopback || !@production_server ? "http://127.0.0.1:#{@port}" : 'https://authors.example'
    env = { 'FACET_ENV' => environment, 'FACET_WORKER' => nil, 'FACET_BIND' => '127.0.0.1', 'FACET_PORT' => @port.to_s,
            'FACET_ORIGIN' => @origin, 'FACET_DATABASE' => @database, 'POSTS_MAIL_MODE' => nil }.merge(mail)
    args = @production_server ? [] : [@port.to_s]
    @server = IO.popen([env, [SERVER, SERVER], *args], err: %i[child out])
    startup = @production_server ? "Facet.rb at #{@origin} (4 workers)" : "Facet.rb at #{@origin}"
    assert_equal startup, Timeout.timeout(10) { @server.gets&.chomp }
  end

  def stop_server(verify: true)
    server = @server
    return unless server

    @server = nil
    begin
      Process.kill('TERM', server.pid)
    rescue Errno::ESRCH
      # A failed startup can exit before cleanup signals the server.
    end
    logs = server.read
    return unless verify && @production_server

    refute_empty logs
    requests = logs.lines.map { |line| JSON.parse(line) }.select { |event| event['event'] == 'request' }
    refute_empty requests
    assert(requests.all? { |event| event['status'].is_a?(Integer) && (100..599).cover?(event['status']) })
    refute_match(%r{log-secret|example\.org|correct(?: |\+)horse|password=|session=|postgres(?:ql)?://}i, logs)
    requests
  ensure
    server&.close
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

  def post(path, fields, cookie, origin = @origin)
    uri = URI(@origin + path)
    request = Net::HTTP::Post.new(uri)
    request['Host'] = @origin.split('://', 2).last
    request['Origin'] = origin
    request['Cookie'] = cookie
    request.set_form_data(fields)
    Net::HTTP.start('127.0.0.1', @port) { |http| http.request(request) }
  end
end
