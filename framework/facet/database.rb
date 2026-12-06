require_relative 'environment'

# Spinel resolves both drivers during compilation; CRuby loads only the chosen driver.
if RUBY_ENGINE == 'spinel'
  require 'facet/sqlite'
  require 'facet/postgres'
end

module Facet
  module Database
    def self.from_env(environment: Facet::Environment.new, sqlite_synchronous_key: 'FACET_SQLITE_SYNCHRONOUS')
      path = environment['FACET_DATABASE']
      return nil if path.nil?
      raise 'FACET_DATABASE must name a database' if path.empty?

      if path.start_with?('postgres://', 'postgresql://')
        require 'facet/postgres' unless RUBY_ENGINE == 'spinel'
        Facet::Postgres.open(path)
      elsif path.match?(%r{\A[A-Za-z][A-Za-z0-9+.-]*://})
        raise ArgumentError, 'Unsupported FACET_DATABASE URL scheme'
      else
        require 'facet/sqlite' unless RUBY_ENGINE == 'spinel'
        Facet::SQLite.open(path, synchronous: environment.fetch(sqlite_synchronous_key, 'FULL'))
      end
    end
  end
end
