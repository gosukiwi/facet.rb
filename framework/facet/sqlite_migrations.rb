# frozen_string_literal: true

require_relative 'migration_runner'

module Facet
  # Applies embedded migrations and records their versions in SQLite.
  module SQLiteMigrations
    STEP_PATTERN = MigrationRunner::STEP_PATTERN
    SCHEMA_MIGRATIONS_SQL = 'CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)'

    def self.run(db, migrations)
      run_command(db, [], migrations)
    end

    def self.run_command(db, args, migrations, out: $stdout)
      command, steps = parse_command(args)
      db = db.call if db.respond_to?(:call)
      raise 'SQLite migrations require a database connection' unless db

      db.busy_timeout = 5000
      dispatch(db, command, steps, migrations, out)
    ensure
      db.close if db.respond_to?(:close)
    end

    def self.dispatch(db, command, steps, migrations, out)
      case command
      when :up then apply_all(db, migrations.sort_by { |version, *| version.to_i })
      when :down then revert_all(db, select_down_targets(db, migrations, steps))
      when :redo
        targets = select_down_targets(db, migrations, steps)
        revert_all(db, targets)
        apply_all(db, targets.reverse)
      when :status then print_status(db, migrations, out)
      end
    end
    private_class_method :dispatch

    def self.apply_all(db, entries)
      entries.each { |version, name, up_sql, _down_sql| apply_one(db, version, name, up_sql) }
    end
    private_class_method :apply_all

    def self.revert_all(db, entries)
      entries.each { |version, name, _up_sql, down_sql| revert_one(db, version, name, down_sql) }
    end
    private_class_method :revert_all

    def self.parse_command(args)
      MigrationRunner.parse_command(args)
    end

    def self.select_down_targets(db, migrations, steps)
      db.execute(SCHEMA_MIGRATIONS_SQL)
      by_version = migrations.each_with_object({}) { |entry, map| map[entry[0].to_s] = entry }
      MigrationRunner.select_down_targets(applied_versions(db), by_version, steps)
    end
    private_class_method :select_down_targets

    def self.applied_versions(db)
      db.execute('SELECT version FROM facet_schema_migrations').map do |row|
        (row.is_a?(Hash) ? row['version'] : row[0]).to_s
      end
    end
    private_class_method :applied_versions

    def self.print_status(db, migrations, out)
      db.execute(SCHEMA_MIGRATIONS_SQL)
      MigrationRunner.format_status(migrations, applied_versions(db)).each { |line| out.puts(line) }
    end
    private_class_method :print_status

    def self.apply_one(db, version, name, up_sql)
      apply(db, version.to_s, up_sql)
    rescue StandardError => e
      raise "#{name}: #{e.message}"
    end
    private_class_method :apply_one

    def self.revert_one(db, version, name, down_sql)
      revert(db, version.to_s, down_sql)
    rescue StandardError => e
      raise "#{name}: #{e.message}"
    end
    private_class_method :revert_one

    def self.apply(db, version, sql)
      db.transaction(:immediate)
      db.execute(SCHEMA_MIGRATIONS_SQL)
      if db.execute('SELECT 1 FROM facet_schema_migrations WHERE version = ?', [version]).empty?
        execute_migration(db, sql)
        db.execute('INSERT INTO facet_schema_migrations (version) VALUES (?)', [version])
      end
      db.commit
    ensure
      db.rollback if db.transaction_active?
    end

    def self.revert(db, version, sql)
      db.transaction(:immediate)
      unless db.execute('SELECT 1 FROM facet_schema_migrations WHERE version = ?', [version]).empty?
        execute_migration(db, sql)
        db.execute('DELETE FROM facet_schema_migrations WHERE version = ?', [version])
      end
      db.commit
    ensure
      db.rollback if db.transaction_active?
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
