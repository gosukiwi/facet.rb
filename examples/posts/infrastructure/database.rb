require "facet/sqlite"
require "facet/postgres"

module Infrastructure
  module Database
    def self.for_application(_build, _args)
      path = ENV.fetch("FACET_DATABASE")
      raise "FACET_DATABASE must name a database" if path.empty?
      open(path)
    end

    def self.open(path)
      return Facet::Postgres.open(path) if path.start_with?("postgresql://", "postgres://")

      Facet::SQLite.open(path, synchronous: ENV.fetch("POSTS_SQLITE_SYNCHRONOUS", "FULL"))
    end
  end
end
