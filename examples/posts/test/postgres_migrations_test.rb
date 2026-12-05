require "minitest/autorun"
require "open3"
require_relative "disposable_database"

class PostgresMigrationsTest < Minitest::Test
  include DisposableDatabase

  def test_posts_migrations_are_repeatable
    skip "Set FACET_TEST_PG_URL for disposable PostgreSQL tests" unless ENV["FACET_TEST_PG_URL"]
    with_database do |url|
      app = File.expand_path("..", __dir__)
      2.times do
        output, status = Open3.capture2e("facet", "migrate", url, chdir: app)
        assert status.success?, output
      end
      PG.connect(url) do |db|
        assert_equal "0", db.exec("SELECT count(*) FROM posts").getvalue(0, 0)
        assert_equal "0", db.exec("SELECT count(*) FROM sessions").getvalue(0, 0)
      end
    end
  end
end
