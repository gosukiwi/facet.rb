require "facet/sqlite"
require "facet/postgres"
require "facet/environment"

module Infrastructure
  module Database
    def self.open(path, environment: Facet::Environment.new)
      raise "FACET_DATABASE must name a database" if path.empty?
      return Facet::Postgres.open(path) if path.start_with?("postgresql://", "postgres://")

      Facet::SQLite.open(path, synchronous: environment.fetch("POSTS_SQLITE_SYNCHRONOUS", "FULL"))
    end
  end
end
