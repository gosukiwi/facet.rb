require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../framework/build"

class PostgresTest < Minitest::Test
  FRAMEWORK = File.expand_path("../framework", __dir__)
  FIXTURE = File.expand_path("fixtures/postgres_connection.rb", __dir__)

  def test_mri_startup_error_hides_driver_details
    require_relative "../framework/facet/postgres"
    original = PG.method(:connect)
    PG.define_singleton_method(:connect) { |**| raise PG::ConnectionBad, "test-secret" }

    begin
      raise "Earlier test-secret error"
    rescue RuntimeError
      error = assert_raises(RuntimeError) { Facet::Postgres.open("postgres://user:test-secret@localhost/db") }
    end
    assert_equal "Cannot open the configured PostgreSQL database", error.message
    assert_nil error.cause
  ensure
    PG.define_singleton_method(:connect, original) if original
  end

  def test_connection_on_mri
    skip "Set FACET_TEST_PG_TLS_URL for the PostgreSQL TLS test" unless ENV["FACET_TEST_PG_TLS_URL"]

    output, status = Open3.capture2e(RbConfig.ruby, "-I", FRAMEWORK, FIXTURE)
    assert status.success?, output
    assert_includes output, "PostgreSQL connection verified"
  end

  def test_connection_on_spinel
    skip "Set FACET_TEST_PG_TLS_URL and SPINEL_DIR for the native PostgreSQL TLS test" unless ENV["FACET_TEST_PG_TLS_URL"] && ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-postgres") do |app|
      File.write(File.join(app, "spin.toml"), <<~TOML)
        [package]
        name = "facet-postgres-test"
        [dependencies]
        facet = { path = #{FRAMEWORK.dump} }
      TOML
      executable = File.join(app, "postgres-test")
      Facet::Build.new(app).compile_operation_test(FIXTURE, executable)
      output, status = Open3.capture2e(executable)
      assert status.success?, output
      assert_includes output, "PostgreSQL connection verified"
    end
  end
end
