require "minitest/autorun"
require "open3"
require "securerandom"
require "timeout"
require "tmpdir"
require "uri"
require_relative "../framework/build"

class CacheSQLProcessTest < Minitest::Test
  FRAMEWORK = File.expand_path("../framework", __dir__)
  FIXTURE = File.expand_path("fixtures/cache_sql_process.rb", __dir__)

  def test_compiled_sqlite_store_shares_entries_between_processes
    skip "Set SPINEL_DIR for the compiled SQLite cache test" unless ENV["SPINEL_DIR"]

    with_compiled_store do |app, executable|
      verify_store(executable, "sqlite", File.join(app, "cache.sqlite3"))
    end
  end

  def test_compiled_postgresql_store_shares_entries_between_processes
    skip "Set SPINEL_DIR for the compiled PostgreSQL cache test" unless ENV["SPINEL_DIR"]

    with_postgresql_database do |url|
      with_compiled_store do |_app, executable|
        verify_store(executable, "postgresql", url)
      end
    end
  end

  def test_postgresql_prune_preserves_an_entry_refreshed_by_a_concurrent_writer
    with_postgresql_database do |url|
      require_relative "../framework/facet/cache/sql"
      require_relative "../framework/facet/postgres"
      writer = Facet::Postgres.open(url)
      pruning = nil
      begin
        pruner = Facet::Postgres.open(url)
        File.read(File.join(FRAMEWORK, "facet/cache/schema/postgresql.up.sql")).split(";").each do |sql|
          writer.execute(sql) unless sql.strip.empty?
        end
        writer.execute("INSERT INTO facet_cache_entries VALUES ('key', '1', 0)")
        pruner.execute("SET statement_timeout = '10s'")
        pid = pruner.execute("SELECT pg_backend_pid()").first.first
        store = Facet::Cache::SQLStore.new(writer, dialect: :postgresql)

        writer.transaction do
          assert store.write("key", 2, expires_in: 60)
          pruning = Thread.new { Facet::Cache::SQLStore.new(pruner, dialect: :postgresql).prune(limit: 1) }
          # Prune sees the old deadline until the refresh commits and is blocked on the row.
          Timeout.timeout(5) do
            until writer.execute("SELECT cardinality(pg_blocking_pids($1)) > 0", [pid]) == [["t"]]
              flunk "Prune completed before the refresh committed: #{pruning.value}" unless pruning.alive?

              sleep 0.01
            end
          end
        end

        assert_equal 0, pruning.value
        assert_equal 2, store.read("key")
      ensure
        begin
          pruning&.join
        ensure
          pruner&.close
          writer.close
        end
      end
    end
  end

  private

  def with_postgresql_database
    url = ENV["FACET_TEST_PG_URL"]
    skip "Set FACET_TEST_PG_URL for PostgreSQL cache tests" unless url

    require "pg"
    database = "facet_cache_#{SecureRandom.hex(8)}"
    uri = URI.parse(url)
    uri.path = "/#{database}"
    PG.connect(url) do |administration|
      administration.exec("CREATE DATABASE #{database}")
      begin
        yield uri.to_s
      ensure
        administration.exec("DROP DATABASE #{database}")
      end
    end
  end

  def with_compiled_store
    Dir.mktmpdir("facet-cache-sql") do |app|
      File.write(File.join(app, "spin.toml"), <<~TOML)
        [package]
        name = "facet-cache-sql-test"
        [dependencies]
        facet = { path = #{FRAMEWORK.dump} }
      TOML
      executable = File.join(app, "cache-test")
      Facet::Build.new(app).compile_operation_test(FIXTURE, executable)
      yield app, executable
    end
  end

  def verify_store(executable, dialect, location)
    env = {
      "FACET_CACHE_DIALECT" => dialect,
      "FACET_DATABASE" => location,
      "FACET_CACHE_SCHEMA" => File.join(FRAMEWORK, "facet/cache/schema/#{dialect}.up.sql")
    }
    %w[write read].each do |phase|
      output, status = Open3.capture2e(env, executable, phase)
      assert status.success?, "#{phase} failed: #{output}"
    end
  end
end
