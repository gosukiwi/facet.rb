# frozen_string_literal: false

require 'minitest/autorun'
require 'open3'
require 'facet/postgres'
require_relative 'disposable_database'

class PostgresMigrationsTest < Minitest::Test
  include DisposableDatabase

  def test_posts_migrations_are_repeatable
    skip 'Set FACET_TEST_PG_URL for disposable PostgreSQL tests' unless ENV['FACET_TEST_PG_URL']
    with_database do |url|
      app = File.expand_path('..', __dir__)
      2.times { apply_migrations(app, url) }
      PG.connect(url) do |db|
        assert_equal '0', db.exec('SELECT count(*) FROM posts').getvalue(0, 0)
        assert_equal '0', db.exec('SELECT count(*) FROM sessions').getvalue(0, 0)
      end
    end
  end

  private

  def apply_migrations(app, url)
    output, status = Open3.capture2e({ 'FACET_DATABASE' => url }, 'facet', 'migrate', chdir: app)
    assert status.success?, output
  end
end

class PostgresSessionMigrationTest < Minitest::Test
  include DisposableDatabase

  def test_preserves_existing_sessions_and_merges_active_updates
    skip 'Set FACET_TEST_PG_URL for disposable PostgreSQL tests' unless ENV['FACET_TEST_PG_URL']
    require_relative '../application'
    with_database do |url|
      prepare_legacy_session(url)
      assert_preserved_session(url)
    end
  end

  private

  def migration_sql(name)
    File.read(File.expand_path("../migrations/postgresql/#{name}.sql", __dir__))
  end

  def prepare_legacy_session(url)
    PG.connect(url) do |db|
      db.exec(migration_sql('002_accounts'))
      db.exec("INSERT INTO authors (id, email, salt, password_hash) VALUES (1, 'a', 's', 'p')")
      db.exec("INSERT INTO sessions VALUES ('old', 1, 100)")
      db.exec(migration_sql('004_sessions'))
    end
  end

  def assert_preserved_session(url)
    connection = Facet::Postgres.open(url)
    assert_updates_preserve_the_session(Facet::Session::SQLStore.new(connection))
  ensure
    connection&.close
  end

  def assert_updates_preserve_the_session(store)
    assert_equal({ 'data' => { 'author_id' => 1 }, 'expires_at' => 100 }, store.load('old'))
    store.update_if_active('old', { 'a' => [true, 1] }, 50)
    store.update_if_active('old', { 'b' => [true, 2] }, 50)
    assert_equal({ 'author_id' => 1, 'a' => 1, 'b' => 2 }, store.load('old')['data'])
    store.delete('old')
    store.update_if_active('old', { 'a' => [true, 3] }, 50)
    assert_nil store.load('old')
  end
end
