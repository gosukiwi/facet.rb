# frozen_string_literal: true

require_relative 'migration_runner'

module Facet
  # Applies embedded migrations and records their versions in SQLite.
  module SQLiteMigrations
    STEP_PATTERN = MigrationRunner::STEP_PATTERN
    SCHEMA_MIGRATIONS_SQL = 'CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)'

    # Adapts a SQLite connection to the MigrationRunner engine interface.
    class Engine
      def initialize(db)
        @db = db
        @batch_tx = false
      end

      def applied_versions
        @db.execute(SCHEMA_MIGRATIONS_SQL)
        @db.execute('SELECT version FROM facet_schema_migrations').map do |row|
          (row.is_a?(Hash) ? row['version'] : row[0]).to_s
        end
      end

      def in_batch_transaction
        SQLiteMigrations.with_transaction(@db) do
          @batch_tx = true
          yield
        ensure
          @batch_tx = false
        end
      end

      def apply_entry(entry)
        SQLiteMigrations.apply(@db, entry[:version], entry[:up], in_transaction: @batch_tx)
      rescue StandardError => e
        raise "#{entry[:name]}: #{e.message}"
      end

      def revert_entry(entry)
        SQLiteMigrations.revert(@db, entry[:version], entry[:down], in_transaction: @batch_tx)
      rescue StandardError => e
        raise "#{entry[:name]}: #{e.message}"
      end
    end
    private_constant :Engine

    def self.run(db, migrations)
      run_command(db, [], migrations)
    end

    def self.run_command(db, args, migrations, out: $stdout)
      command, steps = parse_command(args)
      db = db.call if db.respond_to?(:call)
      raise 'SQLite migrations require a database connection' unless db

      db.busy_timeout = 5000
      entries = migrations.map do |version, name, up_sql, down_sql|
        { version: version.to_s, name: name, up: up_sql, down: down_sql }
      end
      MigrationRunner.run(entries, command: command, steps: steps, out: out, engine: Engine.new(db))
    ensure
      db.close if db.respond_to?(:close)
    end

    def self.parse_command(args)
      MigrationRunner.parse_command(args)
    end

    def self.with_transaction(db, in_transaction: false)
      return yield if in_transaction

      db.transaction(:immediate)
      yield
      db.commit
    ensure
      db.rollback if !in_transaction && db.transaction_active?
    end

    def self.apply(db, version, sql, in_transaction: false)
      with_transaction(db, in_transaction: in_transaction) do
        db.execute(SCHEMA_MIGRATIONS_SQL)
        if db.execute('SELECT 1 FROM facet_schema_migrations WHERE version = ?', [version]).empty?
          execute_migration(db, sql)
          db.execute('INSERT INTO facet_schema_migrations (version) VALUES (?)', [version])
        end
      end
    end

    def self.revert(db, version, sql, in_transaction: false)
      with_transaction(db, in_transaction: in_transaction) do
        unless db.execute('SELECT 1 FROM facet_schema_migrations WHERE version = ?', [version]).empty?
          execute_migration(db, sql)
          db.execute('DELETE FROM facet_schema_migrations WHERE version = ?', [version])
        end
      end
    end

    def self.execute_migration(db, sql)
      # SQLite authorizer codes for transactions, ATTACH, DETACH, and savepoints.
      db.authorizer = lambda { |action, _a, _b, _c, _d|
        [22, 24, 25, 32].include?(action) ? 1 : 0
      }
      db.execute_batch2(sql)
    ensure
      db.authorizer = nil
    end
  end
end
