# frozen_string_literal: true

require_relative 'facet/migration_runner'
require_relative 'facet/postgres_libpq'
require_relative 'facet/postgres_config'

module Facet
  # Applies PostgreSQL migrations through a CRuby connection.
  module PostgresMigrate
    ADVISORY_LOCK_ID = 92165821

    def self.run(url, migrations, command: :up, steps: nil, out: $stdout)
      db = PostgresDriver.connect(PostgresConfig.parse(url))
      begin
        case command
        when :up
          apply_up(db, migrations.sort_by { |entry| entry[:version] })
        when :down
          targets = down_targets(db, migrations, steps || 1)
          return if targets.empty?

          apply_down(db, targets)
        when :redo
          targets = down_targets(db, migrations, steps || 1)
          return if targets.empty?

          apply_down(db, targets)
          apply_up(db, targets.reverse)
        when :status
          print_status(db, migrations.sort_by { |entry| entry[:version] }, out)
        else
          raise ArgumentError, "Unknown migrate command: #{command.inspect}"
        end
      ensure
        db.close
      end
    end

    def self.prepare_schema_table(tx)
      tx.exec("SELECT pg_advisory_xact_lock(#{ADVISORY_LOCK_ID})")
      tx.exec('CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)')
    end
    private_class_method :prepare_schema_table

    def self.applied_versions(db)
      db.transaction do |tx|
        prepare_schema_table(tx)
        tx.exec('SELECT version FROM facet_schema_migrations').column_values(0)
      end
    end
    private_class_method :applied_versions

    def self.execute_do_block(tx, path)
      # A DO block within a transaction forbids migration-level COMMIT/ROLLBACK.
      body = "BEGIN\n#{File.read(path)}\nEND"
      tx.exec("DO #{tx.escape_literal(body)}")
    end
    private_class_method :execute_do_block

    def self.apply_up(db, entries)
      entries.each do |entry|
        version = entry[:version].to_s
        db.transaction do |tx|
          prepare_schema_table(tx)
          next unless tx.exec_params('SELECT 1 FROM facet_schema_migrations WHERE version = $1', [version]).ntuples.zero?

          execute_do_block(tx, entry[:up_path])
          tx.exec_params('INSERT INTO facet_schema_migrations (version) VALUES ($1)', [version])
        end
      rescue PG::Error => e
        raise "#{entry[:name]}: PostgreSQL migration failed (#{e.result&.error_field(PG::PG_DIAG_SQLSTATE)})"
      end
    end
    private_class_method :apply_up

    def self.down_targets(db, migrations, steps)
      by_version = migrations.each_with_object({}) { |entry, map| map[entry[:version].to_s] = entry }
      MigrationRunner.select_down_targets(applied_versions(db), by_version, steps)
    end
    private_class_method :down_targets

    def self.apply_down(db, entries)
      entries.each do |entry|
        version = entry[:version].to_s
        db.transaction do |tx|
          prepare_schema_table(tx)
          next if tx.exec_params('SELECT 1 FROM facet_schema_migrations WHERE version = $1', [version]).ntuples.zero?

          execute_do_block(tx, entry[:down_path])
          tx.exec_params('DELETE FROM facet_schema_migrations WHERE version = $1', [version])
        end
      rescue PG::Error => e
        raise "#{entry[:name]}: PostgreSQL migration failed (#{e.result&.error_field(PG::PG_DIAG_SQLSTATE)})"
      end
    end
    private_class_method :apply_down

    def self.print_status(db, migrations, out)
      MigrationRunner.format_status(migrations, applied_versions(db)).each { |line| out.puts(line) }
    end
    private_class_method :print_status
  end
end
