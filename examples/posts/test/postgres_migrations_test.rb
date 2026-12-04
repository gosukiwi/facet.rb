require "minitest/autorun"
require_relative "disposable_database"
require_relative "../../../framework/migrate"

class PostgresMigrationsTest < Minitest::Test
  include DisposableDatabase

  def test_posts_migrations_are_repeatable
    skip "Set FACET_TEST_PG_URL for disposable PostgreSQL tests" unless ENV["FACET_TEST_PG_URL"]
    with_database do |url|
      migration = Facet::Migrate.new(File.expand_path("..", __dir__), url)
      2.times { migration.run }
      PG.connect(url) do |db|
        assert_equal "0", db.exec("SELECT count(*) FROM posts").getvalue(0, 0)
        assert_equal "0", db.exec("SELECT count(*) FROM sessions").getvalue(0, 0)
      end
    end
  end
end
