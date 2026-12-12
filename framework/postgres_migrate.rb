# frozen_string_literal: true

require_relative 'facet/migration_runner'
require_relative 'facet/postgres_libpq'
require_relative 'facet/postgres_config'

module Facet
  # Applies PostgreSQL migrations through a CRuby connection.
  module PostgresMigrate
    ADVISORY_LOCK_ID = 92_165_821

    # Adapts a PostgreSQL connection to the MigrationRunner engine interface.
    class Engine
      def initialize(db)
        @db = db
        @batch_transaction = nil
      end

      def in_batch_transaction
        @db.transaction do |transaction|
          @batch_transaction = transaction
          yield
        ensure
          @batch_transaction = nil
        end
      end

      def applied_versions
        with_transaction do |transaction|
          prepare_schema_table(transaction)
          transaction.exec('SELECT version FROM facet_schema_migrations').column_values(0)
        end
      end

      def apply_entry(entry)
        version = entry[:version]
        with_transaction do |transaction|
          prepare_schema_table(transaction)
          next unless version_missing?(transaction, version)

          execute_do_block(transaction, entry[:up])
          transaction.exec_params('INSERT INTO facet_schema_migrations (version) VALUES ($1)', [version])
        end
      rescue PG::Error => e
        raise "#{entry[:name]}: PostgreSQL migration failed (#{e.result&.error_field(PG::PG_DIAG_SQLSTATE)})"
      end

      def revert_entry(entry)
        version = entry[:version]
        with_transaction do |transaction|
          prepare_schema_table(transaction)
          next if version_missing?(transaction, version)

          execute_do_block(transaction, entry[:down])
          transaction.exec_params('DELETE FROM facet_schema_migrations WHERE version = $1', [version])
        end
      rescue PG::Error => e
        raise "#{entry[:name]}: PostgreSQL migration failed (#{e.result&.error_field(PG::PG_DIAG_SQLSTATE)})"
      end

      private

      def with_transaction(&block)
        return yield(@batch_transaction) if @batch_transaction

        @db.transaction(&block)
      end

      def prepare_schema_table(transaction)
        transaction.exec("SELECT pg_advisory_xact_lock(#{ADVISORY_LOCK_ID})")
        transaction.exec('CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)')
      end

      def execute_do_block(transaction, path)
        # A DO block within a transaction forbids migration-level COMMIT/ROLLBACK.
        body = "BEGIN\n#{File.read(path)}\nEND"
        transaction.exec("DO #{transaction.escape_literal(body)}")
      end

      def version_missing?(transaction, version)
        transaction.exec_params('SELECT 1 FROM facet_schema_migrations WHERE version = $1', [version]).ntuples.zero?
      end
    end
    private_constant :Engine

    def self.run(url, migrations, command: :up, steps: nil, out: $stdout, env: Environment.new) # rubocop:disable Metrics/ParameterLists
      db = PostgresDriver.connect(PostgresConfig.parse(url), env: env)
      with_advisory_lock(db) do
        entries = migrations.map do |entry|
          { version: entry[:version].to_s, name: entry[:name], up: entry[:up_path], down: entry[:down_path] }
        end
        MigrationRunner.run(entries, command: command, steps: steps, out: out, engine: Engine.new(db))
      end
    ensure
      db&.close
    end

    def self.with_advisory_lock(db)
      db.exec("SELECT pg_advisory_lock(#{ADVISORY_LOCK_ID})")
      begin
        yield
      ensure
        db.exec("SELECT pg_advisory_unlock(#{ADVISORY_LOCK_ID})")
      end
    end
    private_class_method :with_advisory_lock
  end
end
