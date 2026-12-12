require "minitest/autorun"
require "fileutils"
require "stringio"
require "tmpdir"

require_relative "../framework/postgres_migrate"

class PostgresMigrationsUnitTest < Minitest::Test
  class FakeResult
    include Enumerable

    def initialize(rows = [])
      @rows = rows
    end

    def ntuples
      @rows.length
    end

    def each(&block)
      @rows.each(&block)
    end

    def column_values(index)
      @rows.map { |row| row.values[index] }
    end
  end

  class FakeConnection
    attr_reader :applied_versions, :executed_sql, :closed, :transaction_count
    attr_accessor :error_on_do

    def initialize(applied_versions: [])
      @applied_versions = applied_versions.map(&:to_s)
      @executed_sql = []
      @closed = false
      @transaction_count = 0
      @error_on_do = nil
    end

    def transaction
      @transaction_count += 1
      snapshot = @applied_versions.dup
      yield self
    rescue StandardError
      @applied_versions = snapshot
      raise
    end

    def exec(sql)
      @executed_sql << sql
      case sql
      when /\ASELECT version FROM facet_schema_migrations\z/
        FakeResult.new(@applied_versions.map { |v| {"version" => v} })
      when /\ADO /
        err = @error_on_do.respond_to?(:call) ? @error_on_do.call(sql) : @error_on_do
        raise err if err

        FakeResult.new
      else
        FakeResult.new
      end
    end

    def exec_params(sql, params)
      @executed_sql << [sql, params]
      case sql
      when /\ASELECT 1 FROM facet_schema_migrations WHERE version = \$1\z/
        version = params[0].to_s
        rows = @applied_versions.include?(version) ? [{"?column?" => 1}] : []
        FakeResult.new(rows)
      when /\AINSERT INTO facet_schema_migrations \(version\) VALUES \(\$1\)\z/
        version = params[0].to_s
        @applied_versions << version unless @applied_versions.include?(version)
        FakeResult.new
      when /\ADELETE FROM facet_schema_migrations WHERE version = \$1\z/
        @applied_versions.delete(params[0].to_s)
        FakeResult.new
      else
        FakeResult.new
      end
    end

    def escape_literal(value)
      "'#{value.gsub("'", "''")}'"
    end

    def close
      @closed = true
    end
  end

  def setup
    @dir = Dir.mktmpdir("facet-pg-migrations-")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir
  end

  def write_migration(name, up_sql, down_sql = nil)
    version = name.split("_", 2).first.to_i
    up_path = File.join(@dir, "#{name}.up.sql")
    File.write(up_path, up_sql)
    down_path = nil
    if down_sql
      down_path = File.join(@dir, "#{name}.down.sql")
      File.write(down_path, down_sql)
    end
    {version: version, name: name, up_path: up_path, down_path: down_path}
  end

  def with_fake_connection(fake_db)
    original_connect = Facet::PostgresDriver.method(:connect)
    original_parse = Facet::PostgresConfig.method(:parse)
    parsed_urls = []
    connected_configs = []

    Facet::PostgresConfig.define_singleton_method(:parse) do |url|
      parsed_urls << url
      [:parsed, url]
    end
    Facet::PostgresDriver.define_singleton_method(:connect) do |config, env: nil|
      connected_configs << config
      fake_db
    end

    yield parsed_urls, connected_configs
  ensure
    Facet::PostgresDriver.define_singleton_method(:connect, original_connect)
    Facet::PostgresConfig.define_singleton_method(:parse, original_parse)
  end

  def test_up_applies_pending_migrations_with_advisory_lock_and_do_block_and_closes_db
    migrations = [
      write_migration("010_add_slug", "ALTER TABLE posts ADD COLUMN slug TEXT;"),
      write_migration("001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"),
      write_migration("002_create_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;")
    ]
    fake_db = FakeConnection.new(applied_versions: ["1"])

    with_fake_connection(fake_db) do |parsed_urls, connected_configs|
      Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :up)
      assert_equal ["postgres://user@localhost/app_test"], parsed_urls
      assert_equal [[:parsed, "postgres://user@localhost/app_test"]], connected_configs
    end

    assert fake_db.closed
    assert_equal %w[1 2 10], fake_db.applied_versions
    assert_includes fake_db.executed_sql, "SELECT pg_advisory_xact_lock(92165821)"
    assert_includes fake_db.executed_sql, "CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)"

    do_statements = fake_db.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal 2, do_statements.length
    assert_includes do_statements[0], "CREATE TABLE comments (id INT);"
    assert_includes do_statements[1], "ALTER TABLE posts ADD COLUMN slug TEXT;"
  end

  def test_down_one_and_n_steps_capped_at_applied_and_noop_when_empty
    migrations = [
      write_migration("001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"),
      write_migration("002_create_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;"),
      write_migration("010_create_tags", "CREATE TABLE tags (id INT);", "DROP TABLE tags;")
    ]

    fake_db = FakeConnection.new(applied_versions: %w[1 2 10])
    with_fake_connection(fake_db) do
      Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :down, steps: 1)
    end
    assert fake_db.closed
    assert_equal %w[1 2], fake_db.applied_versions
    assert_includes fake_db.executed_sql, "SELECT pg_advisory_xact_lock(92165821)"
    do_statements = fake_db.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal 1, do_statements.length
    assert_includes do_statements[0], "DROP TABLE tags;"

    fake_db2 = FakeConnection.new(applied_versions: %w[1 2])
    with_fake_connection(fake_db2) do
      Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :down, steps: 10)
    end
    assert_equal [], fake_db2.applied_versions
    do_statements2 = fake_db2.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal 2, do_statements2.length
    assert_includes do_statements2[0], "DROP TABLE comments;"
    assert_includes do_statements2[1], "DROP TABLE posts;"

    fake_db3 = FakeConnection.new(applied_versions: [])
    with_fake_connection(fake_db3) do
      Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :down, steps: 1)
    end
    assert fake_db3.closed
    assert_equal [], fake_db3.applied_versions
    assert_empty fake_db3.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
  end

  def test_redo_one_and_n_steps_rolls_back_descending_then_reapplies_ascending
    migrations = [
      write_migration("001_events", "up1;", "down1;"),
      write_migration("002_more", "up2;", "down2;"),
      write_migration("003_pending", "up3;", "down3;")
    ]

    fake_db = FakeConnection.new(applied_versions: %w[1 2])
    with_fake_connection(fake_db) do
      Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :redo, steps: 1)
    end
    assert_equal %w[1 2], fake_db.applied_versions
    do_statements = fake_db.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal 2, do_statements.length
    assert_includes do_statements[0], "down2;"
    assert_includes do_statements[1], "up2;"

    fake_db2 = FakeConnection.new(applied_versions: %w[1 2])
    with_fake_connection(fake_db2) do
      Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :redo, steps: 2)
    end
    assert_equal %w[1 2], fake_db2.applied_versions
    do_statements2 = fake_db2.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal 4, do_statements2.length
    assert_includes do_statements2[0], "down2;"
    assert_includes do_statements2[1], "down1;"
    assert_includes do_statements2[2], "up1;"
    assert_includes do_statements2[3], "up2;"
  end

  def test_status_prints_applied_pending_no_down_and_missing
    migrations = [
      write_migration("001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"),
      write_migration("002_add_slug", "ALTER TABLE posts ADD COLUMN slug TEXT;", nil),
      write_migration("003_create_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;")
    ]
    fake_db = FakeConnection.new(applied_versions: %w[1 99])
    out = StringIO.new

    with_fake_connection(fake_db) do
      Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :status, out: out)
    end

    assert fake_db.closed
    expected = <<~TEXT
      1\t001_create_posts\tapplied
      2\t002_add_slug\tpending (no down)
      3\t003_create_comments\tpending
      99\t(missing)\tapplied
    TEXT
    assert_equal expected, out.string
  end

  def test_down_and_redo_preflight_errors_leave_database_untouched
    migrations = [
      write_migration("001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"),
      write_migration("002_irreversible", "ALTER TABLE posts ADD COLUMN slug TEXT;", nil)
    ]

    [:down, :redo].each do |cmd|
      fake_db = FakeConnection.new(applied_versions: %w[1 2])
      error = assert_raises(RuntimeError) do
        with_fake_connection(fake_db) do
          Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: cmd, steps: 2)
        end
      end
      assert_equal "002_irreversible: has no down migration", error.message
      assert fake_db.closed
      assert_equal %w[1 2], fake_db.applied_versions
      assert_empty fake_db.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
      assert_empty fake_db.executed_sql.select { |entry| entry.is_a?(Array) && entry[0].start_with?("DELETE") }

      fake_db_missing = FakeConnection.new(applied_versions: %w[1 99])
      error_missing = assert_raises(RuntimeError) do
        with_fake_connection(fake_db_missing) do
          Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: cmd, steps: 2)
        end
      end
      assert_equal "Applied migration version 99 is missing from migrations", error_missing.message
      assert fake_db_missing.closed
      assert_equal %w[1 99], fake_db_missing.applied_versions
      assert_empty fake_db_missing.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
      assert_empty fake_db_missing.executed_sql.select { |entry| entry.is_a?(Array) && entry[0].start_with?("DELETE") }
    end
  end

  def test_pg_error_wrapping_on_up_and_down
    migrations = [
      write_migration("001_create_posts", "BAD SQL;", "BAD DOWN SQL;")
    ]

    pg_error = PG::Error.new("syntax error")
    fake_result = Struct.new(:sqlstate) do
      def error_field(field)
        field == PG::PG_DIAG_SQLSTATE ? sqlstate : nil
      end
    end.new("42601")
    pg_error.define_singleton_method(:result) { fake_result }

    fake_db_up = FakeConnection.new(applied_versions: [])
    fake_db_up.error_on_do = pg_error
    err_up = assert_raises(RuntimeError) do
      with_fake_connection(fake_db_up) do
        Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :up)
      end
    end
    assert_equal "001_create_posts: PostgreSQL migration failed (42601)", err_up.message
    assert fake_db_up.closed

    fake_db_down = FakeConnection.new(applied_versions: %w[1])
    fake_db_down.error_on_do = pg_error
    err_down = assert_raises(RuntimeError) do
      with_fake_connection(fake_db_down) do
        Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :down, steps: 1)
      end
    end
    assert_equal "001_create_posts: PostgreSQL migration failed (42601)", err_down.message
    assert fake_db_down.closed
  end

  def test_redo_runs_in_single_transaction_and_rolls_back_atomically_when_up_fails
    migrations = [
      write_migration("001_events", "up1;", "down1;")
    ]
    pg_error = PG::Error.new("boom")
    fake_result = Struct.new(:sqlstate) do
      def error_field(field)
        field == PG::PG_DIAG_SQLSTATE ? sqlstate : nil
      end
    end.new("42000")
    pg_error.define_singleton_method(:result) { fake_result }

    fake_db = FakeConnection.new(applied_versions: %w[1])
    fake_db.error_on_do = ->(sql) { pg_error if sql.include?("up1;") }

    err = assert_raises(RuntimeError) do
      with_fake_connection(fake_db) do
        Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :redo, steps: 1)
      end
    end
    assert_equal "001_events: PostgreSQL migration failed (42000)", err.message
    assert_equal 1, fake_db.transaction_count
    assert_equal %w[1], fake_db.applied_versions
    assert fake_db.closed
  end

  def test_advisory_lock_acquired_and_released_even_when_migration_raises
    migrations = [
      write_migration("001_create_posts", "BAD SQL;", "DROP TABLE posts;")
    ]
    pg_error = PG::Error.new("syntax error")
    fake_result = Struct.new(:sqlstate) do
      def error_field(field)
        field == PG::PG_DIAG_SQLSTATE ? sqlstate : nil
      end
    end.new("42601")
    pg_error.define_singleton_method(:result) { fake_result }

    fake_db = FakeConnection.new(applied_versions: [])
    fake_db.error_on_do = pg_error

    assert_raises(RuntimeError) do
      with_fake_connection(fake_db) do
        Facet::PostgresMigrate.run("postgres://user@localhost/app_test", migrations, command: :up)
      end
    end

    assert_equal "SELECT pg_advisory_lock(92165821)", fake_db.executed_sql.first
    assert_equal "SELECT pg_advisory_unlock(92165821)", fake_db.executed_sql.last
    assert fake_db.closed
  end
end
