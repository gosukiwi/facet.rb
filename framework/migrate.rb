# frozen_string_literal: true

require_relative 'facet/environment'

module Facet
  # Selects an app database and applies its pending schema migrations.
  module Migrate
    def self.run(app, args)
      Environment.load_file
      database = ENV['FACET_DATABASE'] || args.first
      return migrate_postgres(database, app) if database&.start_with?('postgresql://', 'postgres://')

      executable = File.join(app, 'build', 'server')
      raise 'Run facet build before facet migrate' unless File.executable?(executable)

      forwarded = ENV['FACET_DATABASE'] && !args.empty? ? [ENV['FACET_DATABASE']] + args.drop(1) : args
      exec({ 'FACET_ENV_FILE' => nil }, executable, 'migrate', *forwarded)
    end

    def self.migrate_postgres(database, app)
      require_relative 'postgres_migrate'
      migrations = files(app)
      raise "No SQL migrations in #{File.join(app, 'migrations')}" if migrations.empty?

      # This CLI process uses the database URL instead of libpq service files.
      ENV.delete('PGSERVICE')
      PostgresMigrate.run(database, migrations)
    end
    private_class_method :migrate_postgres

    def self.files(app)
      directory = File.join(app, 'migrations')
      files = Dir.glob('*.sql', base: directory).map do |name|
        match = /\A(\d+)_[\w-]+\.sql\z/.match(name)
        raise "Invalid migration filename #{name}; expected NUMBER_name.sql" unless match

        [match[1].to_i, File.join(directory, name)]
      end
      duplicates = files.group_by(&:first).find { |_version, entries| entries.size > 1 }
      raise "Duplicate migration version #{duplicates.first}" if duplicates

      files.sort_by(&:first)
    end
  end
end
