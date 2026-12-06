# frozen_string_literal: false

require 'minitest/autorun'
require 'open3'
require_relative 'disposable_database'

class PostgresMigrationsTest < Minitest::Test
  include DisposableDatabase

  def test_posts_migrations_are_repeatable
    skip 'Set FACET_TEST_PG_URL for disposable PostgreSQL tests' unless ENV['FACET_TEST_PG_URL']
    with_database do |url|
      app = File.expand_path('..', __dir__)
      2.times do
        output, status = Open3.capture2e({ 'FACET_DATABASE' => url }, 'facet', 'migrate', chdir: app)
        assert status.success?, output
      end
      PG.connect(url) do |db|
        assert_equal '0', db.exec('SELECT count(*) FROM posts').getvalue(0, 0)
        assert_equal '0', db.exec('SELECT count(*) FROM sessions').getvalue(0, 0)
      end
    end
  end
end

class PostgresSessionMigrationTest < Minitest::Test
  include DisposableDatabase

  def test_preserves_existing_sessions_and_merges_active_updates
    skip 'Set FACET_TEST_PG_URL for disposable PostgreSQL tests' unless ENV['FACET_TEST_PG_URL']
    require_relative '../application'
    with_database do |url|
      PG.connect(url) do |db|
        db.exec(File.read(File.expand_path('../migrations/postgresql/002_accounts.sql', __dir__)))
        db.exec("INSERT INTO authors (id, email, salt, password_hash) VALUES (1, 'a', 's', 'p')")
        db.exec("INSERT INTO sessions VALUES ('old', 1, 100)")
        db.exec(File.read(File.expand_path('../migrations/postgresql/004_sessions.sql', __dir__)))
      end
      connection = Facet::Postgres.open(url)
      begin
        store = PostsSessionStore.new(connection)
        assert_equal({ 'data' => { 'author_id' => 1 }, 'expires_at' => 100 }, store.load('old'))
        store.update_if_active('old', { 'a' => [true, 1] }, 50)
        store.update_if_active('old', { 'b' => [true, 2] }, 50)
        assert_equal({ 'author_id' => 1, 'a' => 1, 'b' => 2 }, store.load('old')['data'])
        store.delete('old')
        store.update_if_active('old', { 'a' => [true, 3] }, 50)
        assert_nil store.load('old')
      ensure
        connection.close
      end
    end
  end
end
