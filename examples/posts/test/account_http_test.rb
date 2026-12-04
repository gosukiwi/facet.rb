require "minitest/autorun"
require "net/http"
require "tmpdir"
require "sqlite3"
require_relative "../../../framework/migrate"

class AccountHTTPTest < Minitest::Test
  APP = File.expand_path("..", __dir__)

  def test_account_workflow_across_independent_clients_and_restart
    skip "Build the posts app first" unless File.executable?(File.join(APP, "build/server"))
    Dir.mktmpdir do |dir|
      @database = File.join(dir, "accounts.sqlite3")
      Facet::Migrate.new(APP, @database).run
      start_server
      assert_includes get("/signup").body, 'autocomplete="new-password"'
      assert_includes get("/login").body, 'autocomplete="current-password"'
      assert_includes authenticate("/signup", "invalid", "nothing").body, "valid email"
      signup = authenticate("/signup", "author@example.org", "correct horse")
      assert_equal "303", signup.code
      first = signup.fetch("Set-Cookie").split(";").first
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
      SQLite3::Database.new(@database) { |db| db.execute("UPDATE sessions SET expires_at = 0") }
      assert_includes get("/account", fresh).body, 'href="/signup"'
    ensure
      stop_server
    end
  end

  private

  def start_server
    @server = IO.popen([File.join(APP, "build/server"), "0", @database])
    @origin = @server.readline.split.last
  end

  def stop_server
    return unless @server
    Process.kill("TERM", @server.pid)
    @server.close
    @server = nil
  end

  def get(path, cookie = "")
    uri = URI(@origin + path)
    Net::HTTP.start(uri.host, uri.port) { |http| http.get(uri.path, {"Cookie" => cookie}) }
  end

  def authenticate(path, email, password, cookie = "")
    post(path, {"email" => email, "password" => password}, cookie)
  end

  def post(path, fields, cookie, origin = @origin)
    uri = URI(@origin + path)
    request = Net::HTTP::Post.new(uri)
    request["Origin"] = origin
    request["Cookie"] = cookie
    request.set_form_data(fields)
    Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }
  end
end
