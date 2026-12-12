require "minitest/autorun"
require "tmpdir"
require "open3"
require "fileutils"
require "rbconfig"
require "json"

require_relative "../framework/migrate"

class MigrateUnitTest < Minitest::Test
  CLI = File.expand_path("../bin/facet", __dir__)

  def test_files_returns_empty_when_migrations_directory_missing
    Dir.mktmpdir do |app|
      assert_equal [], Facet::Migrate.files(app)
    end
  end

  def test_files_discovers_up_and_optional_down_sorted_by_version
    Dir.mktmpdir do |app|
      dir = File.join(app, "migrations")
      Dir.mkdir(dir)
      File.write(File.join(dir, "010_add_slug.up.sql"), "ALTER TABLE posts ADD COLUMN slug TEXT;")
      File.write(File.join(dir, "002_create_comments.up.sql"), "CREATE TABLE comments (id INT);")
      File.write(File.join(dir, "002_create_comments.down.sql"), "DROP TABLE comments;")
      File.write(File.join(dir, "001_create-posts.up.sql"), "CREATE TABLE posts (id INT);")

      expected = [
        {
          version: 1,
          name: "001_create-posts",
          up_path: File.join(dir, "001_create-posts.up.sql"),
          down_path: nil
        },
        {
          version: 2,
          name: "002_create_comments",
          up_path: File.join(dir, "002_create_comments.up.sql"),
          down_path: File.join(dir, "002_create_comments.down.sql")
        },
        {
          version: 10,
          name: "010_add_slug",
          up_path: File.join(dir, "010_add_slug.up.sql"),
          down_path: nil
        }
      ]

      assert_equal expected, Facet::Migrate.files(app)
    end
  end

  def test_files_rejects_invalid_sql_filename
    Dir.mktmpdir do |app|
      dir = File.join(app, "migrations")
      Dir.mkdir(dir)
      File.write(File.join(dir, "001_create_posts.sql"), "CREATE TABLE posts (id INT);")

      error = assert_raises(RuntimeError) { Facet::Migrate.files(app) }
      assert_equal "Invalid migration filename 001_create_posts.sql; expected NUMBER_name.up.sql or NUMBER_name.down.sql",
        error.message
    end
  end

  def test_files_rejects_duplicate_up_versions
    Dir.mktmpdir do |app|
      dir = File.join(app, "migrations")
      Dir.mkdir(dir)
      File.write(File.join(dir, "001_a.up.sql"), "SELECT 1;")
      File.write(File.join(dir, "001_b.up.sql"), "SELECT 2;")

      error = assert_raises(RuntimeError) { Facet::Migrate.files(app) }
      assert_equal "Duplicate migration version 1", error.message
    end
  end

  def test_files_rejects_duplicate_down_versions
    Dir.mktmpdir do |app|
      dir = File.join(app, "migrations")
      Dir.mkdir(dir)
      File.write(File.join(dir, "001_a.up.sql"), "SELECT 1;")
      File.write(File.join(dir, "001_a.down.sql"), "SELECT 2;")
      File.write(File.join(dir, "001_b.down.sql"), "SELECT 3;")

      error = assert_raises(RuntimeError) { Facet::Migrate.files(app) }
      assert_equal "Duplicate down migration version 1", error.message
    end
  end

  def test_files_rejects_orphan_down_without_up
    Dir.mktmpdir do |app|
      dir = File.join(app, "migrations")
      Dir.mkdir(dir)
      File.write(File.join(dir, "001_a.down.sql"), "DROP TABLE a;")

      error = assert_raises(RuntimeError) { Facet::Migrate.files(app) }
      assert_equal "Orphan down migration 001_a.down.sql; missing matching .up.sql", error.message
    end
  end

  def test_files_rejects_orphan_down_with_mismatched_name
    Dir.mktmpdir do |app|
      dir = File.join(app, "migrations")
      Dir.mkdir(dir)
      File.write(File.join(dir, "001_a.up.sql"), "CREATE TABLE a (id INT);")
      File.write(File.join(dir, "001_b.down.sql"), "DROP TABLE b;")

      error = assert_raises(RuntimeError) { Facet::Migrate.files(app) }
      assert_equal "Orphan down migration 001_b.down.sql; missing matching .up.sql", error.message
    end
  end

  def test_parse_command_valid_forms
    assert_equal [:up, nil], Facet::Migrate.parse_command([])
    assert_equal [:up, nil], Facet::Migrate.parse_command(["up"])
    assert_equal [:down, 1], Facet::Migrate.parse_command(["down"])
    assert_equal [:down, 3], Facet::Migrate.parse_command(["down", "3"])
    assert_equal [:redo, 1], Facet::Migrate.parse_command(["redo"])
    assert_equal [:redo, 2], Facet::Migrate.parse_command(["redo", "2"])
    assert_equal [:status, nil], Facet::Migrate.parse_command(["status"])
  end

  def test_parse_command_rejects_invalid_step_counts
    %w[0 -1 abc 01 1.5].each do |raw_steps|
      error = assert_raises(RuntimeError) { Facet::Migrate.parse_command(["down", raw_steps]) }
      assert_equal "Invalid step count #{raw_steps}; expected a positive integer", error.message

      error = assert_raises(RuntimeError) { Facet::Migrate.parse_command(["redo", raw_steps]) }
      assert_equal "Invalid step count #{raw_steps}; expected a positive integer", error.message
    end
  end

  def test_parse_command_rejects_invalid_commands
    [
      ["up", "1"],
      ["status", "1"],
      ["down", "1", "2"],
      ["postgres://localhost/db"],
      ["unknown"]
    ].each do |args|
      error = assert_raises(RuntimeError) { Facet::Migrate.parse_command(args) }
      assert_equal "Invalid migrate command; expected: facet migrate [up | down [steps] | redo [steps] | status]",
        error.message
    end
  end

  def test_cli_help_shows_new_migrate_usage
    output, status = Open3.capture2e(CLI, "--help")
    assert status.success?, output
    assert_includes output, "facet migrate [up | down [steps] | redo [steps] | status]"
    refute_includes output, "facet migrate [database]"
  end

  def test_cli_forwards_two_migrate_args_to_server_and_validates_steps
    Dir.mktmpdir do |app|
      FileUtils.mkdir_p(File.join(app, "build"))
      server = File.join(app, "build", "server")
      File.write(server, "#!/usr/bin/env ruby\nputs ARGV.join(' ')\n")
      File.chmod(0o755, server)

      env = {"FACET_ENV_FILE" => nil, "FACET_DATABASE" => nil}
      output, status = Open3.capture2e(env, CLI, "migrate", "down", "2", chdir: app)
      assert status.success?, output
      assert_equal "migrate down 2\n", output

      output, status = Open3.capture2e(env, CLI, "migrate", "down", "0", chdir: app)
      refute status.success?
      assert_includes output, "Invalid step count 0; expected a positive integer"
    end
  end

  def test_run_passes_migration_entries_and_command_to_postgres_migrate
    Dir.mktmpdir do |app|
      dir = File.join(app, "migrations")
      Dir.mkdir(dir)
      up_path = File.join(dir, "001_create_posts.up.sql")
      down_path = File.join(dir, "001_create_posts.down.sql")
      File.write(up_path, "CREATE TABLE posts (id INT);")
      File.write(down_path, "DROP TABLE posts;")

      script = <<~RUBY
        require "json"
        require "migrate"
        require "postgres_migrate"
        module Facet::PostgresMigrate
          def self.run(url, migrations, command: :up, steps: nil, out: $stdout, env: nil)
            puts JSON.generate({url: url, migrations: migrations, command: command, steps: steps})
          end
        end
        Facet::Migrate.run(Dir.pwd, ["down", "2"])
      RUBY

      env = {"FACET_ENV_FILE" => nil, "FACET_DATABASE" => "postgresql://db.example/test"}
      framework = File.expand_path("../framework", __dir__)
      output, status = Open3.capture2e(env, RbConfig.ruby, "-I", framework, "-e", script, chdir: app)
      assert status.success?, output

      parsed = JSON.parse(output)
      assert_equal "postgresql://db.example/test", parsed["url"]
      assert_equal "down", parsed["command"]
      assert_equal 2, parsed["steps"]
      assert_equal [{
        "version" => 1,
        "name" => "001_create_posts",
        "up_path" => File.realpath(up_path),
        "down_path" => File.realpath(down_path)
      }], parsed["migrations"]
    end
  end

  def test_run_with_empty_migrations_passes_empty_array_for_status_and_down_but_raises_for_up
    Dir.mktmpdir do |app|
      script = <<~RUBY
        require "json"
        require "migrate"
        require "postgres_migrate"
        module Facet::PostgresMigrate
          def self.run(url, migrations, command: :up, steps: nil, out: $stdout, env: nil)
            puts JSON.generate({url: url, migrations: migrations, command: command, steps: steps})
          end
        end
        Facet::Migrate.run(Dir.pwd, ["status"])
        Facet::Migrate.run(Dir.pwd, ["down"])
      RUBY

      env = {"FACET_ENV_FILE" => nil, "FACET_DATABASE" => "postgresql://db.example/test"}
      framework = File.expand_path("../framework", __dir__)
      output, status = Open3.capture2e(env, RbConfig.ruby, "-I", framework, "-e", script, chdir: app)
      assert status.success?, output

      lines = output.lines.map { |line| JSON.parse(line) }
      assert_equal 2, lines.length
      assert_equal({"url" => "postgresql://db.example/test", "migrations" => [], "command" => "status", "steps" => nil}, lines[0])
      assert_equal({"url" => "postgresql://db.example/test", "migrations" => [], "command" => "down", "steps" => 1}, lines[1])

      up_script = <<~RUBY
        require "migrate"
        Facet::Migrate.run(Dir.pwd, ["up"])
      RUBY
      up_output, up_status = Open3.capture2e(env, RbConfig.ruby, "-I", framework, "-e", up_script, chdir: app)
      refute up_status.success?
      assert_includes up_output, "No SQL migrations in #{File.join(File.realpath(app), "migrations")}"
    end
  end

  def test_run_uses_injected_environment_without_mutating_global_env
    Dir.mktmpdir do |app|
      require_relative "../framework/postgres_migrate"
      had_db = ENV.key?("FACET_DATABASE")
      saved_db = ENV["FACET_DATABASE"]
      had_pgservice = ENV.key?("PGSERVICE")
      saved_pgservice = ENV["PGSERVICE"]

      ENV.delete("FACET_DATABASE")
      ENV["PGSERVICE"] = "ambient"

      env_source = {"FACET_DATABASE" => "postgresql://injected.example/db", "PGSERVICE" => "injected_service"}
      env = Facet::Environment.new(env_source)
      captured = nil
      original_pg_run = Facet::PostgresMigrate.method(:run)
      Facet::PostgresMigrate.define_singleton_method(:run) do |url, migrations, command: :up, steps: nil, out: $stdout, env: nil|
        captured = {url: url, migrations: migrations, command: command, steps: steps, env: env}
      end

      begin
        Facet::Migrate.run(app, ["status"], env: env)
        assert_equal "ambient", ENV["PGSERVICE"]
      ensure
        Facet::PostgresMigrate.define_singleton_method(:run, original_pg_run)
        had_db ? ENV["FACET_DATABASE"] = saved_db : ENV.delete("FACET_DATABASE")
        had_pgservice ? ENV["PGSERVICE"] = saved_pgservice : ENV.delete("PGSERVICE")
      end

      assert_equal "postgresql://injected.example/db", captured[:url]
      assert_equal :status, captured[:command]
      assert_same env, captured[:env]
      refute env.key?("PGSERVICE")
    end
  end

  def test_run_loads_facet_env_file_into_injected_environment_without_mutating_global_env
    Dir.mktmpdir do |app|
      require_relative "../framework/postgres_migrate"
      env_file = File.join(app, ".env")
      File.write(env_file, "FACET_DATABASE=postgresql://from_env_file.example/db\n")

      had_db = ENV.key?("FACET_DATABASE")
      saved_db = ENV["FACET_DATABASE"]
      had_env_file = ENV.key?("FACET_ENV_FILE")
      saved_env_file = ENV["FACET_ENV_FILE"]
      ENV.delete("FACET_DATABASE")
      ENV.delete("FACET_ENV_FILE")

      env = Facet::Environment.new({"FACET_ENV_FILE" => env_file})
      captured = nil
      original_pg_run = Facet::PostgresMigrate.method(:run)
      Facet::PostgresMigrate.define_singleton_method(:run) do |url, migrations, command: :up, steps: nil, out: $stdout, env: nil|
        captured = {url: url, migrations: migrations, command: command, steps: steps, env: env}
      end

      begin
        Facet::Migrate.run(app, ["status"], env: env)
        assert_nil ENV["FACET_DATABASE"]
        assert_nil ENV["FACET_ENV_FILE"]
      ensure
        Facet::PostgresMigrate.define_singleton_method(:run, original_pg_run)
        had_db ? ENV["FACET_DATABASE"] = saved_db : ENV.delete("FACET_DATABASE")
        had_env_file ? ENV["FACET_ENV_FILE"] = saved_env_file : ENV.delete("FACET_ENV_FILE")
      end

      assert_equal "postgresql://from_env_file.example/db", captured[:url]
      assert_equal "postgresql://from_env_file.example/db", env["FACET_DATABASE"]
      assert_same env, captured[:env]
    end
  end

  def test_run_sqlite_forwards_injected_env_and_clears_facet_env_file
    Dir.mktmpdir do |app|
      FileUtils.mkdir_p(File.join(app, "build"))
      server = File.join(app, "build", "server")
      File.write(server, <<~RUBY)
        #!/usr/bin/env ruby
        require "json"
        puts JSON.generate({"db" => ENV["FACET_DATABASE"], "env_file_set" => ENV.key?("FACET_ENV_FILE")})
      RUBY
      File.chmod(0o755, server)

      env_file = File.join(app, ".env")
      File.write(env_file, "FACET_DATABASE=db/from_env_file.sqlite3\n")

      script = <<~RUBY
        require "migrate"
        env = Facet::Environment.new({"FACET_ENV_FILE" => #{env_file.dump}})
        Facet::Migrate.run(Dir.pwd, ["up"], env: env)
      RUBY

      framework = File.expand_path("../framework", __dir__)
      output, status = Open3.capture2e(
        {"FACET_ENV_FILE" => nil, "FACET_DATABASE" => nil},
        RbConfig.ruby, "-I", framework, "-e", script, chdir: app
      )
      assert status.success?, output
      assert_equal({"db" => "db/from_env_file.sqlite3", "env_file_set" => false}, JSON.parse(output))
    end
  end
end
