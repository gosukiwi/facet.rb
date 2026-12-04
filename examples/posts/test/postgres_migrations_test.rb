require "minitest/autorun"
require "pg"
require "securerandom"
require "uri"
require_relative "../../../framework/migrate"

class PostgresMigrationsTest < Minitest::Test
  def test_posts_migrations_are_repeatable
    admin = ENV["FACET_TEST_PG_URL"]
    skip "Set FACET_TEST_PG_URL for disposable PostgreSQL tests" unless admin
    name = "facet_test_#{SecureRandom.hex(8)}"
    PG.connect(admin) do |control|
      control.exec("CREATE DATABASE #{name}")
      begin
        url = URI(admin)
        url.path = "/#{name}"
        migration = Facet::Migrate.new(File.expand_path("..", __dir__), url.to_s)
        2.times { migration.run }
        PG.connect(url.to_s) do |db|
          assert_equal "0", db.exec("SELECT count(*) FROM posts").getvalue(0, 0)
          assert_equal "0", db.exec("SELECT count(*) FROM sessions").getvalue(0, 0)
        end
      ensure
        control.exec("DROP DATABASE #{name}")
      end
    end
  end
end
