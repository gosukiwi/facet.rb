# frozen_string_literal: true

require_relative 'facet/migration_runner'
require_relative 'facet/postgres_libpq'
require_relative 'facet/postgres_config'

module Facet
  # Applies PostgreSQL migrations through a CRuby connection.
  module PostgresMigrate
    ADVISORY_LOCK_ID = 92_165_821

    def self.run(url, migrations, command: :up, steps: nil, out: $stdout)
      db = PostgresDriver.connect(PostgresConfig.parse(url))
      begin
        dispatch(db, migrations, command, steps, out)
      ensure
        db.close
      end
    end

    def self.dispatch(db, migrations, command, steps, out)
      case command
      when :up then apply_up(db, migrations.sort_by { |entry| entry[:version] })
      when :down then revert_targets(db, migrations, steps)
      when :redo
        targets = revert_targets(db, migrations, steps)
        apply_up(db, targets.reverse)
      when :status then print_status(db, migrations.sort_by { |entry| entry[:version] }, out)
      else raise ArgumentError, "Unknown migrate command: #{command.inspect}"
      end
    end
    private_class_method :dispatch

    def self.revert_targets(db, migrations, steps)
      targets = down_targets(db, migrations, steps || 1)
      apply_down(db, targets) unless targets.empty?
      targets
    end
    private_class_method :revert_targets

    def self.prepare_schema_table(transaction)
      transaction.exec("SELECT pg_advisory_xact_lock(#{ADVISORY_LOCK_ID})")
      transaction.exec('CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)')
    end
    private_class_method :prepare_schema_table

    def self.applied_versions(db)
      db.transaction do |transaction|
        prepare_schema_table(transaction)
        transaction.exec('SELECT version FROM facet_schema_migrations').column_values(0)
      end
    end
    private_class_method :applied_versions

    def self.execute_do_block(transaction, path)
      # A DO block within a transaction forbids migration-level COMMIT/ROLLBACK.
      body = "BEGIN\n#{File.read(path)}\nEND"
      transaction.exec("DO #{transaction.escape_literal(body)}")
    end
    private_class_method :execute_do_block

    def self.apply_up(db, entries)
      entries.each { |entry| apply_entry(db, entry) }
    end
    private_class_method :apply_up

    def self.apply_entry(db, entry)
      version = entry[:version].to_s
      db.transaction do |transaction|
        prepare_schema_table(transaction)
        next unless version_missing?(transaction, version)

        execute_do_block(transaction, entry[:up_path])
        transaction.exec_params('INSERT INTO facet_schema_migrations (version) VALUES ($1)', [version])
      end
    rescue PG::Error => e
      raise "#{entry[:name]}: PostgreSQL migration failed (#{e.result&.error_field(PG::PG_DIAG_SQLSTATE)})"
    end
    private_class_method :apply_entry

    def self.down_targets(db, migrations, steps)
      by_version = migrations.each_with_object({}) { |entry, map| map[entry[:version].to_s] = entry }
      MigrationRunner.select_down_targets(applied_versions(db), by_version, steps)
    end
    private_class_method :down_targets

    def self.apply_down(db, entries)
      entries.each { |entry| revert_entry(db, entry) }
    end
    private_class_method :apply_down

    def self.revert_entry(db, entry)
      version = entry[:version].to_s
      db.transaction do |transaction|
        prepare_schema_table(transaction)
        next if version_missing?(transaction, version)

        execute_do_block(transaction, entry[:down_path])
        transaction.exec_params('DELETE FROM facet_schema_migrations WHERE version = $1', [version])
      end
    rescue PG::Error => e
      raise "#{entry[:name]}: PostgreSQL migration failed (#{e.result&.error_field(PG::PG_DIAG_SQLSTATE)})"
    end
    private_class_method :revert_entry

    def self.version_missing?(transaction, version)
      transaction.exec_params('SELECT 1 FROM facet_schema_migrations WHERE version = $1', [version]).ntuples.zero?
    end
    private_class_method :version_missing?

    def self.print_status(db, migrations, out)
      MigrationRunner.format_status(migrations, applied_versions(db)).each { |line| out.puts(line) }
    end
    private_class_method :print_status
  end
end
