require "fileutils"
require "tempfile"
require_relative "build"
require_relative "migrate"

module Facet
  class SchemaInstall
    SCHEMAS = {
      jobs: { name: "background_jobs", label: "Background jobs", path: "jobs", next: "Next: facet build, facet migrate, ./build/server worker" },
      cache: { name: "facet_cache", label: "Cache", path: "cache", next: "Next: facet build, facet migrate" }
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
      directory = File.join(@app, "migrations")
      overrides = File.join(directory, "postgresql")
      bases = Dir.glob("[0-9]*_#{@schema[:name]}.sql", base: directory).map { |name| File.join(directory, name) }
      existing_overrides = Dir.glob("*_#{@schema[:name]}.sql", base: overrides).map { |name| File.join(overrides, name) }
      (bases + existing_overrides).each do |path|
        raise "#{@schema[:label]} migration is not a regular file: #{path}" unless File.file?(path)
        raise "#{@schema[:label]} migration is empty: #{path}; repair or remove it before installing" if File.zero?(path)
      end
      migrations = Migrate.files(@app)
      if bases.size > 1 || existing_overrides.size > 1 || (bases.empty? && !existing_overrides.empty?) ||
          (!bases.empty? && existing_overrides.any? { |path| File.basename(path) != File.basename(bases.first) })
        raise "Conflicting #{@schema[:label].downcase} migrations; reconcile migrations and migrations/postgresql before running facet #{@schema[:path]} install"
      end

      name = bases.empty? ? format("%03d_#{@schema[:name]}.sql", (migrations.last&.first || 0) + 1) : File.basename(bases.first)
      targets = [File.join(directory, name), File.join(overrides, name)]
      runtime = Build.new(@app).facet_runtime
      templates = %w[sqlite postgresql].map { |dialect| File.join(runtime, "facet/#{@schema[:path]}/schema/#{dialect}.sql") }
      missing = templates.reject { |path| File.file?(path) }
      raise "Missing #{@schema[:label].downcase} schema in resolved Facet runtime: #{missing.join(', ')}" unless missing.empty?
      contents = templates.map { |path| File.binread(path) }
      created = []
      begin
        FileUtils.mkdir_p(overrides)
        targets.zip(contents).each do |path, content|
          next if File.exist?(path)

          Tempfile.create(".facet-#{@schema[:path]}-", File.dirname(path)) do |file|
            file.binmode
            file.chmod(0o666 & ~File.umask)
            file.write(content)
            file.flush
            inode = file.stat.ino
            Thread.handle_interrupt(Exception => :never) do
              File.link(file.path, path)
              created << [path, inode]
            end
          end
        end
      rescue Exception
        created.reverse_each do |path, inode|
          File.unlink(path) if File.exist?(path) && File.stat(path).ino == inode
        end
        raise
      end
      targets.each { |path| puts path.delete_prefix("#{@app}/") }
      puts @schema[:next]
    end
  end
end
