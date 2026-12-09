# frozen_string_literal: true

require_relative 'environment'

# Spinel resolves both drivers during compilation; CRuby loads only the chosen driver.
if RUBY_ENGINE == 'spinel'
  require 'facet/sqlite'
  require 'facet/postgres'
end

module Facet
  # Selects and opens the app database from the environment.
  module Database
    def self.from_env(environment: Facet::Environment.new, sqlite_synchronous_key: 'FACET_SQLITE_SYNCHRONOUS',
                      fallback_path: nil)
      path = environment['FACET_DATABASE'] || fallback_path
      return nil if path.nil?
      raise 'FACET_DATABASE must name a database' if path.empty?

      return open_postgres(path) if path.start_with?('postgres://', 'postgresql://')
      raise ArgumentError, 'Unsupported FACET_DATABASE URL scheme' if path.match?(%r{\A[A-Za-z][A-Za-z0-9+.-]*://})

      open_sqlite(path, environment.fetch(sqlite_synchronous_key, 'FULL'))
    end

    def self.open_postgres(path)
      require 'facet/postgres' unless RUBY_ENGINE == 'spinel'
      Facet::Postgres.open(path)
    end
    private_class_method :open_postgres

    def self.open_sqlite(path, synchronous)
      require 'facet/sqlite' unless RUBY_ENGINE == 'spinel'
      Facet::SQLite.open(path, synchronous: synchronous)
    end
    private_class_method :open_sqlite
  end
end
