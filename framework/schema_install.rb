# frozen_string_literal: true

require 'fileutils'
require 'tempfile'
require_relative 'build'
require_relative 'facet/environment'
require_relative 'migrate'

module Facet
  # Adds a framework schema to an app’s migrations.
  class SchemaInstall
    SCHEMAS = {
      sessions: { name: 'sessions', label: 'Sessions', path: 'session', command: 'sessions',
                  next: 'Next: facet build, facet migrate' },
      rate_limits: { name: 'rate_limits', label: 'Rate limits', path: 'rate_limit', command: 'rate-limits',
                     next: 'Next: facet build, facet migrate' },
      jobs: { name: 'background_jobs', label: 'Background jobs', path: 'jobs', command: 'jobs',
              next: 'Next: facet build, facet migrate, ./build/server worker' },
      cache: { name: 'facet_cache', label: 'Cache', path: 'cache', command: 'cache',
               next: 'Next: facet build, facet migrate' }
    }.freeze

    def initialize(app, schema, env: Environment.new)
      @app = File.realpath(app)
      @schema = SCHEMAS.fetch(schema)
      @env = env
    end

    def run
      File.open(@app) do |lock|
        raise "Could not lock app directory #{@app}" unless lock.flock(File::LOCK_EX)

        install
      end
    end

    private

    def install
      Environment.load_file(@env)
      dialect = @env.postgres? ? 'postgresql' : 'sqlite'
      directory = File.join(@app, 'migrations')
      prefix = migration_prefix(directory)
      targets = %w[up down].map { |direction| File.join(directory, "#{prefix}.#{direction}.sql") }
      publish(targets, schema_contents(dialect), directory)
      targets.each { |path| puts path.delete_prefix("#{@app}/") }
      puts @schema[:next]
    end

    def migration_prefix(directory)
      bases_up = matching_migrations(directory, 'up')
      bases_down = matching_migrations(directory, 'down')
      (bases_up + bases_down).each { |path| check_migration(path) }
      check_names(bases_up, bases_down)
      return File.basename(bases_up.first, '.up.sql') unless bases_up.empty?

      migrations = Migrate.files(@app)
      format("%03d_#{@schema[:name]}", (migrations.last&.dig(:version) || 0) + 1)
    end

    def matching_migrations(directory, direction)
      Dir.glob("[0-9]*_#{@schema[:name]}.#{direction}.sql", base: directory).map { |name| File.join(directory, name) }
    end

    def check_migration(path)
      raise "#{@schema[:label]} migration is not a regular file: #{path}" unless File.file?(path)
      return unless File.zero?(path)

      raise "#{@schema[:label]} migration is empty: #{path}; repair or remove it before installing"
    end

    def check_names(bases_up, bases_down)
      return if bases_up.size <= 1 && bases_down.size <= 1 &&
                (bases_up.any? || bases_down.empty?) && matching_down?(bases_up.first, bases_down)

      raise "Conflicting #{@schema[:label].downcase} migrations; reconcile migrations before running " \
            "facet schema install #{@schema[:command]}"
    end

    def matching_down?(base_up, bases_down)
      base_up.nil? || bases_down.all? { |path| File.basename(path, '.down.sql') == File.basename(base_up, '.up.sql') }
    end

    def schema_contents(dialect)
      runtime = Build.new(@app, @env).facet_runtime
      templates = %w[up down].map do |direction|
        File.join(runtime, "facet/#{@schema[:path]}/schema/#{dialect}.#{direction}.sql")
      end
      missing = templates.reject { |path| File.file?(path) }
      unless missing.empty?
        raise "Missing #{@schema[:label].downcase} schema in resolved Facet runtime: #{missing.join(', ')}"
      end

      templates.map { |path| File.binread(path) }
    end

    def publish(targets, contents, directory)
      created = []
      FileUtils.mkdir_p(directory)
      targets.zip(contents).each { |path, content| write_new(path, content, created) unless File.exist?(path) }
      complete = true
    ensure
      rollback(created) unless complete
    end

    def write_new(path, content, created)
      Tempfile.create(".facet-#{@schema[:path]}-", File.dirname(path)) do |file|
        file.binmode
        file.chmod(0o666 & ~File.umask)
        file.write(content)
        file.flush
        link_tempfile(file, path, created)
      end
    end

    def link_tempfile(file, path, created)
      inode = file.stat.ino
      Thread.handle_interrupt(Exception => :never) do
        File.link(file.path, path)
        created << [path, inode]
      end
    end

    def rollback(created)
      created.reverse_each do |path, inode|
        File.unlink(path) if File.exist?(path) && File.stat(path).ino == inode
      end
    end
  end
end
