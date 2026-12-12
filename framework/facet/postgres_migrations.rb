# frozen_string_literal: true

require 'pg'
require_relative 'migration_runner'

module Facet
  # Applies embedded migrations and records their versions in PostgreSQL.
  module PostgresMigrations
    ADVISORY_LOCK_ID = 92_165_821

    # Adapts a Facet::Postgres connection to the MigrationRunner engine interface.
    class Engine
      def initialize(db)
        @db = db
        @batch_tx = false
      end

      def around_run
        @db.execute_batch("SELECT pg_advisory_lock(#{ADVISORY_LOCK_ID})")
        begin
          yield
        ensure
          @db.execute_batch("SELECT pg_advisory_unlock(#{ADVISORY_LOCK_ID})")
        end
      end

      def in_batch_transaction
        @db.transaction do
          @batch_tx = true
          yield
        ensure
          @batch_tx = false
        end
      end

      def applied_versions
        with_transaction do
          prepare_schema_table
          @db.execute('SELECT version FROM facet_schema_migrations').map { |row| row[0].to_s }
        end
      end

      def apply_entry(entry)
        with_migration_transaction(entry) do
          next unless version_missing?(entry[:version])

          execute_do_block(entry[:up])
          @db.execute('INSERT INTO facet_schema_migrations (version) VALUES ($1)', [entry[:version]])
        end
      end

      def revert_entry(entry)
        with_migration_transaction(entry) do
          next if version_missing?(entry[:version])

          execute_do_block(entry[:down])
          @db.execute('DELETE FROM facet_schema_migrations WHERE version = $1', [entry[:version]])
        end
      end

      private

      def with_migration_transaction(entry)
        with_transaction do
          prepare_schema_table
          yield
        end
      rescue PG::Error => e
        raise "#{entry[:name]}: PostgreSQL migration failed (#{e.result&.error_field(PG::PG_DIAG_SQLSTATE)})"
      end

      def with_transaction
        return yield if @batch_tx

        # Spinel raises LocalJumpError when forwarding &block to @db.transaction.
        @db.transaction { yield } # rubocop:disable Style/ExplicitBlockArgument
      end

      def prepare_schema_table
        @db.execute_batch("SELECT pg_advisory_xact_lock(#{ADVISORY_LOCK_ID})")
        @db.execute_batch(MigrationRunner::SCHEMA_MIGRATIONS_SQL)
      end

      def execute_do_block(sql)
        # A DO block within a transaction forbids migration-level COMMIT/ROLLBACK.
        body = "BEGIN\n#{sql}\nEND"
        tag = dollar_quote_tag(body)
        @db.execute_batch("DO #{tag}#{body}#{tag}")
      end

      def dollar_quote_tag(body)
        tag = '$facet_migration$'
        suffix = 0
        while body.include?(tag)
          suffix += 1
          tag = "$facet_migration_#{suffix}$"
        end
        tag
      end

      def version_missing?(version)
        @db.execute('SELECT 1 FROM facet_schema_migrations WHERE version = $1', [version]).empty?
      end
    end
  end
end
