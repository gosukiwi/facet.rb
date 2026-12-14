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
require_relative 'support/posts_http_server'
require_relative 'support/posts_http_mail'
require_relative 'support/posts_http_browser'
require_relative 'support/posts_http_browser_validation'
require_relative 'support/posts_http_draft_privacy'
require_relative 'support/posts_http_draft_publication'

class PostsHTTPTest < Minitest::Test
  include PostsHTTPServer
  include PostsHTTPMail
  include PostsHTTPBrowser
end

class PostsHTTPAccountsTest < PostsHTTPTest
  def test_login_rate_limit_shares_normalized_email_keys
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_running_posts_server do
      assert_equal '303', authenticate('/signup', 'author@example.org', 'correct horse').code
      assert_normalized_login_limit
      assert_blank_login_limit
    end
  end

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
    with_running_posts_server do
      assert_account_pages
      first = sign_up_author
      rotated = rotate_author_session(first)
      assert_restart_and_logout(rotated)
      assert_session_expiry
    end
  end

  private

  def assert_normalized_login_limit
    assert_equal '200', get('/login').code
    assert_equal '303', authenticate('/login', ' AUTHOR@example.org ', 'correct horse').code
    4.times { assert_equal '422', authenticate('/login', 'author@example.org', 'wrong').code }
    denied = authenticate('/login', 'Author@Example.org', 'correct horse')
    assert_rate_limited(denied)
  end

  def assert_rate_limited(response)
    assert_equal '429', response.code
    assert_operator response.fetch('Retry-After').to_i, :>, 0
    assert_equal 'no-store', response.fetch('Cache-Control')
  end

  def assert_blank_login_limit
    assert_equal '200', get('/login').code
    assert_equal '422', authenticate('/login', 'other@example.org', 'wrong').code
    3.times { assert_equal '422', post('/login', {}, '').code }
    2.times { assert_equal '422', authenticate('/login', '  ', 'wrong').code }
    assert_equal '429', post('/login', {}, '').code
  end

  def assert_account_pages
    assert_equal 'ok', get('/health?private=log-secret').body
    assert_equal '404', get('/__facet/version').code
    refute_includes get('/signup').body, '/__facet/version'
    assert_includes get('/signup').body, 'autocomplete="new-password"'
    assert_includes get('/login').body, 'autocomplete="current-password"'
  end

  def sign_up_author
    assert_includes authenticate('/signup', 'invalid', 'nothing').body, 'valid email'
    signup = authenticate('/signup', 'author@example.org', 'correct horse')
    assert_equal '303', signup.code
    first = signup.fetch('Set-Cookie').split(';').first
    assert_secure_session_cookie(signup)
    assert_includes get('/account', first).body, 'signed in as author'
    assert_includes get('/account').body, 'href="/signup"'
    first
  end

  def assert_secure_session_cookie(response)
    assert_includes response.fetch('Set-Cookie'), '; Secure'
    assert_match(/HttpOnly/, response.fetch('Set-Cookie'))
  end

  def rotate_author_session(first)
    assert_includes authenticate('/signup', 'AUTHOR@example.org', 'correct horse').body, 'already'
    assert_includes authenticate('/login', 'author@example.org', 'wrong').body, 'Invalid'
    rotated = authenticate('/login', 'author@example.org', 'correct horse', first).fetch('Set-Cookie').split(';').first
    refute_equal first, rotated
    assert_includes get('/account', first).body, 'href="/signup"'
    rotated
  end

  def assert_restart_and_logout(rotated)
    stop_server
    start_server
    assert_includes get('/account', rotated).body, 'signed in as author'
    assert_equal '403', post('/logout', {}, rotated, 'http://other.invalid').code
    assert_includes get('/account', rotated).body, 'signed in as author'
    assert_includes post('/logout', {}, rotated).fetch('Set-Cookie'), 'Max-Age=0'
    assert_includes get('/account', rotated).body, 'href="/signup"'
  end

  def assert_session_expiry
    fresh = authenticate('/login', 'author@example.org', 'correct horse').fetch('Set-Cookie').split(';').first
    if ENV['FACET_TEST_PG_URL']
      PG.connect(@database) { |db| db.exec('UPDATE sessions SET expires_at = 0') }
    else
      SQLite3::Database.new(@database) { |db| db.execute('UPDATE sessions SET expires_at = 0') }
    end
    assert_includes get('/account', fresh).body, 'href="/signup"'
  end
end

class PostsHTTPDraftTest < PostsHTTPTest
  include PostsHTTPDraftPrivacy
  include PostsHTTPDraftPublication

  def test_native_draft_workflow_and_public_read_boundaries
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_running_posts_server do
      create_draft_accounts
      assert_draft_creation_boundaries
      create_private_draft
      assert_private_draft_boundaries
      assert_draft_publication_workflow
    end
  end

  private

  def assert_guest_change(action)
    fields = { 'action' => action }
    html = post(@detail, fields, '')
    assert_equal '401', html.code
    assert_equal 'Sign in to change a post.', html.body
    assert_equal 'no-store', html.fetch('Cache-Control')
    assert_guest_json_change(post(@detail, fields, '', accept: 'application/json'))
    assert_guest_json_change(post(@api_detail, fields, ''))
  end

  def assert_guest_json_change(response)
    assert_equal '401', response.code
    assert_equal({ 'error' => 'Sign in to change a post.' }, JSON.parse(response.body))
    assert_equal 'no-store', response.fetch('Cache-Control')
  end

  def assert_draft_publication_workflow
    publish_draft_and_restart
    assert_published_search
    assert_owner_update_and_delete
    assert_other_author_api_workflow
  end

  def assert_private_draft_boundaries
    assert_owner_draft_visibility
    ['', @other].each { |visitor| assert_hidden_draft(visitor) }
    assert_draft_unlisted
  end
end

class PostsHTTPSearchTest < PostsHTTPTest
  def test_mounted_search_returns_public_post_path
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_running_posts_server(base_path: '/my-app') do
      detail = seed_published_post
      response = get('/my-app/api/search?q=Mounted')
      assert_equal '200', response.code
      assert_equal [{ 'id' => detail.split('/').last.to_i, 'title' => 'Mounted search title', 'path' => detail }],
                   JSON.parse(response.body)
    end
  end

  def test_browser_follows_mounted_search_suggestion
    skip 'Set FACET_BROWSER to run browser checks' unless ENV['FACET_BROWSER']
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_running_posts_server(base_path: '/my-app', loopback: true) do
      detail = seed_published_post
      @driver = Facet::TestWebDriver.new(File.dirname(@database)).start
      assert_mounted_suggestion(detail)
    ensure
      @driver&.close
    end
  end

  private

  def assert_mounted_suggestion(detail)
    @driver.navigate("#{@origin}/my-app/posts")
    action = @driver.evaluate('return document.querySelector("form[role=search]").getAttribute("action")')
    assert_equal '/my-app/posts', action
    @driver.fill_in(@driver.elements('form[role=search] input[name=q]').first, 'Mounted')
    assert browser_wait(@driver, suggestion_condition, detail), 'Mounted search suggestion did not appear'
    assert_equal ['Search titles'], mounted_search_labels
    @driver.evaluate(%q{document.querySelector('[role="option"]').click()})
    assert browser_wait(@driver, 'location.pathname === arguments[0]', detail), 'Suggestion did not navigate'
  end

  def mounted_search_labels
    @driver.evaluate(<<~JS)
      const input = document.querySelector('form[role="search"] input[name="q"]');
      return Array.from(input.labels, label => label.textContent.trim());
    JS
  end

  def suggestion_condition
    <<~JS.chomp
      document.querySelectorAll('[role="option"]').length === 1 &&
        document.querySelector('[role="option"]').getAttribute('href') === arguments[0] &&
        document.querySelector('[role="option"]').textContent === 'Mounted search title'
    JS
  end

  def seed_published_post
    signup = authenticate('/my-app/signup', 'search@example.org', 'correct horse')
    assert_equal '303', signup.code
    owner = signup.fetch('Set-Cookie').split(';').first
    draft = post('/my-app/posts', { 'title' => 'Mounted search title', 'body' => 'Search body' }, owner)
    assert_equal '303', draft.code
    detail = draft.fetch('Location')
    assert_match %r{\A/my-app/posts/[1-9][0-9]*\z}, detail
    assert_equal '303', post(detail, { 'action' => 'publish' }, owner).code
    detail
  end
end

class PostsHTTPRouteConstraintsTest < PostsHTTPTest
  def test_post_detail_ids_use_route_constraints
    skip 'Build the posts app first' unless File.executable?(SERVER)

    with_running_posts_server do
      assert_malformed_post_ids_are_unmatched
      assert_valid_post_ids_reach_handlers
    end
  end

  private

  def assert_malformed_post_ids_are_unmatched
    unmatched = get('/not-a-route')
    %w[0 01 abc %D9%A1 1234567890123456789].each do |id|
      ["/posts/#{id}", "/api/posts/#{id}"].each do |path|
        response = get(path)
        assert_equal '404', response.code, path
        assert_equal unmatched.body, response.body, path
        assert_equal [unmatched['Cache-Control']], [response['Cache-Control']], path
        assert_equal '404', post(path, { 'action' => 'publish' }, '').code, path
      end
    end
  end

  def assert_valid_post_ids_reach_handlers
    %w[1 123456789012345678].each do |id|
      page = get("/posts/#{id}")
      assert_equal '404', page.code
      assert_equal 'no-store', page['Cache-Control']
      api = get("/api/posts/#{id}")
      assert_equal '404', api.code
      assert_equal({ 'error' => 'Not found' }, JSON.parse(api.body))
    end
  end
end

class PostsHTTPMetadataTest < PostsHTTPTest
  def test_published_post_metadata_and_private_response_defaults
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_running_posts_server(environment: 'test') do
      owner = authenticate('/signup', 'metadata@example.org', 'correct horse').fetch('Set-Cookie').split(';').first
      detail = create_metadata_draft(owner)
      assert_listing_metadata
      assert_private_draft_metadata(detail, owner)
      assert_published_metadata(detail, owner)
    end
  end

  private

  def create_metadata_draft(owner)
    title = 'A <script> & "quoted" title'
    body = "  First <tag> & \"quote\"\n\t\u00a0\u2003#{'x' * 170}  "
    post('/posts', { 'title' => title, 'body' => body }, owner).fetch('Location')
  end

  def assert_listing_metadata
    assert_default_metadata(get('/').body)
    head = get('/posts').body[%r{<head>(.*?)</head>}m, 1]
    assert_browser_scripts(head)
    assert_includes head, '<title>Browse posts | Facet.rb Posts</title>'
    assert_includes head, '<meta name="description" content="Ideas, stories, and notes from our authors.">'
    assert_includes head, '<meta property="og:title" content="Browse posts | Facet.rb Posts">'
    assert_includes head, '<meta property="og:description" content="Ideas, stories, and notes from our authors.">'
  end

  def assert_browser_scripts(head)
    scripts = head.scan(%r{<script\b[^>]*>.*?</script>}m)
    assert_equal 2, scripts.size
    assert_match(/\A<script type="importmap">/, scripts.first)
    assert_equal '<script type="module" src="/assets/facet.js"></script>', scripts.last
  end

  def assert_private_draft_metadata(detail, owner)
    assert_default_metadata(get(detail, owner).body)
    hidden = get(detail)
    assert_equal '404', hidden.code
    assert_default_metadata(hidden.body)
    invalid = post(detail, { 'action' => 'edit', 'title' => '', 'body' => 'Private' }, owner)
    assert_equal '422', invalid.code
    assert_default_metadata(invalid.body)
  end

  def assert_published_metadata(detail, owner)
    assert_equal '303', post(detail, { 'action' => 'publish' }, owner).code
    head = get(detail).body[%r{<head>(.*?)</head>}m, 1]
    assert_published_head(head)
    invalid = post(detail, { 'action' => 'edit', 'title' => '', 'body' => 'Submitted private' }, owner)
    assert_equal '422', invalid.code
    assert_default_metadata(invalid.body)
  end

  def assert_published_head(head)
    assert_equal 1, head.scan(/<title>/).length
    assert_includes head, '<title>A &lt;script&gt; &amp; &quot;quoted&quot; title</title>'
    description = "First &lt;tag&gt; &amp; &quot;quote&quot; #{'x' * 138}"
    assert_includes head, %(<meta name="description" content="#{description}">)
    assert_includes head, %(<meta property="og:title" content="A &lt;script&gt; &amp; &quot;quoted&quot; title">)
    assert_includes head, %(<meta property="og:description" content="#{description}">)
    refute_includes head, '<script> &'
  end
end

class PostsHTTPCommandTest < PostsHTTPTest
  def test_sql_commands_report_missing_database
    skip 'Build the posts app first' unless File.executable?(SERVER)
    env = { 'FACET_DATABASE' => nil, 'FACET_ENV_FILE' => nil }
    { ['migrate'] => 'SQL migrations require a database connection',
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
      env = { 'FACET_ENV' => 'development', 'FACET_DATABASE' => database, 'FACET_MAIL_FROM' => nil,
              'FACET_MAIL_PREVIEW_DIR' => nil }
      assert_command_succeeds(env, SERVER, 'migrate')
      output = assert_command_succeeds(env, SERVER, 'jobs', 'list')
      assert_equal [], JSON.parse(output)
    end
  end

  private

  def assert_command_succeeds(env, *args)
    output, status = Open3.capture2e(env, *args, chdir: APP)
    assert status.success?, output
    output
  end
end

class PostsHTTPWelcomeTest < PostsHTTPTest
  def test_signup_queues_one_welcome_preview_for_the_author_in_the_selected_database
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |configured|
      @configured_database = configured
      assert_disabled_mail_queues_nothing
      with_selected_welcome_database { |previews| assert_welcome_preview(previews) }
    ensure
      stop_server(verify: false)
    end
  end

  def test_welcome_smtp_retries_a_temporary_rejection_with_the_same_message_id
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_database do |database|
      @database = database
      migrate_database
      with_smtp_relay { |relay, port, ca_file| assert_smtp_retry(relay, port, ca_file) }
    ensure
      stop_server(verify: false)
    end
  end

  private

  def assert_disabled_mail_queues_nothing
    @database = @configured_database
    migrate_database
    start_server(environment: 'test')
    assert_equal '303', authenticate('/signup', 'configured@example.org', 'correct horse').code
    stop_server
    assert_empty query(@configured_database, 'SELECT id FROM facet_jobs')
  end

  def with_selected_welcome_database(&block)
    with_database do |selected|
      @database = selected
      migrate_database
      Dir.mktmpdir('posts-welcome-preview', &block)
    ensure
      stop_server(verify: false)
    end
  end

  def assert_welcome_preview(previews)
    queue_selected_welcome
    assert_empty Dir.children(previews)
    arguments = queued_welcome
    assert_welcome_author(arguments)
    deliver_welcome_preview(previews)
    assert_preview_message(previews, arguments.fetch('message_id'))
  end

  def queue_selected_welcome
    start_server(environment: 'development', mail: { 'FACET_MAIL_FROM' => nil, 'FACET_MAIL_PREVIEW_DIR' => nil })
    assert_includes authenticate('/signup', 'invalid..address@example.org', 'correct horse').body, 'valid email'
    assert_equal '303', authenticate('/signup', 'selected@example.org', 'correct horse').code
    assert_includes authenticate('/signup', 'SELECTED@example.org', 'correct horse').body, 'already'
    stop_server
  end

  def assert_welcome_author(arguments)
    author_ids = query(@database, 'SELECT id FROM authors')
    assert_equal [[arguments.fetch('author_id').to_s]], author_ids
    assert_equal author_ids, query(@configured_database, 'SELECT id FROM authors')
  end

  def deliver_welcome_preview(previews)
    mail = { 'FACET_MAIL_FROM' => MAIL_FROM, 'FACET_MAIL_PREVIEW_DIR' => previews,
             'FACET_ENV' => 'development', 'FACET_DATABASE' => @database }
    with_welcome_worker(mail, @configured_database) { wait_for_welcome_delivery(1) }
  end

  def assert_preview_message(previews, message_id)
    files = Dir.glob(File.join(previews, '*.eml'))
    assert_equal 1, files.length
    message = File.binread(files.first)
    assert_includes message, "To: selected@example.org\r\n"
    assert_includes message, "Subject: Welcome to Posts\r\n"
    assert_includes message, 'Content-Type: multipart/alternative;'
    assert_equal message_id, message[/^Message-ID: (.+)\r$/, 1]
  end

  def assert_smtp_retry(relay, port, ca_file)
    recipient = 'retry@example.org'
    mail = smtp_settings(port, ca_file)
    start_server(mail: mail)
    assert_equal '303', authenticate('/signup', recipient, 'correct horse').code
    stop_server
    message_id = queued_welcome.fetch('message_id')
    with_welcome_worker(mail.merge('FACET_ENV' => 'production', 'FACET_DATABASE' => @database)) do
      assert_retried_delivery(relay, recipient, message_id)
    end
  end

  def smtp_settings(port, ca_file)
    { 'FACET_MAIL_FROM' => MAIL_FROM, 'SMTP_HOST' => '127.0.0.1', 'SMTP_PORT' => port.to_s,
      'SMTP_MODE' => 'implicit_tls', 'SMTP_USERNAME' => nil, 'SMTP_PASSWORD' => nil, 'SMTP_CA_FILE' => ca_file }
  end

  def assert_retried_delivery(relay, recipient, message_id)
    first = Timeout.timeout(6) { receive_welcome(relay, recipient, '451 Try again later') }
    second = Timeout.timeout(20) { receive_welcome(relay, recipient, '250 Accepted') }
    wait_for_welcome_delivery(2)
    [first, second].each do |message|
      assert_includes message, "To: #{recipient}\r\n"
      assert_equal message_id, message[/^Message-ID: (.+)\r$/, 1]
    end
  end
end

class PostsHTTPBrowserValidationTest < PostsHTTPTest
  include PostsHTTPBrowserValidation

  def test_browser_validation_preserves_values_and_focuses_invalid_field
    skip 'Set FACET_BROWSER to run browser checks' unless ENV['FACET_BROWSER']
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_signed_in_browser('browser@example.org') do
      assert_blank_draft_fields
      assert_multiple_validation_errors
      assert_failed_submission_after_logout
      stop_server
    end
  end
end

class PostsHTTPBrowserNavigationTest < PostsHTTPTest
  def test_browser_enhanced_draft_submission_navigates_to_created_post
    skip 'Set FACET_BROWSER to run browser checks' unless ENV['FACET_BROWSER']
    skip 'Build the posts app first' unless File.executable?(SERVER)
    with_signed_in_browser('browser-success@example.org') do
      assert_enhanced_draft_navigation
    end
  end

  private

  def assert_enhanced_draft_navigation
    title = 'Browser draft title'
    body = 'Browser draft body'
    fill_draft(title, body)
    assert_body_count(body.length, 'Form did not mount')
    submit_draft_later
    assert_match %r{\A/posts/[1-9][0-9]*\z}, wait_for_post_path
    assert_equal title, @driver.evaluate("return document.querySelector('article h1').textContent")
    assert_includes @driver.evaluate("return document.querySelector('article').textContent"), body
    assert_enhanced_post_logged(stop_server)
  end

  def submit_draft_later
    @driver.evaluate(<<~JS)
      setTimeout(() => document.querySelector('form[action="/posts"] button[type="submit"]').click(), 0)
    JS
  end

  def wait_for_post_path
    Timeout.timeout(10) do
      loop do
        path = @driver.evaluate('return location.pathname')
        break path if path.match?(%r{\A/posts/[1-9][0-9]*\z})

        sleep 0.05
      end
    end
  end

  def assert_enhanced_post_logged(requests)
    assert requests.any? { |event|
      event['method'] == 'POST' && event['route'] == '/posts' && event['status'] == 200
    }, 'Expected an enhanced POST /posts response'
  end
end
