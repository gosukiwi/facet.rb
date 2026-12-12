require "minitest/autorun"
require "fileutils"
require "net/http"
require "open3"
require "sqlite3"
require "timeout"
require "tmpdir"

class MigrationsTest < Minitest::Test
  COMMAND = File.expand_path("../bin/facet", __dir__)
  RUNTIME = File.expand_path("../framework", __dir__)

  def setup
    skip "Set SPINEL_DIR to test native migrations" unless ENV["SPINEL_DIR"]

    @app = Dir.mktmpdir("facet-migrations-")
    File.write(File.join(@app, "spin.toml"), <<~TOML)
      [package]
      name = "migration-fixture"

      [dependencies]
      facet = { path = #{RUNTIME.dump} }
    TOML
    File.write(File.join(@app, "application.rb"), <<~RUBY)
      require "sqlite3"

      DATABASE = ->(build, _args) {
        db = SQLite3::Database.new(ENV.fetch("FACET_DATABASE", File.join(build, "app.sqlite3")))
        db.execute("PRAGMA foreign_keys = ON")
        db
      }
      Application = Facet::Application.new(database: DATABASE,
        operations: ->(_services) { raise "Migrations must run before creating operations" })
    RUBY
    @migrations = File.join(@app, "migrations")
    Dir.mkdir(@migrations)
    @database = File.join(@app, "custom database.sqlite3")
  end

  def teardown
    FileUtils.remove_entry(@app) if @app
  end

  def test_migrations_run_in_numeric_order_and_only_once
    write_migration("10_seed", "INSERT INTO posts VALUES ('first');")
    write_migration("2_create_posts", "CREATE TABLE posts (title TEXT);")

    build
    migrate
    SQLite3::Database.new(@database) do |db|
      assert_equal [["first"]], db.execute("SELECT title FROM posts")
      db.execute("INSERT INTO posts VALUES ('saved post')")
    end

    migrate
    SQLite3::Database.new(@database) do |db|
      assert_equal [["first"], ["saved post"]], db.execute("SELECT title FROM posts ORDER BY rowid")
    end
  end

  def test_failed_migration_rolls_back_its_changes_and_can_be_retried
    write_migration("1_create_posts", "CREATE TABLE posts (title TEXT);")
    write_migration("2_publish", <<~SQL)
      ALTER TABLE posts ADD COLUMN published BOOLEAN;
      INSERT INTO posts VALUES ('partial', 1);
      INSERT INTO missing_table VALUES (42);
    SQL
    build
    _output, error, status = run_migrations
    refute status.success?
    assert_includes error, "2_publish"
    SQLite3::Database.new(@database) do |db|
      assert_equal [["1"]], db.execute("SELECT version FROM facet_schema_migrations")
      assert_equal ["title"], db.execute("PRAGMA table_info(posts)").map { |row| row[1] }
      assert_empty db.execute("SELECT * FROM posts")
    end

    write_migration("2_publish", "ALTER TABLE posts ADD COLUMN published BOOLEAN;")
    build
    migrate
    SQLite3::Database.new(@database) do |db|
      assert_equal [["1"], ["2"]], db.execute("SELECT version FROM facet_schema_migrations ORDER BY version")
      assert_equal ["title", "published"], db.execute("PRAGMA table_info(posts)").map { |row| row[1] }
    end
  end

  def test_migration_cannot_commit_before_history_is_written
    write_migration("1_create_posts", <<~SQL)
      CREATE TABLE posts (title TEXT);
      COMMIT;
    SQL
    build
    _output, error, status = run_migrations
    refute status.success?
    assert_includes error, "1_create_posts"
    SQLite3::Database.new(@database) do |db|
      assert_empty db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")
    end
  end

  def test_migration_cannot_open_a_savepoint
    write_migration("1_create_posts", <<~SQL)
      CREATE TABLE posts (title TEXT);
      SAVEPOINT nested;
      RELEASE nested;
    SQL
    build
    _output, error, status = run_migrations
    refute status.success?
    assert_includes error, "1_create_posts"
    SQLite3::Database.new(@database) do |db|
      assert_empty db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")
    end
  end

  def test_migration_cannot_create_an_attached_database
    attached = File.join(@app, "attached.sqlite3")
    write_migration("1_attach", "ATTACH DATABASE 'attached.sqlite3' AS attached;")
    build
    _output, error, status = run_migrations
    refute status.success?
    assert_includes error, "1_attach"
    refute File.exist?(attached)
  end

  def test_competing_commands_apply_each_migration_once
    write_migration("1_create_posts", <<~SQL)
      CREATE TABLE posts (title TEXT);
      INSERT INTO posts VALUES ('first');
    SQL

    build
    commands = 2.times.map do
      Open3.popen2e({"FACET_DATABASE" => @database}, COMMAND, "migrate", chdir: @app)
    end
    commands.each do |input, output, child|
      input.close
      message = output.read
      output.close
      assert child.value.success?, message
    end

    SQLite3::Database.new(@database) do |db|
      assert_equal [["first"]], db.execute("SELECT title FROM posts")
      assert_equal [["1"]], db.execute("SELECT version FROM facet_schema_migrations")
    end
  end

  def test_default_database_is_separate_from_earlier_posts_prototype
    app = File.join(@app, "posts [test]")
    Dir.mkdir(app)
    FileUtils.cp(%w[application.rb spin.toml].map { |file| File.join(@app, file) }, app)
    FileUtils.mv(@migrations, app)
    output = File.join(app, "build")
    FileUtils.mkdir_p(output)
    legacy_path = File.join(output, "prototype-posts.sqlite3")
    SQLite3::Database.new(legacy_path) { |db| db.execute("CREATE TABLE legacy (title TEXT)") }
    File.write(File.join(app, "migrations", "1_create_posts.up.sql"), "CREATE TABLE posts (title TEXT);")

    build(app)
    _output, error, status = Open3.capture3({"FACET_DATABASE" => nil}, COMMAND, "migrate", chdir: app)
    assert status.success?, error
    SQLite3::Database.new(File.join(output, "app.sqlite3")) do |db|
      assert_equal "posts", db.get_first_value("SELECT name FROM sqlite_master WHERE name = 'posts'")
    end
    SQLite3::Database.new(legacy_path) do |db|
      assert_equal [["legacy"]], db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")
    end
  end

  def test_default_database_migration_selection
    File.write(File.join(@app, "application.rb"), <<~RUBY)
      Application = Facet::Application.new(operations: ->(_services) { raise "unexpected operations" })
    RUBY
    write_migration("1_create_posts", "CREATE TABLE posts (title TEXT);")
    build
    pg_env = {"FACET_DATABASE" => "postgresql://invalid.invalid/test", "FACET_ENV_FILE" => nil}
    output, status = Open3.capture2e(pg_env, File.join(@app, "build/server"), "migrate", "ignored.sqlite3", chdir: @app)
    refute status.success?
    assert_includes output, "PostgreSQL migrations require facet migrate from the source app"
    env = {"FACET_DATABASE" => "selected.sqlite3", "FACET_ENV_FILE" => nil}
    output, status = Open3.capture2e(env, File.join(@app, "build/server"), "migrate", "ignored.sqlite3", chdir: @app)
    assert status.success?, output
    refute File.exist?(File.join(@app, "ignored.sqlite3"))
    assert File.exist?(File.join(@app, "selected.sqlite3"))
    output, status = Open3.capture2e(env.merge("FACET_DATABASE" => nil), COMMAND, "migrate", "fallback.sqlite3", chdir: @app)
    assert status.success?, output
    assert File.exist?(File.join(@app, "fallback.sqlite3"))
  end

  def test_environment_database_overrides_explicit_argument_in_external_app
    write_migration("1_create_posts", "CREATE TABLE posts (title TEXT);")
    build
    File.write(File.join(@app, ".env"), "FACET_DATABASE=file.sqlite3\n")
    env = {"FACET_DATABASE" => "configured.sqlite3", "FACET_ENV_FILE" => ".env"}
    _output, error, status = Open3.capture3(env, COMMAND, "migrate", "explicit database.sqlite3", chdir: @app)
    assert status.success?, error
    assert File.exist?(File.join(@app, "configured.sqlite3"))
    refute File.exist?(File.join(@app, "explicit database.sqlite3"))
    _output, error, status = Open3.capture3(env, COMMAND, "migrate", chdir: @app)
    assert status.success?, error
    refute File.exist?(File.join(@app, "file.sqlite3"))
    _output, error, status = Open3.capture3(env.merge("FACET_DATABASE" => nil), COMMAND, "migrate", chdir: @app)
    assert status.success?, error
    File.write(File.join(@app, ".env"), "FACET_DATABASE=direct.sqlite3\n")
    _output, error, status = Open3.capture3(env.merge("FACET_DATABASE" => nil), File.join(@app, "build/server"), "migrate", chdir: @app)
    assert status.success?, error
    ["configured.sqlite3", "file.sqlite3", "direct.sqlite3"].each do |path|
      SQLite3::Database.new(File.join(@app, path), readonly: true) do |db|
        assert_equal "posts", db.get_first_value("SELECT name FROM sqlite_master WHERE name = 'posts'")
      end
    end
    ["\v", "\r"].each do |whitespace|
      File.binwrite(File.join(@app, ".env"), "FACET_DATABASE=invalid.sqlite3\nBAD=secret#{whitespace}value\n")
      output, status = Open3.capture2e(env.merge("FACET_DATABASE" => nil), File.join(@app, "build/server"), "migrate", chdir: @app)
      refute status.success?
      assert_includes output, ".env:2"
      refute_includes output, "secret"
      refute File.exist?(File.join(@app, "invalid.sqlite3"))
    end
  end

  def test_release_migrates_from_another_directory_using_only_its_own_sql
    write_migration("1_create_posts", "CREATE TABLE posts (title TEXT);")
    build
    Dir.mktmpdir("deployed release ") do |release|
      FileUtils.mv(File.join(@app, "build/server"), release)
      write_migration("1_create_posts", "CREATE TABLE replacement (title TEXT);")
      write_migration("2_seed", "INSERT INTO posts VALUES ('new release');")
      env = {"FACET_ENV" => "production", "FACET_WORKER" => "1", "FACET_DATABASE" => @database}
      output, status = Open3.capture2e(env, File.join(release, "server"), "migrate", chdir: Dir.tmpdir)
      assert status.success?, output
      SQLite3::Database.new(@database) do |db|
        assert_empty db.execute("SELECT title FROM posts")
        assert_equal [["1"]], db.execute("SELECT version FROM facet_schema_migrations")
      end
    end
  end

  def test_relocated_release_serves_from_its_migrated_default_database
    application = File.join(@app, "application.rb")
    source = File.read(application).sub('->(_services) { raise "Migrations must run before creating operations" }',
      '->(services) { services.database }')
    File.write(application, source)
    Dir.mkdir(File.join(@app, "app"))
    File.write(File.join(@app, "app", "route.rb"), <<~RUBY)
      module Index
        def self.get(request)
          Response.text(request.operations.execute("SELECT title FROM posts").first.first)
        end
      end
    RUBY
    write_migration("1_create_posts", <<~SQL)
      CREATE TABLE posts (title TEXT);
      INSERT INTO posts VALUES ('From the release database');
    SQL
    build

    release = File.join(@app, "deployed release")
    Dir.mkdir(release)
    FileUtils.mv(File.join(@app, "build", "server"), release)
    executable = File.join(release, "server")
    env = {"FACET_ENV" => nil, "FACET_DATABASE" => nil}
    output, status = Open3.capture2e(env, executable, "migrate", chdir: Dir.tmpdir)
    assert status.success?, output

    Open3.popen2e(env, executable, "0", chdir: Dir.tmpdir) do |input, log, server|
      input.close
      begin
        Timeout.timeout(5) do
          address = log.gets
          assert_match(%r{\AFacet\.rb at http://127\.0\.0\.1:(\d+)}, address)
          port = address.split(":").last.to_i
          response = Net::HTTP.new("127.0.0.1", port, nil).get("/")
          assert_equal "200", response.code
          assert_equal "From the release database", response.body
        end
      ensure
        Process.kill("TERM", server.pid) if server.alive?
      end
    end
  end

  def test_application_with_only_operations_can_build_with_postgresql_migrations
    File.write(File.join(@app, "application.rb"), <<~RUBY)
      Application = Facet::Application.new(operations: ->(_services) { "PostgreSQL operations" })
    RUBY
    write_migration("1_create_posts", "CREATE TABLE posts (id BIGSERIAL PRIMARY KEY);")

    build
    executable = File.join(@app, "build", "server")
    output, status = Open3.capture2e(executable, "migrate", chdir: @app)
    refute status.success?, output
    assert_includes output, "SQLite migrations require a database connection"
  end

  def test_build_rejects_invalid_names_and_duplicate_numeric_versions
    File.write(File.join(@migrations, "bad.sql"), "SELECT 1;")
    output, status = Open3.capture2e(COMMAND, "build", chdir: @app)
    refute status.success?, output
    assert_includes output, "Invalid migration filename bad.sql"
    File.unlink(File.join(@migrations, "bad.sql"))
    write_migration("1_a", "SELECT 1;")
    write_migration("001_b", "SELECT 2;")
    output, status = Open3.capture2e(COMMAND, "build", chdir: @app)
    refute status.success?, output
    assert_includes output, "Duplicate migration version 1"
    refute File.exist?(File.join(@app, "build", "server"))
  end

  def test_migrate_down_and_down_n
    write_migration("1_create_posts", "CREATE TABLE posts (title TEXT);", "DROP TABLE posts;")
    write_migration("2_create_tags", "CREATE TABLE tags (name TEXT);", "DROP TABLE tags;")
    write_migration("3_create_comments", "CREATE TABLE comments (body TEXT);", "DROP TABLE comments;")

    build
    migrate
    SQLite3::Database.new(@database) do |db|
      assert_equal [["1"], ["2"], ["3"]], db.execute("SELECT version FROM facet_schema_migrations ORDER BY CAST(version AS INTEGER)")
      assert_equal %w[comments facet_schema_migrations posts tags], db.execute("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").flatten
    end

    migrate("down")
    SQLite3::Database.new(@database) do |db|
      assert_equal [["1"], ["2"]], db.execute("SELECT version FROM facet_schema_migrations ORDER BY CAST(version AS INTEGER)")
      assert_equal %w[facet_schema_migrations posts tags], db.execute("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").flatten
    end

    migrate("down", "2")
    SQLite3::Database.new(@database) do |db|
      assert_empty db.execute("SELECT version FROM facet_schema_migrations")
      assert_equal %w[facet_schema_migrations], db.execute("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").flatten
    end
  end

  def test_migrate_redo
    write_migration("1_create_posts", "CREATE TABLE posts (title TEXT); INSERT INTO posts VALUES ('seed');", "DROP TABLE posts;")
    write_migration("2_create_tags", "CREATE TABLE tags (name TEXT);", "DROP TABLE tags;")

    build
    migrate
    SQLite3::Database.new(@database) do |db|
      db.execute("INSERT INTO tags VALUES ('temporary')")
    end

    migrate("redo")
    SQLite3::Database.new(@database) do |db|
      assert_equal [["1"], ["2"]], db.execute("SELECT version FROM facet_schema_migrations ORDER BY CAST(version AS INTEGER)")
      assert_equal [["seed"]], db.execute("SELECT title FROM posts")
      assert_empty db.execute("SELECT name FROM tags")
    end
  end

  def test_migrate_status
    write_migration("1_create_posts", "CREATE TABLE posts (title TEXT);", "DROP TABLE posts;")
    write_migration("2_create_tags", "CREATE TABLE tags (name TEXT);")

    build
    pending = migrate("status")
    assert_includes pending, "1\t1_create_posts\tpending\n"
    assert_includes pending, "2\t2_create_tags\tpending (no down)\n"

    migrate
    applied = migrate("status")
    assert_includes applied, "1\t1_create_posts\tapplied\n"
    assert_includes applied, "2\t2_create_tags\tapplied (no down)\n"
  end

  def test_migrate_down_aborts_when_down_migration_is_missing
    write_migration("1_create_posts", "CREATE TABLE posts (title TEXT);", "DROP TABLE posts;")
    write_migration("2_create_tags", "CREATE TABLE tags (name TEXT);")

    build
    migrate

    _output, error, status = run_migrations("down")
    refute status.success?
    assert_includes error, "2_create_tags: has no down migration"

    _output, error, status = run_migrations("down", "2")
    refute status.success?
    assert_includes error, "2_create_tags: has no down migration"

    SQLite3::Database.new(@database) do |db|
      assert_equal [["1"], ["2"]], db.execute("SELECT version FROM facet_schema_migrations ORDER BY CAST(version AS INTEGER)")
      assert_equal %w[facet_schema_migrations posts tags], db.execute("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").flatten
    end
  end

  private

  def build(app = @app)
    output, status = Open3.capture2e(COMMAND, "build", chdir: app)
    assert status.success?, output
  end

  def write_migration(name, up_sql, down_sql = nil)
    File.write(File.join(@migrations, "#{name}.up.sql"), up_sql)
    File.write(File.join(@migrations, "#{name}.down.sql"), down_sql) if down_sql
  end

  def migrate(*args)
    output, error, status = run_migrations(*args)
    assert status.success?, error
    output
  end

  def run_migrations(*args)
    Open3.capture3({"FACET_DATABASE" => @database}, COMMAND, "migrate", *args, chdir: @app)
  end
end
