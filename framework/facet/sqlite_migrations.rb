# frozen_string_literal: true

require_relative 'migration_runner'

module Facet
  # Applies embedded migrations and records their versions in SQLite.
  module SQLiteMigrations
    # Adapts a SQLite connection to the MigrationRunner engine interface.
    class Engine
      def initialize(db)
        @db = db
        @batch_tx = false
      end

      def around_run
        @db.busy_timeout = 5000
        yield
      end

      def applied_versions
        @db.execute(MigrationRunner::SCHEMA_MIGRATIONS_SQL)
        @db.execute('SELECT version FROM facet_schema_migrations').map do |row|
          (row.is_a?(Hash) ? row['version'] : row[0]).to_s
        end
      end

      def in_batch_transaction
        with_transaction do
          @batch_tx = true
          yield
        ensure
          @batch_tx = false
        end
      end

      def apply_entry(entry)
        apply(entry[:version], entry[:up])
      rescue StandardError => e
        raise "#{entry[:name]}: #{e.message}"
      end

      def revert_entry(entry)
        revert(entry[:version], entry[:down])
      rescue StandardError => e
        raise "#{entry[:name]}: #{e.message}"
      end

      private

      def with_transaction
        return yield if @batch_tx

        @db.transaction(:immediate)
        yield
        @db.commit
      ensure
        @db.rollback if !@batch_tx && @db.transaction_active?
      end

      def apply(version, sql)
        with_transaction do
          @db.execute(MigrationRunner::SCHEMA_MIGRATIONS_SQL)
          if @db.execute('SELECT 1 FROM facet_schema_migrations WHERE version = ?', [version]).empty?
            execute_migration(sql)
            @db.execute('INSERT INTO facet_schema_migrations (version) VALUES (?)', [version])
          end
        end
      end

      def revert(version, sql)
        with_transaction do
          unless @db.execute('SELECT 1 FROM facet_schema_migrations WHERE version = ?', [version]).empty?
            execute_migration(sql)
            @db.execute('DELETE FROM facet_schema_migrations WHERE version = ?', [version])
          end
        end
      end

      def execute_migration(sql)
        # SQLite authorizer codes for transactions, ATTACH, DETACH, and savepoints.
        @db.authorizer = lambda { |action, _a, _b, _c, _d|
          [22, 24, 25, 32].include?(action) ? 1 : 0
        }
        @db.execute_batch2(sql)
      ensure
        @db.authorizer = nil
      end
    end
  end
end
