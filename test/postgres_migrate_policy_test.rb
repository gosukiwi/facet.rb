require "minitest/autorun"

require "pg"
require_relative "../framework/facet/postgres"
require_relative "../framework/facet/postgres_migrations"

class PostgresMigratePolicyTest < Minitest::Test
  def test_connection_uses_explicit_tls_and_credential_defaults
    options = connection_options("postgres://alice@db.example/db")

    assert_equal({
      host: "db.example", hostaddr: "", port: 5432, dbname: "db", user: "alice", password: "",
      sslmode: "verify-full", sslrootcert: "system", gssencmode: "disable", passfile: File::NULL,
      sslcertmode: "disable", options: ""
    }, options.slice(:host, :hostaddr, :port, :dbname, :user, :password,
      :sslmode, :sslrootcert, :gssencmode, :passfile, :sslcertmode, :options))
  end

  def test_disable_does_not_request_the_system_store
    options = connection_options("postgres://alice@db.example/db?sslmode=disable")

    assert_equal "disable", options[:sslmode]
    assert_equal "", options[:sslrootcert]
  end

  private

  def connection_options(url)
    original = PG.method(:connect)
    captured = nil
    PG.define_singleton_method(:connect) do |**options|
      captured = options
      Object.new.tap do |db|
        def db.exec(_sql); end
        def db.close; end
      end
    end
    Facet::PostgresMigrations.run_command(-> { Facet::Postgres.open(url) }, [], [])
    captured
  ensure
    PG.define_singleton_method(:connect, original)
  end
end
