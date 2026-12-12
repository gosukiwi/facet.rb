require 'minitest/autorun'
require 'sqlite3'
require_relative '../framework/facet/session/sql'
require_relative '../framework/facet/rate_limit/sql'
require_relative '../framework/facet/application'

class BuiltinSQLStoresTest < Minitest::Test
  def setup
    @db = SQLite3::Database.new(':memory:')
    %w[session rate_limit].each do |feature|
      @db.execute_batch(File.read(File.expand_path("../framework/facet/#{feature}/schema/sqlite.up.sql", __dir__)))
    end
  end

  def teardown
    @db.close
  end

  def test_session_store_uses_fresh_schema
    store = Facet::Session::SQLStore.new(@db)
    expiry = Time.now.to_i + 60
    store.replace(nil, 'digest', { 'user' => 1 }, expiry)
    store.update_if_active('digest', { 'notice' => [true, 'hello'] }, expiry - 1)
    assert_equal({ 'data' => { 'user' => 1, 'notice' => 'hello' }, 'expires_at' => expiry }, store.load('digest'))
    assert store.delete_value_if_active('digest', 'notice', 'hello', expiry - 1)
  end

  def test_rate_limit_store_uses_fresh_schema
    store = Facet::RateLimit::SQLStore.new(@db, clock: -> { 1000 })
    assert_nil store.consume('login', 'client', 1, 10)
    assert_equal 10, store.consume('login', 'client', 1, 10)
  end
end

class BuiltinPostgresSQLStoresTest < Minitest::Test
  def test_stores_use_fresh_postgresql_schemas
    skip 'Set FACET_TEST_PG_URL for disposable PostgreSQL tests' unless ENV['FACET_TEST_PG_URL']

    require 'pg'
    require 'securerandom'
    require 'uri'
    require_relative '../framework/facet/postgres'
    admin_url = ENV.fetch('FACET_TEST_PG_URL')
    name = "facet_stores_#{SecureRandom.hex(8)}"
    uri = URI(admin_url)
    uri.path = "/#{name}"
    PG.connect(admin_url) do |admin|
      admin.exec("CREATE DATABASE #{name}")
      begin
        exercise_stores(uri.to_s)
      ensure
        admin.exec("DROP DATABASE #{name}")
      end
    end
  end

  private

  def exercise_stores(url)
    begin
      db = Facet::Postgres.open(url)
      begin
        %w[session rate_limit cache].each do |feature|
          File.read(File.expand_path("../framework/facet/#{feature}/schema/postgresql.up.sql", __dir__)).split(';').each do |sql|
            db.execute(sql) unless sql.strip.empty?
          end
        end
        app = Facet::Application.new(database: ->(*) { db }, cache: :sql, operations: ->(services) { services })
        services = app.handler_slot('build', []).operations
        assert services.cache.write('key', { 'value' => 1 }, expires_in: 60)
        assert_equal({ 'value' => 1 }, services.cache.read('key'))
        assert_equal [['1']], db.execute("SELECT count(*) FROM facet_cache_entries WHERE cache_key = 'key'")
        sessions = Facet::Session::SQLStore.new(db)
        expiry = Time.now.to_i + 60
        sessions.replace(nil, 'digest', { 'user' => 1 }, expiry)
        assert_equal({ 'data' => { 'user' => 1 }, 'expires_at' => expiry }, sessions.load('digest'))
        limits = Facet::RateLimit::SQLStore.new(db, clock: -> { 1000 })
        assert_nil limits.consume('login', 'client', 1, 10)
        assert_equal 10, limits.consume('login', 'client', 1, 10)
      ensure
        db&.close
      end
    end
  end
end
