require "minitest/autorun"
require "net/http"
require "json"
require "socket"
require "open3"
require_relative "disposable_database"
require "sqlite3"

class PostsHTTPTest < Minitest::Test
  include DisposableDatabase

  APP = File.expand_path("..", __dir__)
  SERVER = File.join(APP, "build/server")

  def test_production_requires_an_explicit_bind_address
    skip "Build the posts app first" unless File.executable?(SERVER)
    TCPServer.open("127.0.0.1", 0) do |reserved|
      env = {"FACET_ENV" => "production", "FACET_BIND" => "", "FACET_PORT" => reserved.addr[1].to_s,
             "FACET_ORIGIN" => "https://authors.example", "FACET_DATABASE" => ":memory:"}
      output, status = Open3.capture2e(env, [SERVER, SERVER])
      refute status.success?
      assert_includes output, "FACET_BIND"
    end
  end

  def test_account_workflow_across_independent_clients_and_restart
    skip "Build the posts app first" unless File.executable?(SERVER)
    with_database do |database|
      @database = database
      migrate_database
      start_server
      assert_equal "ok", get("/health?private=log-secret").body
      assert_equal "404", get("/__facet/version").code
      refute_includes get("/signup").body, "/__facet/version"
      assert_includes get("/signup").body, 'autocomplete="new-password"'
      assert_includes get("/login").body, 'autocomplete="current-password"'
      assert_includes authenticate("/signup", "invalid", "nothing").body, "valid email"
      signup = authenticate("/signup", "author@example.org", "correct horse")
      assert_equal "303", signup.code
      first = signup.fetch("Set-Cookie").split(";").first
      assert_includes signup.fetch("Set-Cookie"), "; Secure"
      assert_match(/HttpOnly/, signup.fetch("Set-Cookie"))
      assert_includes get("/account", first).body, "signed in as author"
      assert_includes get("/account").body, 'href="/signup"'
      assert_includes authenticate("/signup", "AUTHOR@example.org", "correct horse").body, "already"
      assert_includes authenticate("/login", "author@example.org", "wrong").body, "Invalid"
      rotated = authenticate("/login", "author@example.org", "correct horse", first).fetch("Set-Cookie").split(";").first
      refute_equal first, rotated
      assert_includes get("/account", first).body, 'href="/signup"'
      stop_server
      start_server
      assert_includes get("/account", rotated).body, "signed in as author"
      assert_equal "403", post("/logout", {}, rotated, "http://other.invalid").code
      assert_includes get("/account", rotated).body, "signed in as author"
      assert_includes post("/logout", {}, rotated).fetch("Set-Cookie"), "Max-Age=0"
      assert_includes get("/account", rotated).body, 'href="/signup"'
      fresh = authenticate("/login", "author@example.org", "correct horse").fetch("Set-Cookie").split(";").first
      if ENV["FACET_TEST_PG_URL"]
        PG.connect(@database) { |db| db.exec("UPDATE sessions SET expires_at = 0") }
      else
        SQLite3::Database.new(@database) { |db| db.execute("UPDATE sessions SET expires_at = 0") }
      end
      assert_includes get("/account", fresh).body, 'href="/signup"'
    ensure
      stop_server
    end
  end

  def test_native_draft_workflow_and_public_read_boundaries
    skip "Build the posts app first" unless File.executable?(SERVER)
    with_database do |database|
      @database = database
      migrate_database
      start_server
      owner = authenticate("/signup", "owner@example.org", "correct horse").fetch("Set-Cookie").split(";").first
      other = authenticate("/signup", "other@example.org", "correct horse").fetch("Set-Cookie").split(";").first
      assert_equal "404", get("/posts/999999999999999999").code
      assert_equal "/login", get("/posts/mine")["Location"]
      assert_includes get("/posts/mine", owner).body, 'action="/posts"'
      attributes = {"title" => "Private unique Éclair", "body" => "Owner draft"}
      assert_equal "401", post("/posts", attributes, "").code
      assert_equal "401", post("/api/posts", attributes, "").code
      assert_equal "422", post("/posts", {"title" => "Incomplete"}, owner).code
      created = post("/posts", attributes.merge("author_id" => "2", "published" => "1"), owner)
      assert_equal "303", created.code
      detail = created.fetch("Location")
      api_detail = "/api#{detail}"
      assert_includes get("/posts/mine", owner).body, attributes.fetch("title")
      refute_includes get("/posts/mine", other).body, attributes.fetch("title")
      assert_includes get(detail, owner).body, attributes.fetch("body")
      assert_equal "no-store", get(detail, owner).fetch("Cache-Control")
      assert_equal "200", get(api_detail, owner).code
      ["", other].each do |visitor|
        assert_equal "404", get(detail, visitor).code
        assert_equal "404", get(api_detail, visitor).code
        %w[publish edit delete].each do |action|
          assert_equal "404", post(detail, {"action" => action}, visitor).code
          assert_equal "404", post(api_detail, {"action" => action}, visitor).code
        end
      end
      assert_equal [], JSON.parse(get("/api/posts", owner).body)
      assert_equal [], JSON.parse(get("/api/search?q=unique", owner).body)
      refute_includes get("/posts?q=unique", owner).body, "Private unique Éclair"

      assert_equal detail, post(detail, {"action" => "publish"}, owner).fetch("Location")
      stop_server
      start_server
      assert_includes get(detail).body, "Owner draft"
      assert_equal "200", get(api_detail).code
      assert_includes get("/posts?q=unique").body, detail
      assert_includes get("/api/search?q=unique").body, "Private unique Éclair"
      assert_includes get("/api/search?q=%C3%89CLAIR").body, "Private unique Éclair"
      assert_equal [], JSON.parse(get("/api/search?q=%C3%A9clair").body)
      assert_equal "404", post(api_detail, {"action" => "delete"}, other).code
      assert_equal "422", post(detail, {"action" => "edit", "title" => "", "body" => "Invalid"}, owner).code
      assert_equal detail, post(detail, {"action" => "edit", "title" => "Public update", "body" => "Current body"}, owner).fetch("Location")
      assert_includes get(detail).body, "Public update"
      refute_includes get(detail, other).body, 'value="delete"'
      assert_equal "Public update", JSON.parse(get(api_detail).body).fetch("title")
      assert_equal [], JSON.parse(get("/api/search?q=unique").body)
      assert_equal "/posts/mine", post(detail, {"action" => "delete"}, owner).fetch("Location")
      assert_equal "404", get(detail).code
      assert_equal "404", get(api_detail, owner).code
      assert_equal [], JSON.parse(get("/api/posts").body)
      assert_equal [], JSON.parse(get("/api/search?q=public").body)
      created_by_api = post("/api/posts", {"title" => "API draft", "body" => "API content"}, other)
      assert_equal "201", created_by_api.code
      api_created = "/api/posts/#{JSON.parse(created_by_api.body).fetch('id')}"
      assert_equal "404", get(api_created, owner).code
      assert_equal "200", post(api_created, {"action" => "publish"}, other).code
      assert_equal "200", post(api_created, {"action" => "edit", "title" => "API published", "body" => "API content"}, other).code
      assert_equal "API published", JSON.parse(get(api_created).body).fetch("title")
      assert_equal "200", post(api_created, {"action" => "delete"}, other).code
      assert_equal "404", get(api_created).code
    ensure
      stop_server
    end
  end

  private

  def migrate_database
    command = ENV["FACET_TEST_PG_URL"] ? "facet" : SERVER
    output, status = Open3.capture2e(command, "migrate", @database, chdir: APP)
    assert status.success?, output
  end

  def start_server
    @port = TCPServer.open("127.0.0.1", 0) { |socket| socket.addr[1] }
    @origin = "https://authors.example"
    env = {"FACET_ENV" => "production", "FACET_BIND" => "127.0.0.1", "FACET_PORT" => @port.to_s,
           "FACET_ORIGIN" => @origin, "FACET_DATABASE" => @database}
    @server = IO.popen([env, [SERVER, SERVER]], err: [:child, :out])
    assert_equal "Facet.rb at #{@origin} (4 workers)", @server.readline.chomp
  end

  def stop_server
    return unless @server
    Process.kill("TERM", @server.pid)
    logs = @server.read
    @server.close
    @server = nil
    refute_empty logs
    assert_match(/status=\d{3}/, logs)
    refute_match(/log-secret|example\.org|correct(?: |\+)horse|password=|session=|postgres(?:ql)?:\/\//i, logs)
  end

  def get(path, cookie = "")
    Net::HTTP.start("127.0.0.1", @port) do |http|
      http.response_body_encoding = Encoding::UTF_8
      http.get(path, {"Cookie" => cookie, "Host" => "authors.example"})
    end
  end

  def authenticate(path, email, password, cookie = "")
    post(path, {"email" => email, "password" => password}, cookie)
  end

  def post(path, fields, cookie, origin = @origin)
    uri = URI(@origin + path)
    request = Net::HTTP::Post.new(uri)
    request["Host"] = "authors.example"
    request["Origin"] = origin
    request["Cookie"] = cookie
    request.set_form_data(fields)
    Net::HTTP.start("127.0.0.1", @port) { |http| http.request(request) }
  end
end
