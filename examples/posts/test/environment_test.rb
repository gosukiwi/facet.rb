require "minitest/autorun"
require "tmpdir"
require_relative "../application"

class PostsEnvironmentTest < Minitest::Test
  def test_injected_database_settings_select_path_and_synchronous_mode
    Dir.mktmpdir do |directory|
      variables = {"FACET_DATABASE" => File.join(directory, "posts.sqlite3"),
                   "POSTS_SQLITE_SYNCHRONOUS" => "NORMAL"}
      environment = Facet::Environment.new(variables)
      database = Infrastructure::Database.open(environment.fetch("FACET_DATABASE"), environment: environment)
      database.execute("CREATE TABLE records (id INTEGER)")
      assert File.exist?(variables.fetch("FACET_DATABASE"))
      assert_equal [[1]], database.execute("PRAGMA synchronous")
    ensure
      database.close if database
    end
  end
end
