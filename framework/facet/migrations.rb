# frozen_string_literal: true

require_relative 'migration_runner'

# Spinel resolves both drivers during compilation; CRuby loads only the chosen driver.
if RUBY_ENGINE == 'spinel'
  require_relative 'sqlite_migrations'
  require_relative 'postgres_migrations'
end

module Facet
  # Dispatches embedded migrations to the configured SQLite or PostgreSQL engine.
  module Migrations
    def self.parse_command(args)
      MigrationRunner.parse_command(args)
    end

    def self.run_command(db, args, migrations, out: $stdout)
      connection = db unless db.respond_to?(:call)
      command, steps = parse_command(args)
      connection = db.call if db.respond_to?(:call)
      raise 'SQL migrations require a database connection' if connection.nil?

      engine = select_engine(connection)
      engine.around_run do
        MigrationRunner.run(normalize_entries(migrations), command: command, steps: steps, out: out, engine: engine)
      end
    ensure
      connection.close if connection.respond_to?(:close)
    end

    def self.select_engine(connection)
      if defined?(Facet::Postgres) && connection.is_a?(Facet::Postgres)
        require_relative 'postgres_migrations' unless RUBY_ENGINE == 'spinel'
        PostgresMigrations::Engine.new(connection)
      elsif defined?(SQLite3::Database) && connection.is_a?(SQLite3::Database)
        require_relative 'sqlite_migrations' unless RUBY_ENGINE == 'spinel'
        SQLiteMigrations::Engine.new(connection)
      else
        raise 'Unsupported migration database connection'
      end
    end
    private_class_method :select_engine

    def self.normalize_entries(migrations)
      migrations.map do |version, name, up_sql, down_sql|
        { version: version.to_s, name: name, up: up_sql, down: down_sql }
      end
    end
    private_class_method :normalize_entries
  end
end
