require "sqlite3"
require_relative "postgres"

module Infrastructure
  module Database
    def self.open(path)
      return Postgres.open(path) if path.start_with?("postgresql://", "postgres://")

      synchronous = case ENV.fetch("POSTS_SQLITE_SYNCHRONOUS", "FULL")
      when "FULL" then "PRAGMA synchronous = FULL"
      when "NORMAL" then "PRAGMA synchronous = NORMAL"
      else raise ArgumentError, "POSTS_SQLITE_SYNCHRONOUS must be FULL or NORMAL"
      end

      db = SQLite3::Database.new(path)
      begin
        db.busy_timeout = 100
        db.execute("PRAGMA foreign_keys = ON")
        configure_wal(db, synchronous) if SQLite3.libversion >= 3_051_003
        db
      rescue StandardError
        db.close
        raise
      end
    end

    def self.configure_wal(db, synchronous)
      journal_mode = db.get_first_value("PRAGMA journal_mode")
      return if journal_mode == "memory"

      unless journal_mode == "wal" || db.get_first_value("PRAGMA journal_mode = WAL") == "wal"
        raise "Could not enable SQLite WAL mode"
      end

      db.execute("PRAGMA wal_autocheckpoint = 1000")
      db.execute(synchronous)
    end
  end
end
