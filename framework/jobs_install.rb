require "fileutils"
require_relative "build"
require_relative "migrate"

module Facet
  class JobsInstall
    def initialize(app)
      @app = File.realpath(app)
    end

    def run
      File.open(@app) do |lock|
        raise "Could not lock app directory #{@app}" unless lock.flock(File::LOCK_EX)

        install
      end
    end

    private

    def install
      migrations = Migrate.files(@app)
      directory = File.join(@app, "migrations")
      overrides = File.join(directory, "postgresql")
      bases = migrations.map(&:last).select { |path| File.basename(path).match?(/\A\d+_background_jobs\.sql\z/) }
      existing_overrides = Dir.glob(File.join(overrides, "*_background_jobs.sql"))
      if bases.size > 1 || existing_overrides.size > 1 || (bases.empty? && !existing_overrides.empty?) ||
          (!bases.empty? && existing_overrides.any? { |path| File.basename(path) != File.basename(bases.first) })
        raise "Conflicting background jobs migrations; reconcile migrations and migrations/postgresql before running facet jobs install"
      end

      name = bases.empty? ? format("%03d_background_jobs.sql", (migrations.last&.first || 0) + 1) : File.basename(bases.first)
      targets = [File.join(directory, name), File.join(overrides, name)]
      runtime = Build.new(@app).facet_runtime
      templates = %w[sqlite postgresql].map { |dialect| File.join(runtime, "facet/jobs/schema/#{dialect}.sql") }
      missing = templates.reject { |path| File.file?(path) }
      raise "Missing background jobs schema in resolved Facet runtime: #{missing.join(', ')}" unless missing.empty?
      contents = templates.map { |path| File.binread(path) }
      created = []
      begin
        FileUtils.mkdir_p(overrides)
        targets.zip(contents).each do |path, content|
          next if File.exist?(path)

          File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o666) do |file|
            created << path
            file.write(content)
          end
        end
      rescue Exception
        created.reverse_each { |path| File.unlink(path) if File.exist?(path) }
        raise
      end
      targets.each { |path| puts path.delete_prefix("#{@app}/") }
      puts "Next: facet build, facet migrate, ./build/server worker"
    end
  end
end
