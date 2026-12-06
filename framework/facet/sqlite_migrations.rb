# frozen_string_literal: false

module Facet
  # Applies embedded migrations and records their versions in SQLite.
  module SQLiteMigrations
    def self.run(db, migrations)
      raise 'SQLite migrations require a database connection' unless db

      db.busy_timeout = 5000
      migrations.each do |version, name, sql|
        apply(db, version, sql)
      rescue StandardError => e
        raise "#{name}: #{e.message}"
      end
    ensure
      db&.close
    end

    def self.apply(db, version, sql)
      db.transaction(:immediate)
      db.execute('CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)')
      if db.execute('SELECT 1 FROM facet_schema_migrations WHERE version = ?', [version]).empty?
        execute_migration(db, sql)
        db.execute('INSERT INTO facet_schema_migrations (version) VALUES (?)', [version])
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
