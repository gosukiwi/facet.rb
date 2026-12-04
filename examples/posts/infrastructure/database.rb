require "sqlite3"

module Infrastructure
  module Database
    def self.open(path)
      database = SQLite3::Database.new(path)
      database.execute("PRAGMA foreign_keys = ON")
      database
    end
  end
end
