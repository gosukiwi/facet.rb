# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative 'build/routes'
require_relative 'build/toolchain'
require_relative 'build/browser'
require_relative 'build/publication'
require_relative 'facet/environment'

module Facet
  # Generates and compiles an app’s native server and browser assets.
  class Build
    VERSION = BuildToolchain::VERSION

    def initialize(app, env = Facet::Environment.new)
      @app = File.realpath(app)
      @toolchain = BuildToolchain.new(@app, env)
    end

    def run(output = File.join(@app, 'build'), dev_version: nil, cache: nil)
      @toolchain.verify_toolchain
      FileUtils.mkdir_p(output)
      output = File.realpath(output)
      # A sibling directory keeps generated relative imports valid after publication.
      Dir.mktmpdir('.facet-', File.dirname(output)) do |stage|
        compile(stage, output, dev_version, cache)
        BuildPublication.new(stage, output).run
      end
    end

    def compile_operation_test(source, executable)
      @toolchain.verify_toolchain
      @toolchain.with_sqlite_link_flags do |sqlite|
        @toolchain.command(@toolchain.spinel, '-O1', *sqlite, *@toolchain.package_flags, '-I', @app, source,
                           '-o', executable)
      end
    end

    def facet_runtime
      @toolchain.runtime(@toolchain.package_flags)
    end

    def build_browser(output, components)
      @toolchain.verify_toolchain
      BuildBrowser.new(@toolchain, output, @toolchain.package_flags).run(components)
    end

    private

    def compile(stage, output, dev_version, cache)
      components = BuildRoutes.new(@app, stage, output, dev_version).run
      packages = @toolchain.package_flags
      compile_server(stage, packages, dev_version, cache)
      BuildBrowser.new(@toolchain, stage, packages, cache: cache).run(components)
    end

    def compile_server(stage, packages, dev_version, cache)
      flags = dev_version ? %w[--incremental --no-line-map -O0] : []
      environment = cache ? { 'SPINEL_CACHE_DIR' => File.join(cache, 'native') } : {}
      executable = File.join(stage, 'server')
      @toolchain.with_sqlite_link_flags do |sqlite|
        @toolchain.command(environment, @toolchain.spinel, *flags, *sqlite, *packages, File.join(stage, 'server.rb'),
                           '-o', executable)
      end
      raise 'Spinel did not write the server executable' unless File.file?(executable)
    end
  end
end
