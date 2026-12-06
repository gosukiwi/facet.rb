require "minitest/autorun"
require "tmpdir"
require_relative "../application"

class EnvironmentTest < Minitest::Test
  def test_injected_settings_drive_database_and_lazy_mail_delivery
    Dir.mktmpdir do |directory|
      variables = {"FACET_DATABASE" => File.join(directory, "posts.sqlite3"),
                   "POSTS_SQLITE_SYNCHRONOUS" => "NORMAL", "POSTS_MAIL_MODE" => "preview"}
      environment = Posts::Environment.new(variables)
      database = Infrastructure::Database.open(environment.database, environment: environment)
      database.execute("CREATE TABLE records (id INTEGER)")
      assert File.exist?(variables.fetch("FACET_DATABASE"))
      assert_equal [[1]], database.execute("PRAGMA synchronous")
      mailer = Infrastructure::Mail.mailer(environment)
      variables["POSTS_MAIL_FROM"] = "posts@example.org"
      variables["POSTS_MAIL_PREVIEW_DIR"] = directory
      path = mailer.deliver(to: "reader@example.org", subject: "Hello", text: "Welcome")
      assert_includes File.read(path), "From: posts@example.org"
    ensure
      database.close if database
    end
  end
  def test_settings_are_read_and_validated_on_demand
    variables = {}
    environment = Posts::Environment.new(variables)
    assert_nil environment.mail_mode
    assert_equal "FULL", environment.sqlite_synchronous
    assert_raises(KeyError) { environment.database }
    variables["FACET_DATABASE"] = ""
    assert_equal "FACET_DATABASE must name a database", assert_raises(RuntimeError) { environment.database }.message
    variables["POSTS_MAIL_MODE"] = "off"
    assert_nil environment.mail_mode
    variables["POSTS_MAIL_MODE"] = "smtp"
    assert_equal "smtp", environment.mail_mode
    variables["POSTS_MAIL_MODE"] = "wrong"
    assert_raises(ArgumentError) { environment.mail_mode }
    variables["POSTS_MAIL_FROM"] = "Wrong <sender@example.org>"
    assert_equal "POSTS_MAIL_FROM must be a bare ASCII email address", assert_raises(ArgumentError) { environment.mail_from }.message
    variables["POSTS_MAIL_PREVIEW_DIR"] = ""
    assert_equal "POSTS_MAIL_PREVIEW_DIR must name a directory", assert_raises(ArgumentError) { environment.mail_preview_dir }.message
  end
end
