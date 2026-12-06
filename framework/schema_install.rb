# frozen_string_literal: true

require 'fileutils'
require 'tempfile'
require_relative 'build'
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

    def initialize(app, schema)
      @app = File.realpath(app)
      @schema = SCHEMAS.fetch(schema)
    end

    def run
      File.open(@app) do |lock|
        raise "Could not lock app directory #{@app}" unless lock.flock(File::LOCK_EX)

        install
      end
    end

    private

    def install
      directory = File.join(@app, 'migrations')
      overrides = File.join(directory, 'postgresql')
      name = migration_name(directory, overrides)
      targets = [File.join(directory, name), File.join(overrides, name)]
      contents = schema_contents
      publish(targets, contents, overrides)
      targets.each { |path| puts path.delete_prefix("#{@app}/") }
      puts @schema[:next]
    end

    def migration_name(directory, overrides)
      bases = matching_migrations(directory, '[0-9]*')
      existing_overrides = matching_migrations(overrides, '*')
      (bases + existing_overrides).each { |path| check_migration(path) }
      migrations = Migrate.files(@app)
      check_names(bases, existing_overrides)
      return File.basename(bases.first) unless bases.empty?

      format("%03d_#{@schema[:name]}.sql", (migrations.last&.first || 0) + 1)
    end

    def matching_migrations(directory, prefix)
      Dir.glob("#{prefix}_#{@schema[:name]}.sql", base: directory).map { |name| File.join(directory, name) }
    end

    def check_migration(path)
      raise "#{@schema[:label]} migration is not a regular file: #{path}" unless File.file?(path)
      return unless File.zero?(path)

      raise "#{@schema[:label]} migration is empty: #{path}; repair or remove it before installing"
    end

    def check_names(bases, overrides)
      return if bases.size <= 1 && overrides.size <= 1 && matching_override?(bases.first, overrides.first)

      raise "Conflicting #{@schema[:label].downcase} migrations; reconcile migrations and " \
            "migrations/postgresql before running facet schema install #{@schema[:command]}"
    end

    def matching_override?(base, override)
      !override || (base && File.basename(base) == File.basename(override))
    end

    def schema_contents
      runtime = Build.new(@app).facet_runtime
      templates = %w[sqlite postgresql].map do |dialect|
        File.join(runtime, "facet/#{@schema[:path]}/schema/#{dialect}.sql")
      end
      missing = templates.reject { |path| File.file?(path) }
      unless missing.empty?
        raise "Missing #{@schema[:label].downcase} schema in resolved Facet runtime: #{missing.join(', ')}"
      end

      templates.map { |path| File.binread(path) }
    end

    def publish(targets, contents, overrides)
      created = []
      FileUtils.mkdir_p(overrides)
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
