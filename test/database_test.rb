require "minitest/autorun"
require "tmpdir"
require "open3"
require "rbconfig"
$LOAD_PATH.unshift(File.expand_path("../framework", __dir__))
require "facet/database"

class DatabaseTest < Minitest::Test
  def test_unset_is_optional_and_blank_is_rejected
    assert_nil Facet::Database.from_env(environment: Facet::Environment.new({}))
    error = assert_raises(RuntimeError) do
      Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => ""}))
    end
    assert_equal "FACET_DATABASE must name a database", error.message
  end

  def test_fallback_path_is_used_only_when_environment_is_unset
    Dir.mktmpdir do |directory|
      fallback = File.join(directory, "fallback.sqlite")
      selected = File.join(directory, "selected.sqlite")
      db = Facet::Database.from_env(environment: Facet::Environment.new({}), fallback_path: fallback)
      db.close
      assert File.exist?(fallback)
      db = Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => selected}), fallback_path: fallback)
      db.close
      assert File.exist?(selected)
      error = assert_raises(RuntimeError) do
        Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => ""}), fallback_path: fallback)
      end
      assert_equal "FACET_DATABASE must name a database", error.message
    end
  end

  def test_unsupported_url_scheme_does_not_expose_credentials
    error = assert_raises(ArgumentError) do
      Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => "mysql://user:secret@example.test/db"}))
    end
    refute_includes error.message, "secret"
  end

  def test_sqlite_opens_fresh_connections_and_applies_custom_synchronous_setting
    Dir.mktmpdir do |directory|
      env = Facet::Environment.new({"FACET_DATABASE" => File.join(directory, "test.sqlite3"), "APP_SYNC" => "NORMAL"})
      first = Facet::Database.from_env(environment: env, sqlite_synchronous_key: "APP_SYNC")
      second = Facet::Database.from_env(environment: env, sqlite_synchronous_key: "APP_SYNC")
      refute_same first, second
      assert_equal 1, first.get_first_value("PRAGMA synchronous") if SQLite3.libversion >= 3_051_003
      first.execute("CREATE TABLE records (id INTEGER)")
      assert_equal "records", second.get_first_value("SELECT name FROM sqlite_master WHERE name = 'records'")
    ensure
      first&.close
      second&.close
    end
  end

  def test_sqlite_defaults_to_full_synchronous_on_wal_engines
    require "sqlite3"
    skip "SQLite WAL configuration requires SQLite 3.51.3 or newer" if SQLite3.libversion < 3_051_003
    Dir.mktmpdir do |directory|
      environment = Facet::Environment.new({"FACET_DATABASE" => File.join(directory, "test.sqlite3")})
      database = Facet::Database.from_env(environment: environment)
      assert_equal "wal", database.get_first_value("PRAGMA journal_mode")
      assert_equal 2, database.get_first_value("PRAGMA synchronous")
    ensure
      database&.close
    end
  end

  def test_postgres_schemes_use_postgres_url_validation
    ["postgres://invalid", "postgresql://invalid"].each do |url|
      error = assert_raises(ArgumentError) { Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => url})) }
      assert_equal "Invalid PostgreSQL connection URL", error.message
    end
  end

  def test_postgres_connection_when_configured
    url = ENV["FACET_TEST_PG_URL"]
    skip "Set FACET_TEST_PG_URL to exercise PostgreSQL" unless url
    database = Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => url, "FACET_SQLITE_SYNCHRONOUS" => "invalid"}))
    assert_equal [["1"]], database.execute("SELECT 1")
  ensure
    database&.close
  end

  def test_sqlite_memory_and_invalid_synchronous_mode
    database = Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => ":memory:"}))
    assert_equal "memory", database.get_first_value("PRAGMA journal_mode")
    assert_raises(ArgumentError) do
      Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => ":memory:", "FACET_SQLITE_SYNCHRONOUS" => "OFF"}))
    end
  ensure
    database&.close
  end

  def test_native_database_dispatch
    skip "Set SPINEL_DIR for native database dispatch" unless ENV["SPINEL_DIR"]
    require_relative "../framework/build"
    Dir.mktmpdir("facet-database") do |app|
      framework = File.expand_path("../framework", __dir__)
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"database-test\"\n[dependencies]\nfacet = { path = #{framework.dump} }\n")
      executable = File.join(app, "database-test")
      Facet::Build.new(app).compile_operation_test(File.expand_path("fixtures/database_from_env.rb", __dir__), executable)
      output, status = Open3.capture2e(executable)
      assert status.success?, output
      assert_equal "database factory works\n", output
    end
  end

  def test_optional_configuration_does_not_load_database_drivers
    script = 'require "facet/database"; Facet::Database.from_env(environment: Facet::Environment.new({})); puts $LOADED_FEATURES.grep(%r{/(sqlite3|pg)(/|\\.)}).empty?'
    output, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), "-e", script)
    assert status.success?, output
    assert_equal "true\n", output
    sqlite_script = 'require "facet/database"; db = Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => ":memory:"})); db.close; puts $LOADED_FEATURES.grep(%r{/pg(/|\\.)}).empty?'
    output, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), "-e", sqlite_script)
    assert status.success?, output
    assert_equal "true\n", output
  end
end
