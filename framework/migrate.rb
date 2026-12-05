require "fileutils"

module Facet
  class Migrate
    # SQLite authorizer codes for transaction control, ATTACH, DETACH, and savepoints.
    DISALLOWED_ACTIONS = [22, 24, 25, 32].freeze

    def initialize(app, database = nil)
      @app = File.realpath(app)
      @database = database
    end

    def run
      raise "FACET_DATABASE must name a database" if @database == ""
      migrations = migration_files
      if @database&.start_with?("postgresql://", "postgres://")
        require_relative "postgres_migrate"
        return PostgresMigrate.run(@database, migrations)
      end
      require "sqlite3"
      database = @database || File.join(@app, "build", "app.sqlite3")
      FileUtils.mkdir_p(File.dirname(database)) if @database.nil?

      SQLite3::Database.new(database) do |db|
        db.busy_timeout = 5000
        db.execute("PRAGMA foreign_keys = ON")
        migrations.each do |version, path|
          apply(db, version.to_s, path)
        end
      end
    end

    private

    def migration_files
      directory = File.join(@app, "migrations")
      files = Dir.glob("*.sql", base: directory).map do |name|
        match = /\A(\d+)_[\w-]+\.sql\z/.match(name)
        raise "Invalid migration filename #{name}; expected NUMBER_name.sql" unless match

        [match[1].to_i, File.join(directory, name)]
      end
      raise "No SQL migrations in #{directory}" if files.empty?

      duplicates = files.group_by(&:first).find { |_version, entries| entries.size > 1 }
      raise "Duplicate migration version #{duplicates.first}" if duplicates

      files.sort_by(&:first)
    end

    def apply(db, version, path)
      db.transaction(:immediate)
      db.execute("CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)")
      unless db.get_first_value("SELECT 1 FROM facet_schema_migrations WHERE version = ?", [version])
        execute_migration(db, path)
        db.execute("INSERT INTO facet_schema_migrations (version) VALUES (?)", [version])
      end
      db.commit
    rescue StandardError => error
      raise "#{File.basename(path)}: #{error.message}"
    ensure
      db.rollback if db.transaction_active?
    end

    def execute_migration(db, path)
      db.authorizer do |action, *_details|
        DISALLOWED_ACTIONS.include?(action) ? 1 : 0
      end
      db.execute_batch2(File.read(path))
    ensure
      db.authorizer
    end
  end
end
