# frozen_string_literal: true

require_relative 'facet/postgres_libpq'
require_relative 'facet/postgres_config'

module Facet
  # Applies PostgreSQL migrations through a CRuby connection.
  module PostgresMigrate
    def self.run(url, migrations)
      db = PostgresDriver.connect(PostgresConfig.parse(url))
      migrations.each { |version, path| apply(db, version, path) }
    ensure
      db&.close
    end

    def self.apply(db, version, path)
      override = File.join(File.dirname(path), 'postgresql', File.basename(path))
      migration = File.file?(override) ? override : path
      db.transaction { |tx| migrate_once(tx, version, migration) }
    rescue PG::Error => e
      raise "#{File.basename(path)}: PostgreSQL migration failed (#{e.result&.error_field(PG::PG_DIAG_SQLSTATE)})"
    end

    def self.migrate_once(transaction, version, migration)
      transaction.exec('SELECT pg_advisory_xact_lock(92165821)')
      transaction.exec('CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)')
      return unless transaction.exec_params('SELECT 1 FROM facet_schema_migrations WHERE version = $1',
                                            [version]).ntuples.zero?

      # A DO block within a transaction forbids migration-level COMMIT/ROLLBACK.
      body = "BEGIN\n#{File.read(migration)}\nEND"
      transaction.exec("DO #{transaction.escape_literal(body)}")
      transaction.exec_params('INSERT INTO facet_schema_migrations (version) VALUES ($1)', [version])
    end
    private_class_method :apply, :migrate_once
  end
end
