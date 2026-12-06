require "facet/sqlite"
require "facet/postgres"
require_relative "../config/environment"

module Infrastructure
  module Database
    def self.open(path, environment: Posts::Environment.new)
      raise "FACET_DATABASE must name a database" if path.empty?
      return Facet::Postgres.open(path) if path.start_with?("postgresql://", "postgres://")

      Facet::SQLite.open(path, synchronous: environment.sqlite_synchronous)
    end
  end
end
