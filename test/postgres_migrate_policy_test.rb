require "minitest/autorun"

require "pg"
require_relative "../framework/postgres_migrate"

class PostgresMigratePolicyTest < Minitest::Test
  def test_connection_uses_explicit_tls_policy
    captured = nil
    original = PG.method(:connect)
    old_service = ENV["PGSERVICE"]
    ENV["PGSERVICE"] = "ambient"
    PG.define_singleton_method(:connect) { |**options, &block| captured = [options, ENV["PGSERVICE"]]; Object.new.tap { |db| def db.close; end } }
    begin
      Facet::PostgresMigrate.run("postgres://alice@db.example/db", [])
    ensure
      PG.define_singleton_method(:connect, original)
      ENV["PGSERVICE"] = old_service
    end
    assert_nil captured[1]
    assert_equal({host: "db.example", port: 5432, dbname: "db", user: "alice", password: nil,
      sslmode: "verify-full", sslrootcert: "system", gssencmode: "disable", passfile: File::NULL, sslcertmode: "disable"}, captured[0])
  end

  def test_ambient_libpq_settings_do_not_affect_connection_and_are_restored
    names = %w[PGHOSTADDR PGPASSWORD PGSERVICE PGSSLMODE PGSSLROOTCERT PGOPTIONS PGPASSFILE]
    original_env = names.to_h { |name| [name, ENV[name]] }
    names.each { |name| ENV[name] = "ambient" }
    captured = nil
    original = PG.method(:connect)
    PG.define_singleton_method(:connect) do |**options|
      captured = [options, names.to_h { |name| [name, ENV[name]] }]
      Object.new.tap { |db| def db.close; end }
    end
    begin
      Facet::PostgresMigrate.run("postgres://alice@db.example/db", [])
      assert_equal names.to_h { |name| [name, nil] }, captured[1]
      assert_equal File::NULL, captured[0][:passfile]
      assert_equal "disable", captured[0][:sslcertmode]
      assert_equal names.to_h { |name| [name, "ambient"] }, names.to_h { |name| [name, ENV[name]] }
    ensure
      PG.define_singleton_method(:connect, original)
      original_env.each { |name, value| ENV[name] = value }
    end
  end

  def test_restores_environment_when_connection_fails
    original = PG.method(:connect)
    old_hostaddr = ENV["PGHOSTADDR"]
    ENV["PGHOSTADDR"] = "ambient"
    PG.define_singleton_method(:connect) { |**_options| raise PG::ConnectionBad, "failed" }
    begin
      assert_raises(PG::ConnectionBad) { Facet::PostgresMigrate.run("postgres://alice@db.example/db", []) }
      assert_equal "ambient", ENV["PGHOSTADDR"]
    ensure
      PG.define_singleton_method(:connect, original)
      ENV["PGHOSTADDR"] = old_hostaddr
    end
  end

  def test_disable_does_not_request_the_system_store
    captured = nil
    original = PG.method(:connect)
    PG.define_singleton_method(:connect) { |**options| captured = options; Object.new.tap { |db| def db.close; end } }
    begin
      Facet::PostgresMigrate.run("postgres://alice@db.example/db?sslmode=disable", [])
    ensure
      PG.define_singleton_method(:connect, original)
    end
    assert_equal "", captured[:sslrootcert]
  end
end
