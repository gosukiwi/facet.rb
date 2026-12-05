require "minitest/autorun"
require_relative "../framework/facet/postgres_config"

class PostgresConfigTest < Minitest::Test
  def test_defaults_and_decoding
    config = Facet::PostgresConfig.parse("postgres://al%69ce:p%40ss@db.example:5433/my%20db")
    assert_equal ["db.example", 5433, "my db", "alice", "p@ss", "verify-full", nil],
      [config.host, config.port, config.database, config.user, config.password, config.sslmode, config.sslrootcert]
    config = Facet::PostgresConfig.parse("postgresql://alice@db.example/db?sslmode=disable")
    assert_nil config.password
    assert_equal "disable", config.sslmode
    assert_equal 5432, config.port
    assert_equal "/tmp/ca.pem", Facet::PostgresConfig.parse("postgres://u@h/d?sslrootcert=%2Ftmp%2Fca.pem").sslrootcert
  end

  def test_invalid_uri_error_does_not_expose_credentials_in_full_message
    begin
      raise "Earlier secret error"
    rescue RuntimeError
      error = assert_raises(ArgumentError) { Facet::PostgresConfig.parse("postgres://u:secret@h/db with space") }
    end

    refute_includes error.full_message, "secret"
    assert_nil error.cause
  end

  def test_rejects_ambiguous_or_insecure_urls_without_exposing_secrets
    ["postgres://u:secret@h/d?sslmode=require", "postgres://u:secret@h/d?sslmode=disable&sslmode=verify-full", "postgres://u:secret@h/d?host=other", "postgres://u:secret@h/d#fragment", "postgres://u:secret@h/", "postgres://u:secret@h/d?sslrootcert=system", "postgres://u:secret@h/d?sslrootcert=%00", "postgres://u:secret@host%2Cother/d", "postgres://u:secret@h/db%3Dother"].each do |url|
      error = assert_raises(ArgumentError) { Facet::PostgresConfig.parse(url) }
      refute_includes error.message, "secret"
    end
  end
end
