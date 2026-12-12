require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "sqlite3"
require_relative "../framework/schema_install"

class SchemaInstallUnitTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FRAMEWORK = File.join(ROOT, "framework")

  def with_runtime(runtime = FRAMEWORK)
    original = Facet::Build.instance_method(:facet_runtime)
    had_spinel_dir = ENV.key?("SPINEL_DIR")
    saved_spinel_dir = ENV["SPINEL_DIR"]
    ENV["SPINEL_DIR"] = runtime
    Facet::Build.define_method(:facet_runtime) { runtime }
    yield
  ensure
    Facet::Build.define_method(:facet_runtime, original)
    had_spinel_dir ? ENV["SPINEL_DIR"] = saved_spinel_dir : ENV.delete("SPINEL_DIR")
  end

  def with_env(overrides)
    saved = {}
    overrides.each_key { |key| saved[key] = ENV.key?(key) ? ENV[key] : :__unset__ }
    overrides.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    saved.each { |key, value| value == :__unset__ ? ENV.delete(key) : ENV[key] = value }
  end

  def test_defaults_to_sqlite_when_facet_database_is_unset_or_file_path
    [nil, "db/development.sqlite3"].each do |database|
      Dir.mktmpdir("facet schema unit ") do |app|
        with_runtime do
          with_env("FACET_DATABASE" => database, "FACET_ENV_FILE" => nil) do
            out, = capture_io { Facet::SchemaInstall.new(app, :jobs).run }
            up = File.join(app, "migrations/001_background_jobs.up.sql")
            down = File.join(app, "migrations/001_background_jobs.down.sql")

            assert_equal File.read(File.join(FRAMEWORK, "facet/jobs/schema/sqlite.up.sql")), File.read(up)
            assert_equal File.read(File.join(FRAMEWORK, "facet/jobs/schema/sqlite.down.sql")), File.read(down)
            assert_includes out, "migrations/001_background_jobs.up.sql\n"
            assert_includes out, "migrations/001_background_jobs.down.sql\n"
            assert_includes out, "./build/server worker"
            refute Dir.exist?(File.join(app, "migrations/postgresql"))
          end
        end
      end
    end
  end

  def test_infers_postgresql_from_facet_database_url
    %w[postgresql://localhost/app postgres://user:pass@localhost:5432/app].each do |url|
      Dir.mktmpdir("facet schema pg ") do |app|
        with_runtime do
          with_env("FACET_DATABASE" => url, "FACET_ENV_FILE" => nil) do
            capture_io { Facet::SchemaInstall.new(app, :jobs).run }
            up = File.join(app, "migrations/001_background_jobs.up.sql")
            down = File.join(app, "migrations/001_background_jobs.down.sql")

            assert_equal File.read(File.join(FRAMEWORK, "facet/jobs/schema/postgresql.up.sql")), File.read(up)
            assert_equal File.read(File.join(FRAMEWORK, "facet/jobs/schema/postgresql.down.sql")), File.read(down)
            refute Dir.exist?(File.join(app, "migrations/postgresql"))
          end
        end
      end
    end
  end

  def test_infers_postgresql_from_facet_env_file
    Dir.mktmpdir("facet schema env ") do |app|
      env_file = File.join(app, ".env")
      File.write(env_file, "FACET_DATABASE=postgresql://localhost/from_env\n")
      with_runtime do
        with_env("FACET_DATABASE" => nil, "FACET_ENV_FILE" => env_file) do
          capture_io { Facet::SchemaInstall.new(app, :cache).run }
          up = File.join(app, "migrations/001_facet_cache.up.sql")
          down = File.join(app, "migrations/001_facet_cache.down.sql")

          assert_equal File.read(File.join(FRAMEWORK, "facet/cache/schema/postgresql.up.sql")), File.read(up)
          assert_equal File.read(File.join(FRAMEWORK, "facet/cache/schema/postgresql.down.sql")), File.read(down)
        end
      end
    end
  end

  def test_numbers_after_existing_migration_preserves_edits_and_repairs_missing_down
    Dir.mktmpdir("facet schema version ") do |app|
      FileUtils.mkdir_p(File.join(app, "migrations"))
      File.write(File.join(app, "migrations/009_existing.up.sql"), "CREATE TABLE existing (id INTEGER);")
      with_runtime do
        with_env("FACET_DATABASE" => nil, "FACET_ENV_FILE" => nil) do
          capture_io { Facet::SchemaInstall.new(app, :jobs).run }
          up = File.join(app, "migrations/010_background_jobs.up.sql")
          down = File.join(app, "migrations/010_background_jobs.down.sql")
          assert File.file?(up)
          assert File.file?(down)

          File.write(up, "user changes")
          File.delete(down)

          capture_io { Facet::SchemaInstall.new(app, :jobs).run }
          assert_equal "user changes", File.read(up)
          assert_equal File.read(File.join(FRAMEWORK, "facet/jobs/schema/sqlite.down.sql")), File.read(down)
        end
      end
    end
  end

  def test_rejects_conflicting_migrations
    Dir.mktmpdir("facet schema conflict ") do |app|
      FileUtils.mkdir_p(File.join(app, "migrations"))
      File.write(File.join(app, "migrations/001_background_jobs.down.sql"), "DROP TABLE facet_jobs;")
      with_runtime do
        with_env("FACET_DATABASE" => nil, "FACET_ENV_FILE" => nil) do
          error = assert_raises(RuntimeError) { Facet::SchemaInstall.new(app, :jobs).run }
          assert_equal "Conflicting background jobs migrations; reconcile migrations before running facet schema install jobs", error.message
          refute File.exist?(File.join(app, "migrations/001_background_jobs.up.sql"))

          File.write(File.join(app, "migrations/002_background_jobs.up.sql"), "CREATE TABLE facet_jobs (id INTEGER);")
          error = assert_raises(RuntimeError) { Facet::SchemaInstall.new(app, :jobs).run }
          assert_equal "Conflicting background jobs migrations; reconcile migrations before running facet schema install jobs", error.message
        end
      end
    end
  end

  def test_rejects_missing_templates_in_resolved_runtime
    Dir.mktmpdir("facet schema missing ") do |app|
      runtime = File.join(app, "runtime")
      FileUtils.cp_r(FRAMEWORK, runtime)
      File.delete(File.join(runtime, "facet/jobs/schema/sqlite.down.sql"))
      with_runtime(runtime) do
        with_env("FACET_DATABASE" => nil, "FACET_ENV_FILE" => nil) do
          error = assert_raises(RuntimeError) { Facet::SchemaInstall.new(app, :jobs).run }
          assert_includes error.message, "Missing background jobs schema in resolved Facet runtime"
        end
      end
    end
  end

  def test_sqlite_up_and_down_schemas_apply_and_revert_cleanly
    {
      jobs: "facet_jobs",
      cache: "facet_cache_entries"
    }.each do |schema, table|
      database = SQLite3::Database.new(":memory:")
      database.execute_batch(File.read(File.join(FRAMEWORK, "facet/#{schema}/schema/sqlite.up.sql")))
      assert_equal 1, database.get_first_value("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = ?", [table])
      database.execute_batch(File.read(File.join(FRAMEWORK, "facet/#{schema}/schema/sqlite.down.sql")))
      assert_equal 0, database.get_first_value("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = ?", [table])
    ensure
      database&.close
    end
  end

  def test_uses_injected_environment_without_mutating_global_env
    Dir.mktmpdir("facet schema injected env ") do |app|
      with_runtime do
        with_env("FACET_DATABASE" => nil, "FACET_ENV_FILE" => nil) do
          env = Facet::Environment.new({"FACET_DATABASE" => "postgresql://injected.example/app", "SPINEL_DIR" => FRAMEWORK})
          capture_io { Facet::SchemaInstall.new(app, :jobs, env: env).run }
          up = File.join(app, "migrations/001_background_jobs.up.sql")
          down = File.join(app, "migrations/001_background_jobs.down.sql")

          assert_equal File.read(File.join(FRAMEWORK, "facet/jobs/schema/postgresql.up.sql")), File.read(up)
          assert_equal File.read(File.join(FRAMEWORK, "facet/jobs/schema/postgresql.down.sql")), File.read(down)
          assert_nil ENV["FACET_DATABASE"]
        end
      end
    end
  end

  def test_loads_facet_env_file_into_injected_environment_without_mutating_global_env
    Dir.mktmpdir("facet schema injected env file ") do |app|
      env_file = File.join(app, ".env")
      File.write(env_file, "FACET_DATABASE=postgresql://localhost/from_injected_env\n")
      with_runtime do
        with_env("FACET_DATABASE" => nil, "FACET_ENV_FILE" => nil) do
          env = Facet::Environment.new({"FACET_ENV_FILE" => env_file, "SPINEL_DIR" => FRAMEWORK})
          capture_io { Facet::SchemaInstall.new(app, :jobs, env: env).run }
          up = File.join(app, "migrations/001_background_jobs.up.sql")
          down = File.join(app, "migrations/001_background_jobs.down.sql")

          assert_equal File.read(File.join(FRAMEWORK, "facet/jobs/schema/postgresql.up.sql")), File.read(up)
          assert_equal File.read(File.join(FRAMEWORK, "facet/jobs/schema/postgresql.down.sql")), File.read(down)
          assert_equal "postgresql://localhost/from_injected_env", env["FACET_DATABASE"]
          assert_nil ENV["FACET_DATABASE"]
        end
      end
    end
  end
end
