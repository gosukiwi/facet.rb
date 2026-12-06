module Facet
  module SQLiteMigrations
    def self.run(db, migrations)
      raise "SQLite migrations require a database connection" unless db
      db.busy_timeout = 5000
      migrations.each do |version, name, sql|
        apply(db, version, sql)
      rescue StandardError => error
        raise "#{name}: #{error.message}"
      end
    ensure
      db.close if db
    end

    def self.apply(db, version, sql)
      db.transaction(:immediate)
      db.execute("CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)")
      if db.execute("SELECT 1 FROM facet_schema_migrations WHERE version = ?", [version]).empty?
        execute_migration(db, sql)
        db.execute("INSERT INTO facet_schema_migrations (version) VALUES (?)", [version])
      end
      db.commit
    ensure
      db.rollback if db.transaction_active?
    end

    def self.execute_migration(db, sql)
      # SQLite authorizer codes for transactions, ATTACH, DETACH, and savepoints.
      db.authorizer = ->(action, _a, _b, _c, _d) do
        action == 22 || action == 24 || action == 25 || action == 32 ? 1 : 0
      end
      db.execute_batch2(sql)
    ensure
      db.authorizer = nil
    end
  end
end
