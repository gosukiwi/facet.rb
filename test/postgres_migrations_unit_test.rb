require "minitest/autorun"
require "stringio"

require_relative "../framework/facet/postgres"
require_relative "../framework/facet/migrations"

class PostgresMigrationsUnitTest < Minitest::Test
  class FakePostgresDB < Facet::Postgres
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
      yield
    rescue StandardError
      @applied_versions = snapshot
      raise
    end

    def execute(sql, params = [])
      @executed_sql << (params.empty? ? sql : [sql, params])
      case sql
      when /\ASELECT version FROM facet_schema_migrations\z/
        @applied_versions.map { |v| [v] }
      when /\ASELECT 1 FROM facet_schema_migrations WHERE version = \$1\z/
        version = params[0].to_s
        @applied_versions.include?(version) ? [[1]] : []
      when /\AINSERT INTO facet_schema_migrations \(version\) VALUES \(\$1\)\z/
        version = params[0].to_s
        @applied_versions << version unless @applied_versions.include?(version)
        []
      when /\ADELETE FROM facet_schema_migrations WHERE version = \$1\z/
        @applied_versions.delete(params[0].to_s)
        []
      else
        []
      end
    end

    def execute_batch(sql)
      @executed_sql << sql
      if sql.start_with?("DO ")
        err = @error_on_do.respond_to?(:call) ? @error_on_do.call(sql) : @error_on_do
        raise err if err
      end
      nil
    end

    def close
      @closed = true
    end
  end

  class FakePGResult
    def initialize(rows = [])
      @rows = rows
    end

    def nfields
      @rows.first ? @rows.first.length : 0
    end

    def ntuples
      @rows.length
    end

    def getvalue(row, col)
      @rows[row][col]
    end
  end

  class FakePGConnection
    attr_reader :applied_versions, :executed_sql, :closed, :transaction_status
    attr_accessor :error_on_do

    def initialize(applied_versions: [])
      @applied_versions = applied_versions.map(&:to_s)
      @executed_sql = []
      @closed = false
      @transaction_status = PG::PQTRANS_IDLE
      @tx_snapshot = nil
      @error_on_do = nil
    end

    def exec(sql)
      @executed_sql << sql
      case sql
      when "BEGIN"
        @tx_snapshot = @applied_versions.dup
        @transaction_status = PG::PQTRANS_INTRANS
      when "COMMIT"
        @tx_snapshot = nil
        @transaction_status = PG::PQTRANS_IDLE
      when "ROLLBACK"
        @applied_versions = @tx_snapshot if @tx_snapshot
        @tx_snapshot = nil
        @transaction_status = PG::PQTRANS_IDLE
      else
        if sql.start_with?("DO ")
          err = @error_on_do.respond_to?(:call) ? @error_on_do.call(sql) : @error_on_do
          if err
            @transaction_status = PG::PQTRANS_INERROR if @transaction_status == PG::PQTRANS_INTRANS
            raise err
          end
        end
      end
      FakePGResult.new
    end

    def exec_params(sql, params)
      @executed_sql << [sql, params]
      case sql
      when /\ASELECT version FROM facet_schema_migrations\z/
        FakePGResult.new(@applied_versions.map { |v| [v] })
      when /\ASELECT 1 FROM facet_schema_migrations WHERE version = \$1\z/
        version = params[0].to_s
        FakePGResult.new(@applied_versions.include?(version) ? [["1"]] : [])
      when /\AINSERT INTO facet_schema_migrations \(version\) VALUES \(\$1\)\z/
        version = params[0].to_s
        @applied_versions << version unless @applied_versions.include?(version)
        FakePGResult.new
      when /\ADELETE FROM facet_schema_migrations WHERE version = \$1\z/
        @applied_versions.delete(params[0].to_s)
        FakePGResult.new
      else
        FakePGResult.new
      end
    end

    def close
      @closed = true
    end
  end

  def test_up_applies_pending_migrations_with_advisory_lock_and_do_block_and_closes_db
    migrations = [
      ["10", "010_add_slug", "ALTER TABLE posts ADD COLUMN slug TEXT;", nil],
      ["1", "001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"],
      ["2", "002_create_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;"]
    ]
    fake_db = FakePostgresDB.new(applied_versions: ["1"])

    Facet::Migrations.run_command(fake_db, ["up"], migrations)

    assert fake_db.closed
    assert_equal %w[1 2 10], fake_db.applied_versions
    assert_equal "SELECT pg_advisory_lock(92165821)", fake_db.executed_sql.first
    assert_equal "SELECT pg_advisory_unlock(92165821)", fake_db.executed_sql.last
    assert_includes fake_db.executed_sql, "SELECT pg_advisory_xact_lock(92165821)"
    assert_includes fake_db.executed_sql, "CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)"

    do_statements = fake_db.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal 2, do_statements.length
    assert_includes do_statements[0], "CREATE TABLE comments (id INT);"
    assert_includes do_statements[1], "ALTER TABLE posts ADD COLUMN slug TEXT;"
  end

  def test_down_one_and_n_steps_capped_at_applied_and_noop_when_empty
    migrations = [
      ["1", "001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"],
      ["2", "002_create_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;"],
      ["10", "010_create_tags", "CREATE TABLE tags (id INT);", "DROP TABLE tags;"]
    ]

    fake_db = FakePostgresDB.new(applied_versions: %w[1 2 10])
    Facet::Migrations.run_command(fake_db, ["down"], migrations)
    assert fake_db.closed
    assert_equal %w[1 2], fake_db.applied_versions
    assert_includes fake_db.executed_sql, "SELECT pg_advisory_xact_lock(92165821)"
    do_statements = fake_db.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal 1, do_statements.length
    assert_includes do_statements[0], "DROP TABLE tags;"

    fake_db2 = FakePostgresDB.new(applied_versions: %w[1 2])
    Facet::Migrations.run_command(fake_db2, ["down", "10"], migrations)
    assert_equal [], fake_db2.applied_versions
    do_statements2 = fake_db2.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal 2, do_statements2.length
    assert_includes do_statements2[0], "DROP TABLE comments;"
    assert_includes do_statements2[1], "DROP TABLE posts;"

    fake_db3 = FakePostgresDB.new(applied_versions: [])
    Facet::Migrations.run_command(fake_db3, ["down"], migrations)
    assert fake_db3.closed
    assert_equal [], fake_db3.applied_versions
    assert_empty fake_db3.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
  end

  def test_redo_one_and_n_steps_rolls_back_descending_then_reapplies_ascending
    migrations = [
      ["1", "001_events", "up1;", "down1;"],
      ["2", "002_more", "up2;", "down2;"],
      ["3", "003_pending", "up3;", "down3;"]
    ]

    fake_db = FakePostgresDB.new(applied_versions: %w[1 2])
    Facet::Migrations.run_command(fake_db, ["redo"], migrations)
    assert_equal %w[1 2], fake_db.applied_versions
    do_statements = fake_db.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal 2, do_statements.length
    assert_includes do_statements[0], "down2;"
    assert_includes do_statements[1], "up2;"

    fake_db2 = FakePostgresDB.new(applied_versions: %w[1 2])
    Facet::Migrations.run_command(fake_db2, ["redo", "2"], migrations)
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
      ["1", "001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"],
      ["2", "002_add_slug", "ALTER TABLE posts ADD COLUMN slug TEXT;", nil],
      ["3", "003_create_comments", "CREATE TABLE comments (id INT);", "DROP TABLE comments;"]
    ]
    fake_db = FakePostgresDB.new(applied_versions: %w[1 99])
    out = StringIO.new

    Facet::Migrations.run_command(fake_db, ["status"], migrations, out: out)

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
      ["1", "001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"],
      ["2", "002_irreversible", "ALTER TABLE posts ADD COLUMN slug TEXT;", nil]
    ]

    %w[down redo].each do |cmd|
      fake_db = FakePostgresDB.new(applied_versions: %w[1 2])
      error = assert_raises(RuntimeError) do
        Facet::Migrations.run_command(fake_db, [cmd, "2"], migrations)
      end
      assert_equal "002_irreversible: has no down migration", error.message
      assert fake_db.closed
      assert_equal %w[1 2], fake_db.applied_versions
      assert_empty fake_db.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
      assert_empty fake_db.executed_sql.select { |entry| entry.is_a?(Array) && entry[0].start_with?("DELETE") }

      fake_db_missing = FakePostgresDB.new(applied_versions: %w[1 99])
      error_missing = assert_raises(RuntimeError) do
        Facet::Migrations.run_command(fake_db_missing, [cmd, "2"], migrations)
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
      ["1", "001_create_posts", "BAD SQL;", "BAD DOWN SQL;"]
    ]

    pg_error = PG::Error.new("syntax error")
    fake_result = Struct.new(:sqlstate) do
      def error_field(field)
        field == PG::PG_DIAG_SQLSTATE ? sqlstate : nil
      end
    end.new("42601")
    pg_error.define_singleton_method(:result) { fake_result }

    fake_db_up = FakePostgresDB.new(applied_versions: [])
    fake_db_up.error_on_do = pg_error
    err_up = assert_raises(RuntimeError) do
      Facet::Migrations.run_command(fake_db_up, ["up"], migrations)
    end
    assert_equal "001_create_posts: PostgreSQL migration failed (42601)", err_up.message
    assert fake_db_up.closed

    fake_db_down = FakePostgresDB.new(applied_versions: %w[1])
    fake_db_down.error_on_do = pg_error
    err_down = assert_raises(RuntimeError) do
      Facet::Migrations.run_command(fake_db_down, ["down"], migrations)
    end
    assert_equal "001_create_posts: PostgreSQL migration failed (42601)", err_down.message
    assert fake_db_down.closed
  end

  def test_redo_runs_in_single_transaction_and_rolls_back_atomically_when_up_fails
    migrations = [
      ["1", "001_events", "up1;", "down1;"]
    ]
    pg_error = PG::Error.new("boom")
    fake_result = Struct.new(:sqlstate) do
      def error_field(field)
        field == PG::PG_DIAG_SQLSTATE ? sqlstate : nil
      end
    end.new("42000")
    pg_error.define_singleton_method(:result) { fake_result }

    fake_db = FakePostgresDB.new(applied_versions: %w[1])
    fake_db.error_on_do = ->(sql) { pg_error if sql.include?("up1;") }

    err = assert_raises(RuntimeError) do
      Facet::Migrations.run_command(fake_db, ["redo"], migrations)
    end
    assert_equal "001_events: PostgreSQL migration failed (42000)", err.message
    assert_equal 1, fake_db.transaction_count
    assert_equal %w[1], fake_db.applied_versions
    assert fake_db.closed
  end

  def test_advisory_lock_acquired_and_released_even_when_migration_raises
    migrations = [
      ["1", "001_create_posts", "BAD SQL;", "DROP TABLE posts;"]
    ]
    pg_error = PG::Error.new("syntax error")
    fake_result = Struct.new(:sqlstate) do
      def error_field(field)
        field == PG::PG_DIAG_SQLSTATE ? sqlstate : nil
      end
    end.new("42601")
    pg_error.define_singleton_method(:result) { fake_result }

    fake_db = FakePostgresDB.new(applied_versions: [])
    fake_db.error_on_do = pg_error

    assert_raises(RuntimeError) do
      Facet::Migrations.run_command(fake_db, ["up"], migrations)
    end

    assert_equal "SELECT pg_advisory_lock(92165821)", fake_db.executed_sql.first
    assert_equal "SELECT pg_advisory_unlock(92165821)", fake_db.executed_sql.last
    assert fake_db.closed
  end

  def test_do_block_dollar_quotes_single_quotes_and_backslashes_and_avoids_tag_collisions
    migrations = [
      ["1", "001_seed", "INSERT INTO posts (title) VALUES ('it''s \\ok\\n');", nil],
      ["2", "002_collision", "SELECT '$facet_migration$';", nil]
    ]
    fake_db = FakePostgresDB.new(applied_versions: [])

    Facet::Migrations.run_command(fake_db, [], migrations)

    do_statements = fake_db.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal [
      "DO $facet_migration$BEGIN\nINSERT INTO posts (title) VALUES ('it''s \\ok\\n');\nEND$facet_migration$",
      "DO $facet_migration_1$BEGIN\nSELECT '$facet_migration$';\nEND$facet_migration_1$"
    ], do_statements
  end

  def test_run_command_resolves_callable_db_and_rejects_nil_db
    fake_db = FakePostgresDB.new
    Facet::Migrations.run_command(-> { fake_db }, [], [])
    assert fake_db.closed

    err = assert_raises(RuntimeError) do
      Facet::Migrations.run_command(nil, [], [])
    end
    assert_equal "SQL migrations require a database connection", err.message
  end

  def test_parse_command_delegates_to_migration_runner
    assert_equal [:down, 3], Facet::Migrations.parse_command(%w[down 3])
    assert_raises(RuntimeError) { Facet::Migrations.parse_command(["bogus"]) }
  end

  def test_runs_against_facet_postgres_instance
    migrations = [
      ["1", "001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"],
      ["2", "002_create_tags", "CREATE TABLE tags (id INT);", "DROP TABLE tags;"]
    ]

    pg_conn = FakePGConnection.new(applied_versions: [])
    Facet::Migrations.run_command(Facet::Postgres.new(pg_conn), ["up"], migrations)
    assert pg_conn.closed
    assert_equal %w[1 2], pg_conn.applied_versions
    assert_equal "SELECT pg_advisory_lock(92165821)", pg_conn.executed_sql.first
    assert_equal "SELECT pg_advisory_unlock(92165821)", pg_conn.executed_sql.last
    assert_includes pg_conn.executed_sql, "DO $facet_migration$BEGIN\nCREATE TABLE posts (id INT);\nEND$facet_migration$"
    assert_includes pg_conn.executed_sql, "DO $facet_migration$BEGIN\nCREATE TABLE tags (id INT);\nEND$facet_migration$"

    status_conn = FakePGConnection.new(applied_versions: %w[1])
    out = StringIO.new
    Facet::Migrations.run_command(Facet::Postgres.new(status_conn), ["status"], migrations, out: out)
    assert status_conn.closed
    assert_equal "1\t001_create_posts\tapplied\n2\t002_create_tags\tpending\n", out.string

    redo_conn = FakePGConnection.new(applied_versions: %w[1 2])
    Facet::Migrations.run_command(Facet::Postgres.new(redo_conn), ["redo"], migrations)
    assert redo_conn.closed
    assert_equal %w[1 2], redo_conn.applied_versions
    redo_dos = redo_conn.executed_sql.select { |entry| entry.is_a?(String) && entry.start_with?("DO ") }
    assert_equal [
      "DO $facet_migration$BEGIN\nDROP TABLE tags;\nEND$facet_migration$",
      "DO $facet_migration$BEGIN\nCREATE TABLE tags (id INT);\nEND$facet_migration$"
    ], redo_dos

    down_conn = FakePGConnection.new(applied_versions: %w[1 2])
    Facet::Migrations.run_command(Facet::Postgres.new(down_conn), ["down"], migrations)
    assert down_conn.closed
    assert_equal %w[1], down_conn.applied_versions
    assert_includes down_conn.executed_sql, "DO $facet_migration$BEGIN\nDROP TABLE tags;\nEND$facet_migration$"
  end

  def test_facet_postgres_wraps_pg_error_and_rolls_back_transaction
    migrations = [
      ["1", "001_create_posts", "CREATE TABLE posts (id INT);", "DROP TABLE posts;"]
    ]
    pg_error = PG::Error.new("division by zero")
    fake_result = Struct.new(:sqlstate) do
      def error_field(field)
        field == PG::PG_DIAG_SQLSTATE ? sqlstate : nil
      end
    end.new("22012")
    pg_error.define_singleton_method(:result) { fake_result }

    pg_conn = FakePGConnection.new(applied_versions: %w[1])
    pg_conn.error_on_do = ->(sql) { pg_error if sql.include?("CREATE TABLE posts") }

    err = assert_raises(RuntimeError) do
      Facet::Migrations.run_command(Facet::Postgres.new(pg_conn), ["redo"], migrations)
    end

    assert_equal "001_create_posts: PostgreSQL migration failed (22012)", err.message
    assert_equal %w[1], pg_conn.applied_versions
    assert_equal PG::PQTRANS_IDLE, pg_conn.transaction_status
    assert_includes pg_conn.executed_sql, "ROLLBACK"
    assert_equal "SELECT pg_advisory_unlock(92165821)", pg_conn.executed_sql.last
    assert pg_conn.closed
  end
end
