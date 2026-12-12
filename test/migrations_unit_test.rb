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
    pg = Facet::Postgres.allocate
    received = nil
    out = StringIO.new
    migrations = [['1', '001_posts', 'CREATE TABLE posts (id INT);', nil]]

    original = Facet::PostgresMigrations.method(:run_command)
    Facet::PostgresMigrations.define_singleton_method(:run_command) do |db, args, entries, out: $stdout|
      received = [db, args, entries, out]
    end
    begin
      Facet::Migrations.run_command(-> { pg }, ['status'], migrations, out: out)
    ensure
      Facet::PostgresMigrations.define_singleton_method(:run_command, original)
    end

    assert_equal [pg, ['status'], migrations, out], received
  end
end
