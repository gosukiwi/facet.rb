# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'shellwords'
require 'tmpdir'

module Facet
  # Resolves the pinned Spinel tools, package flags, and SQLite link inputs.
  class BuildToolchain
    ROOT = File.expand_path('../..', __dir__)
    SPINEL_RELEASE = '2026.11.29'
    SPINEL_SOURCE_SHA256 = 'f596b6ffeac0dc0bca79830288774e0faa8102af7b8bb9723055ecb3c0647f8f'
    SPINEL_COMMIT = '355f03cb3c2b2fa2ce345dce8986419a0e8b815d'
    VERSION = "spinel #{SPINEL_RELEASE} (#{SPINEL_COMMIT[0, 8]})".freeze

    attr_reader :app, :spinel, :spinel_dir, :sdk

    def initialize(app, env)
      @app = app
      @spinel, @spin = tools(env)
      @spinel_dir = env['SPINEL_DIR'] ? File.realpath(env['SPINEL_DIR']) : File.dirname(File.realpath(@spinel))
      @sdk = File.expand_path(env.fetch('WASI_SDK', File.join(ROOT, 'libexec/wasi-sdk')))
      packaged = File.join(ROOT, 'libexec/sqlite')
      @sqlite_libdir = env['FACET_SQLITE_LIBDIR'] || (packaged if File.directory?(packaged))
    end

    def verify_toolchain
      version, status = Open3.capture2(@spinel, '--version')
      revision = version[/\Aspinel #{Regexp.escape(SPINEL_RELEASE)} \(([0-9a-f]{8,40})\)(?:\s|\z)/, 1]
      return if status.success? && revision && SPINEL_COMMIT.start_with?(revision)

      raise "Expected #{VERSION}, got #{version.strip}"
    end

    def command(*args)
      raise "Failed running #{args.find { |arg| arg.is_a?(String) }}" unless system(*args)
    end

    def package_flags
      manifest = File.join(@app, 'spin.toml')
      raise "Missing Spinel app manifest: #{manifest}" unless File.file?(manifest)

      output, status = Open3.capture2(@spin, 'flags', chdir: @app)
      raise "Could not resolve Spinel packages in #{@app}" unless status.success?

      parse_flags(output)
    end

    def with_sqlite_link_flags
      return yield [] unless @sqlite_libdir

      raise 'FACET_SQLITE_LIBDIR must name a directory containing libsqlite3.a' if @sqlite_libdir.empty?

      archive = File.expand_path('libsqlite3.a', @sqlite_libdir)
      raise "SQLite archive missing at #{archive}" unless File.file?(archive)

      archive = File.realpath(archive)
      # Give Spinel's shell command a controlled path containing only SQLite's archive.
      Dir.mktmpdir('facet-sqlite-', '/tmp') do |directory|
        File.symlink(archive, File.join(directory, 'libsqlite3.a'))
        yield ['--link', "-L#{directory}"]
      end
    end

    def runtime(packages)
      include_paths = include_flags(packages).each_slice(2).map(&:last)
      include_paths.find { |path| File.file?(File.join(path, 'facet/browser.rb')) } ||
        raise("The app's Facet package must provide facet/browser")
    end

    def include_flags(packages)
      packages.each_cons(2).select { |flag, _path| flag == '-I' }.flatten
    end

    private

    def tools(env)
      override = env['SPINEL_DIR']
      return [installed_command('spinel', env), installed_command('spin', env)] unless override

      directory = File.realpath(override)
      spin = File.join(directory, 'spin')
      spin = File.join(directory, 'bin', 'spin') unless File.executable?(spin)
      [File.join(directory, 'spinel'), spin]
    end

    def installed_command(name, env)
      directories = env.fetch('PATH', '').split(File::PATH_SEPARATOR, -1)
      candidates = directories.lazy.map { |directory| File.expand_path(name, directory.empty? ? '.' : directory) }
      path = candidates.find { |candidate| File.file?(candidate) && File.executable?(candidate) }
      raise "Install Spinel with #{name} on PATH or set SPINEL_DIR" unless path

      path
    end

    def parse_flags(output)
      # Pinned Spinel prints include and RBS paths without shell quoting.
      # Split at option boundaries so a path containing spaces stays one argument.
      output.chomp.split(/ (?=-I |--rbs |--link )/).flat_map do |option|
        flag, separator, argument = option.partition(' ')
        next flag if separator.empty?

        arguments = argument.start_with?("'") ? Shellwords.split(argument) : [argument]
        [flag, *arguments]
      end
    end
  end
end
