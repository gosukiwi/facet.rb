require "sqlite3"

module Infrastructure
  module Database
    def self.open(path)
      SQLite3::Database.new(path)
    end
  end
end
