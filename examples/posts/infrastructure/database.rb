require "facet/sqlite"
require "facet/postgres"

module Infrastructure
  module Database
    def self.open(path = ENV.fetch("FACET_DATABASE"))
      raise "FACET_DATABASE must name a database" if path.empty?
      return Facet::Postgres.open(path) if path.start_with?("postgresql://", "postgres://")

      Facet::SQLite.open(path, synchronous: ENV.fetch("POSTS_SQLITE_SYNCHRONOUS", "FULL"))
    end
  end
end
