# frozen_string_literal: true

require_relative 'facet/environment'
require_relative 'facet/migration_runner'

module Facet
  # Discovers migrations/ files and delegates app migrations to build/server migrate.
  module Migrate
    FILENAME_PATTERN = /\A(\d+)_([\w-]+)\.(up|down)\.sql\z/

    def self.run(app, args, env: Environment.new)
      MigrationRunner.parse_command(args)
      Environment.load_file(env)

      executable = File.join(app, 'build', 'server')
      raise 'Run facet build before facet migrate' unless File.executable?(executable)

      exec(env.to_h.merge('FACET_ENV_FILE' => nil), executable, 'migrate', *args)
    end

    def self.files(app)
      directory = File.join(app, 'migrations')
      return [] unless Dir.exist?(directory)

      ups, downs = collect_migration_files(directory)
      attach_down_migrations(ups, downs)
      ups.values.sort_by { |entry| entry[:version] }
    end

    def self.collect_migration_files(directory)
      ups = {}
      downs = {}
      Dir.glob('*.sql', base: directory).sort.each do |filename|
        register_migration_file(directory, filename, ups, downs)
      end
      [ups, downs]
    end
    private_class_method :collect_migration_files

    def self.register_migration_file(directory, filename, ups, downs)
      version, name, direction, path = parse_filename(directory, filename)
      if direction == 'up'
        raise "Duplicate migration version #{version}" if ups.key?(version)

        ups[version] = { version: version, name: name, up_path: path, down_path: nil }
      else
        raise "Duplicate down migration version #{version}" if downs.key?(version)

        downs[version] = { filename: filename, name: name, path: path }
      end
    end
    private_class_method :register_migration_file

    def self.parse_filename(directory, filename)
      match = FILENAME_PATTERN.match(filename)
      raise "Invalid migration filename #{filename}; expected NUMBER_name.up.sql or NUMBER_name.down.sql" unless match

      [match[1].to_i, "#{match[1]}_#{match[2]}", match[3], File.join(directory, filename)]
    end
    private_class_method :parse_filename

    def self.attach_down_migrations(ups, downs)
      downs.each do |version, down|
        up = ups[version]
        raise "Orphan down migration #{down[:filename]}; missing matching .up.sql" unless up && up[:name] == down[:name]

        up[:down_path] = down[:path]
      end
    end
    private_class_method :attach_down_migrations
  end
end
