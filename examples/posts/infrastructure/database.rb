require "facet/sqlite"
require_relative "postgres"

module Infrastructure
  module Database
    def self.open(path)
      return Postgres.open(path) if path.start_with?("postgresql://", "postgres://")

      Facet::SQLite.open(path, synchronous: ENV.fetch("POSTS_SQLITE_SYNCHRONOUS", "FULL"))
    end
  end
end
