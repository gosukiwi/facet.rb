require_relative 'facet/environment'

module Facet
  module Migrate
    def self.run(app, args)
      Environment.load_file
      database = args.first || ENV['FACET_DATABASE']
      if database&.start_with?('postgresql://', 'postgres://')
        require_relative 'postgres_migrate'
        migrations = files(app)
        raise "No SQL migrations in #{File.join(app, 'migrations')}" if migrations.empty?

        # This CLI process uses the database URL instead of libpq service files.
        ENV.delete('PGSERVICE')
        return PostgresMigrate.run(database, migrations)
      end

      executable = File.join(app, 'build', 'server')
      raise 'Run facet build before facet migrate' unless File.executable?(executable)

      exec({ 'FACET_ENV_FILE' => nil }, executable, 'migrate', *args)
    end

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
