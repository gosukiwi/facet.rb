# frozen_string_literal: true

require_relative 'migration_runner'
require_relative 'sqlite_migrations'
require_relative 'postgres_migrations'

module Facet
  # Dispatches embedded migrations to the configured SQLite or PostgreSQL backend.
  module Migrations
    def self.parse_command(args)
      MigrationRunner.parse_command(args)
    end

    def self.run_command(db, args, migrations, out: $stdout)
      parse_command(args)
      connection = db.respond_to?(:call) ? db.call : db
      if defined?(Facet::Postgres) && connection.is_a?(Facet::Postgres)
        PostgresMigrations.run_command(connection, args, migrations, out: out)
      else
        SQLiteMigrations.run_command(connection, args, migrations, out: out)
      end
    ensure
      db.close if connection.nil? && !db.respond_to?(:call) && db.respond_to?(:close)
    end
  end
end
