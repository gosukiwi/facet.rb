# frozen_string_literal: true

require 'minitest/autorun'
require 'sqlite3'
require 'stringio'
require 'tmpdir'
require_relative '../framework/facet/migrations'
require_relative '../framework/facet/postgres'

class MigrationsUnitTest < Minitest::Test
  def test_parse_command_delegates_to_migration_runner
    assert_equal [:up, nil], Facet::Migrations.parse_command([])
    assert_equal [:status, nil], Facet::Migrations.parse_command(['status'])
    assert_equal [:down, 2], Facet::Migrations.parse_command(%w[down 2])

    error = assert_raises(RuntimeError) { Facet::Migrations.parse_command(['unknown']) }
    runner_error = assert_raises(RuntimeError) { Facet::MigrationRunner.parse_command(['unknown']) }
    assert_equal runner_error.message, error.message
  end

  def test_run_command_validates_command_before_invoking_database_factory
    called = false
    error = assert_raises(RuntimeError) do
      Facet::Migrations.run_command(-> { called = true }, ['bogus'], [])
    end
    assert_equal 'Invalid migrate command; expected: facet migrate [up | down [steps] | redo [steps] | status]',
                 error.message
    refute called
  end

  def test_run_command_dispatches_sqlite_to_sqlite_migrations
    Dir.mktmpdir('facet-migrations-unit-') do |dir|
      db_path = File.join(dir, 'app.sqlite3')
      migrations = [['1', '001_posts', 'CREATE TABLE posts (id INT);', 'DROP TABLE posts;']]
      out = StringIO.new

      Facet::Migrations.run_command(-> { SQLite3::Database.new(db_path) }, ['up'], migrations, out: out)
      Facet::Migrations.run_command(-> { SQLite3::Database.new(db_path) }, ['status'], migrations, out: out)

      assert_equal "1\t001_posts\tapplied\n", out.string
    end
  end

  def test_run_command_dispatches_postgres_to_postgres_migrations
    pg_conn = Struct.new(:closed, :transaction_status).new(false, PG::PQTRANS_IDLE)
    pg_conn.define_singleton_method(:exec) do |sql|
      self.transaction_status = PG::PQTRANS_INTRANS if sql == 'BEGIN'
      self.transaction_status = PG::PQTRANS_IDLE if %w[COMMIT ROLLBACK].include?(sql)
      nil
    end
    pg_conn.define_singleton_method(:exec_params) do |sql, _params|
      rows = sql.include?('SELECT version') ? [['1']] : []
      Struct.new(:rows) do
        def nfields = rows.first ? rows.first.length : 0
        def ntuples = rows.length
        def getvalue(row, col) = rows[row][col]
      end.new(rows)
    end
    pg_conn.define_singleton_method(:close) { self.closed = true }

    out = StringIO.new
    migrations = [['1', '001_posts', 'CREATE TABLE posts (id INT);', nil]]

    Facet::Migrations.run_command(-> { Facet::Postgres.new(pg_conn) }, ['status'], migrations, out: out)

    assert pg_conn.closed
    assert_equal "1\t001_posts\tapplied (no down)\n", out.string
  end

  def test_run_command_rejects_nil_connection
    [nil, -> { nil }].each do |db|
      error = assert_raises(RuntimeError) do
        Facet::Migrations.run_command(db, ['up'], [])
      end
      assert_equal 'SQL migrations require a database connection', error.message
    end
  end

  def test_run_command_rejects_unsupported_connection_and_closes_it
    closed = false
    unsupported = Object.new
    unsupported.define_singleton_method(:close) { closed = true }

    error = assert_raises(RuntimeError) do
      Facet::Migrations.run_command(unsupported, ['up'], [])
    end

    assert_equal 'Unsupported migration database connection', error.message
    assert closed
  end

  def test_run_command_closes_non_callable_connection_when_parse_command_raises
    Dir.mktmpdir('facet-migrations-close-') do |dir|
      db = SQLite3::Database.new(File.join(dir, 'app.sqlite3'))
      error = assert_raises(RuntimeError) do
        Facet::Migrations.run_command(db, ['unknown'], [])
      end
      assert_equal 'Invalid migrate command; expected: facet migrate [up | down [steps] | redo [steps] | status]',
                   error.message
      assert db.closed?
    end
  end
end
