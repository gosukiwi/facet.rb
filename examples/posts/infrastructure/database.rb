require "facet/sqlite"
require "facet/postgres"

module Infrastructure
  module Database
    def self.for_application(build, args)
      production = ENV["FACET_ENV"] == "production"
      path = args.first unless production && ENV["FACET_WORKER"] == "1"
      path ||= production ? ENV.fetch("FACET_DATABASE") : ENV.fetch("FACET_DATABASE", File.join(build, "app.sqlite3"))
      raise "FACET_DATABASE must name a database" if path.empty?
      open(path)
    end

    def self.open(path)
      return Facet::Postgres.open(path) if path.start_with?("postgresql://", "postgres://")

      Facet::SQLite.open(path, synchronous: ENV.fetch("POSTS_SQLITE_SYNCHRONOUS", "FULL"))
    end
  end
end
