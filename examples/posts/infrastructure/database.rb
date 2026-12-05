require "sqlite3"
require_relative "postgres"

module Infrastructure
  module Database
    def self.open(path)
      return Postgres.open(path) if path.start_with?("postgresql://", "postgres://")

      db = SQLite3::Database.new(path)
      db.busy_handler_timeout = 1_000
      db.execute("PRAGMA foreign_keys = ON")
      db
    end
  end
end
