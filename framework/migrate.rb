# frozen_string_literal: true

require_relative 'facet/environment'
require_relative 'facet/migration_runner'

module Facet
  # Selects an app database and applies its pending schema migrations.
  module Migrate
    FILENAME_PATTERN = /\A(\d+)_([\w-]+)\.(up|down)\.sql\z/
    STEP_PATTERN = MigrationRunner::STEP_PATTERN

    def self.run(app, args)
      command, steps = parse_command(args)
      Environment.load_file
      if Environment.postgres?
        require_relative 'postgres_migrate'
        migrations = files(app)
        raise "No SQL migrations in #{File.join(app, 'migrations')}" if migrations.empty? && command == :up

        # This CLI process uses the database URL instead of libpq service files.
        Environment.delete('PGSERVICE')
        return PostgresMigrate.run(Environment.database, migrations, command: command, steps: steps)
      end

      executable = File.join(app, 'build', 'server')
      raise 'Run facet build before facet migrate' unless File.executable?(executable)

      exec({ 'FACET_ENV_FILE' => nil }, executable, 'migrate', *args)
    end

    def self.parse_command(args)
      MigrationRunner.parse_command(args)
    end

    def self.files(app)
      directory = File.join(app, 'migrations')
      return [] unless Dir.exist?(directory)

      ups = {}
      downs = {}

      Dir.glob('*.sql', base: directory).sort.each do |filename|
        match = FILENAME_PATTERN.match(filename)
        raise "Invalid migration filename #{filename}; expected NUMBER_name.up.sql or NUMBER_name.down.sql" unless match

        version = match[1].to_i
        name = "#{match[1]}_#{match[2]}"
        path = File.join(directory, filename)

        if match[3] == 'up'
          raise "Duplicate migration version #{version}" if ups.key?(version)

          ups[version] = { version: version, name: name, up_path: path, down_path: nil }
        else
          raise "Duplicate down migration version #{version}" if downs.key?(version)

          downs[version] = { filename: filename, name: name, path: path }
        end
      end

      downs.each do |version, down|
        up = ups[version]
        raise "Orphan down migration #{down[:filename]}; missing matching .up.sql" unless up && up[:name] == down[:name]

        up[:down_path] = down[:path]
      end

      ups.values.sort_by { |entry| entry[:version] }
    end
  end
end
