require "minitest/autorun"
require "fileutils"
require "sqlite3"
require "stringio"
require "tmpdir"

require_relative "../framework/facet/sqlite_migrations"
require_relative "../framework/build/routes"

class SQLiteMigrationsTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("facet-sqlite-migrations-")
    @db_path = File.join(@dir, "test.sqlite3")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir
  end

  def open_db
    SQLite3::Database.new(@db_path)
  end

  def migrations_fixture
    [
      ["10", "010_add_slug", "ALTER TABLE posts ADD COLUMN slug TEXT;", nil],
      ["1", "001_create_posts", "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT);", "DROP TABLE posts;"],
      ["2", "002_create_comments", "CREATE TABLE comments (id INTEGER PRIMARY KEY, body TEXT);", "DROP TABLE comments;"]
    ]
  end

  def table_names
    db = open_db
    db.execute("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").flatten
  ensure
    db&.close
  end

  def applied_versions
    db = open_db
    db.execute("SELECT version FROM facet_schema_migrations ORDER BY CAST(version AS INTEGER)").flatten
  ensure
    db&.close
  end

  def test_up_and_default_apply_pending_in_numeric_order_and_close_db
    db = open_db
    Facet::SQLiteMigrations.run_command(db, [], migrations_fixture)
    assert db.closed?

    assert_equal %w[comments facet_schema_migrations posts], table_names
    assert_equal %w[1 2 10], applied_versions

    # Re-running with `up` is a no-op for already-applied migrations
    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations_fixture)
    assert_equal %w[1 2 10], applied_versions

    # Legacy run delegates to run_command(..., [], ...)
    Facet::SQLiteMigrations.run(open_db, migrations_fixture)
    assert_equal %w[1 2 10], applied_versions
  end

  def test_down_defaults_to_one_step_and_supports_multiple_steps_capped_at_applied_count
    migrations = [
      ["1", "001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"],
      ["2", "002_create_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;"],
      ["10", "010_create_tags", "CREATE TABLE tags (id INT);", "DROP TABLE tags;"]
    ]

    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations)
    assert_equal %w[1 2 10], applied_versions

    # Default down reverts 1 (version 10)
    Facet::SQLiteMigrations.run_command(open_db, ["down"], migrations)
    assert_equal %w[1 2], applied_versions
    assert_equal %w[comments facet_schema_migrations posts], table_names

    # Down with step count larger than remaining applied count caps at applied count
    Facet::SQLiteMigrations.run_command(open_db, ["down", "10"], migrations)
    assert_equal [], applied_versions
    assert_equal %w[facet_schema_migrations], table_names

    # Down when nothing is applied is a no-op without error
    Facet::SQLiteMigrations.run_command(open_db, ["down"], migrations)
    assert_equal [], applied_versions
  end

  def test_down_on_empty_database_without_schema_table_is_noop
    Facet::SQLiteMigrations.run_command(open_db, ["down"], migrations_fixture)
    assert_equal [], applied_versions
  end

  def test_redo_default_and_n_steps_reapply_only_rolled_back_migrations_in_order
    migrations = [
      ["1", "001_events", "CREATE TABLE IF NOT EXISTS log (step TEXT); INSERT INTO log VALUES ('up1');", "INSERT INTO log VALUES ('down1');"],
      ["2", "002_more", "INSERT INTO log VALUES ('up2');", "INSERT INTO log VALUES ('down2');"],
      ["3", "003_pending", "INSERT INTO log VALUES ('up3');", "INSERT INTO log VALUES ('down3');"]
    ]

    # Apply 1 and 2, leave 3 pending
    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations.first(2))

    # Redo 1
    Facet::SQLiteMigrations.run_command(open_db, ["redo"], migrations)
    db = open_db
    rows = db.execute("SELECT step FROM log ORDER BY rowid").flatten
    db.close
    assert_equal %w[up1 up2 down2 up2], rows
    assert_equal %w[1 2], applied_versions

    # Redo 2: rolls back 2, 1 then re-applies 1, 2 (leaving 3 pending)
    Facet::SQLiteMigrations.run_command(open_db, ["redo", "2"], migrations)
    db = open_db
    rows = db.execute("SELECT step FROM log ORDER BY rowid").flatten
    db.close
    assert_equal %w[up1 up2 down2 up2 down2 down1 up1 up2], rows
    assert_equal %w[1 2], applied_versions
  end

  def test_redo_when_empty_is_noop
    Facet::SQLiteMigrations.run_command(open_db, ["redo"], migrations_fixture)
    assert_equal [], applied_versions
  end

  def test_status_reports_applied_pending_no_down_and_missing
    migrations = [
      ["1", "001_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"],
      ["2", "002_seed", "INSERT INTO posts VALUES (1);", nil],
      ["3", "003_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;"],
      ["4", "004_tags", "CREATE TABLE tags (id INT);", nil]
    ]

    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations.first(2))
    db = open_db
    db.execute("INSERT INTO facet_schema_migrations (version) VALUES ('99')")
    db.execute("INSERT INTO facet_schema_migrations (version) VALUES ('50')")
    db.close

    out = StringIO.new
    Facet::SQLiteMigrations.run_command(open_db, ["status"], migrations, out: out)

    expected = <<~TEXT
      1\t001_posts\tapplied
      2\t002_seed\tapplied (no down)
      3\t003_comments\tpending
      4\t004_tags\tpending (no down)
      50\t(missing)\tapplied
      99\t(missing)\tapplied
    TEXT
    assert_equal expected, out.string
  end

  def test_down_and_redo_preflight_missing_down_sql_leaves_db_untouched
    migrations = [
      ["1", "001_posts", "CREATE TABLE posts (id INT);", nil],
      ["2", "002_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;"]
    ]
    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations)

    # Stepping back 2 hits version 1 (no down_sql); version 2 must NOT be rolled back
    error = assert_raises(RuntimeError) do
      Facet::SQLiteMigrations.run_command(open_db, ["down", "2"], migrations)
    end
    assert_equal "001_posts: has no down migration", error.message
    assert_equal %w[1 2], applied_versions
    assert_includes table_names, "comments"

    error = assert_raises(RuntimeError) do
      Facet::SQLiteMigrations.run_command(open_db, ["redo", "2"], migrations)
    end
    assert_equal "001_posts: has no down migration", error.message
    assert_equal %w[1 2], applied_versions
    assert_includes table_names, "comments"
  end

  def test_down_and_redo_preflight_missing_migration_entry_leaves_db_untouched
    migrations = [
      ["1", "001_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"],
      ["2", "002_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;"]
    ]
    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations)

    # Remove version 1 from migrations list
    remaining = [migrations[1]]
    error = assert_raises(RuntimeError) do
      Facet::SQLiteMigrations.run_command(open_db, ["down", "2"], remaining)
    end
    assert_equal "Applied migration version 1 is missing from migrations", error.message
    assert_equal %w[1 2], applied_versions
    assert_includes table_names, "comments"

    error = assert_raises(RuntimeError) do
      Facet::SQLiteMigrations.run_command(open_db, ["redo", "2"], remaining)
    end
    assert_equal "Applied migration version 1 is missing from migrations", error.message
    assert_equal %w[1 2], applied_versions
    assert_includes table_names, "comments"
  end

  def test_failed_down_sql_rolls_back_atomically_and_keeps_version
    migrations = [
      ["1", "001_posts", "CREATE TABLE posts (id INT, title TEXT);", "ALTER TABLE posts DROP COLUMN title; INSERT INTO missing_table VALUES (1);"]
    ]
    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations)

    error = assert_raises(RuntimeError) do
      Facet::SQLiteMigrations.run_command(open_db, ["down"], migrations)
    end
    assert_includes error.message, "001_posts:"
    assert_equal %w[1], applied_versions

    db = open_db
    columns = db.execute("PRAGMA table_info(posts)").map { |row| row[1] }
    db.close
    assert_equal %w[id title], columns
  end

  def test_down_sql_cannot_commit_inside_migration
    migrations = [
      ["1", "001_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts; COMMIT;"]
    ]
    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations)

    error = assert_raises(RuntimeError) do
      Facet::SQLiteMigrations.run_command(open_db, ["down"], migrations)
    end
    assert_includes error.message, "001_posts:"
    assert_equal %w[1], applied_versions
    assert_includes table_names, "posts"
  end

  def test_invalid_commands_and_missing_database_raise_and_close_db
    error = assert_raises(RuntimeError) do
      Facet::SQLiteMigrations.run_command(nil, ["up"], [])
    end
    assert_equal "SQLite migrations require a database connection", error.message

    %w[0 -1 abc 01].each do |raw|
      db = open_db
      err = assert_raises(RuntimeError) { Facet::SQLiteMigrations.run_command(db, ["down", raw], []) }
      assert_equal "Invalid step count #{raw}; expected a positive integer", err.message
      assert db.closed?
    end

    [["up", "1"], ["status", "1"], ["down", "1", "2"], ["unknown"]].each do |args|
      db = open_db
      err = assert_raises(RuntimeError) { Facet::SQLiteMigrations.run_command(db, args, []) }
      assert_equal "Invalid migrate command; expected: facet migrate [up | down [steps] | redo [steps] | status]", err.message
      assert db.closed?
    end

    called = false
    err = assert_raises(RuntimeError) do
      Facet::SQLiteMigrations.run_command(-> { called = true; open_db }, ["unknown"], [])
    end
    assert_equal "Invalid migrate command; expected: facet migrate [up | down [steps] | redo [steps] | status]", err.message
    refute called, "expected database lambda not to be called for invalid command"
  end

  def test_build_routes_embeds_up_and_down_sql_and_validates_before_opening_db
    app = File.join(@dir, "app_root")
    build = File.join(app, "build")
    FileUtils.mkdir_p(File.join(app, "app"))
    FileUtils.mkdir_p(File.join(app, "migrations"))
    FileUtils.mkdir_p(build)

    File.write(File.join(app, "migrations", "001_create_posts.up.sql"), "CREATE TABLE posts (id INT);")
    File.write(File.join(app, "migrations", "001_create_posts.down.sql"), "DROP TABLE posts;")
    File.write(File.join(app, "migrations", "002_seed.up.sql"), "INSERT INTO posts VALUES (1);")

    BuildRoutes.new(app, build).run
    server_rb = File.read(File.join(build, "server.rb"))

    assert_includes server_rb, "args = ARGV.drop(1)"
    assert_includes server_rb, "Facet::SQLiteMigrations.run_command(-> { Application.migration_database(Facet::BUILD_DIR, args) }, args, ["
    refute_includes server_rb, "parse_command"
    assert_includes server_rb, '["1", "001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"]'
    assert_includes server_rb, '["2", "002_seed", "INSERT INTO posts VALUES (1);", nil]'
  end

  def test_build_routes_with_no_migrations_validates_command_without_opening_db
    app = File.join(@dir, "empty_app")
    build = File.join(app, "build")
    FileUtils.mkdir_p(File.join(app, "app"))
    FileUtils.mkdir_p(build)

    BuildRoutes.new(app, build).run
    server_rb = File.read(File.join(build, "server.rb"))

    assert_includes server_rb, 'require "facet/sqlite_migrations"'
    assert_includes server_rb, "Facet::SQLiteMigrations.parse_command(ARGV.drop(1))"
    refute_includes server_rb, "SQLiteMigrations.run_command"
    refute_includes server_rb, "Application.migration_database(Facet::BUILD_DIR, ARGV.drop(1))"

    assert_equal [:status, nil], Facet::SQLiteMigrations.parse_command(["status"])
    err = assert_raises(RuntimeError) { Facet::SQLiteMigrations.parse_command(["bogus"]) }
    assert_equal "Invalid migrate command; expected: facet migrate [up | down [steps] | redo [steps] | status]", err.message
  end

  def test_down_skips_revert_when_version_removed_before_transaction
    migrations = [
      ["1", "001_events", "CREATE TABLE events (name TEXT); INSERT INTO events VALUES ('up1');", "INSERT INTO events VALUES ('down1');"]
    ]
    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations)

    db = open_db
    concurrent_removed = false
    db.define_singleton_method(:transaction) do |*args, &block|
      unless concurrent_removed
        concurrent_removed = true
        other = SQLite3::Database.new(db.filename)
        begin
          other.execute("DELETE FROM facet_schema_migrations WHERE version = '1'")
        ensure
          other.close
        end
      end
      super(*args, &block)
    end

    Facet::SQLiteMigrations.run_command(db, ["down"], migrations)

    check = open_db
    events = check.execute("SELECT name FROM events").flatten
    check.close
    assert_equal ["up1"], events
    assert_equal [], applied_versions
  end

  def test_redo_rolls_back_atomically_when_up_fails
    migrations = [
      ["1", "001_posts", "CREATE TABLE posts (id INT, title TEXT); INSERT INTO posts VALUES (1, 'hello');", "DROP TABLE posts;"]
    ]
    Facet::SQLiteMigrations.run_command(open_db, ["up"], migrations)

    failing_redo = [
      ["1", "001_posts", "CREATE TABLE posts (id INT); INSERT INTO missing_table VALUES (1);", "DROP TABLE posts;"]
    ]
    error = assert_raises(RuntimeError) do
      Facet::SQLiteMigrations.run_command(open_db, ["redo"], failing_redo)
    end
    assert_includes error.message, "001_posts:"
    assert_equal %w[1], applied_versions

    db = open_db
    rows = db.execute("SELECT id, title FROM posts")
    db.close
    assert_equal [[1, "hello"]], rows
  end
end
