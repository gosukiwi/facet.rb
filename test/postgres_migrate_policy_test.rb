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
      sslmode: "verify-full", sslrootcert: "system", gssencmode: "disable"}, captured[0])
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
