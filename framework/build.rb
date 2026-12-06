# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'open3'
require 'shellwords'
require 'tempfile'
require 'tmpdir'
require_relative 'build_routes'
require_relative 'build_client'

module Facet
  # Generates and compiles an app’s native server and browser assets.
  class Build
    ROOT = File.expand_path('..', __dir__)
    SPINEL_RELEASE = '2026.11.29'
    SPINEL_COMMIT = '355f03cb3c2b2fa2ce345dce8986419a0e8b815d'
    VERSION = "spinel #{SPINEL_RELEASE} (#{SPINEL_COMMIT[0, 8]})".freeze
    EXPORTS = %w[mount value request focus update unmount].map { |name| "FacetClient.#{name}" }.join(',')
    ARTIFACTS = %w[views generated assets server.rb server].freeze

    def initialize(app, env = ENV)
      @app = File.realpath(app)
      if (override = env['SPINEL_DIR'])
        @spinel_dir = File.realpath(override)
        @spinel = File.join(@spinel_dir, 'spinel')
        @spin = File.join(@spinel_dir, 'spin')
        @spin = File.join(@spinel_dir, 'bin', 'spin') unless File.executable?(@spin)
      else
        @spinel = installed_command('spinel', env)
        @spin = installed_command('spin', env)
        @spinel_dir = File.dirname(File.realpath(@spinel))
      end
      @sdk = File.expand_path(env.fetch('WASI_SDK', File.join(ROOT, 'libexec/wasi-sdk')))
      packaged_sqlite = File.join(ROOT, 'libexec/sqlite')
      @sqlite_libdir = env['FACET_SQLITE_LIBDIR'] || (packaged_sqlite if File.directory?(packaged_sqlite))
    end

    def run(output = File.join(@app, 'build'), dev_version: nil, cache: nil)
      verify_toolchain
      FileUtils.mkdir_p(output)
      output = File.realpath(output)
      # A sibling directory keeps generated relative imports valid after publication.
      Dir.mktmpdir('.facet-', File.dirname(output)) do |stage|
        compile(stage, output, dev_version, cache)
        File.open(output) do |lock|
          raise "Could not lock build directory #{output}" unless lock.flock(File::LOCK_EX)

          # Finish publishing or rolling back before acting on INT or TERM.
          Thread.handle_interrupt(SignalException => :never) { publish(stage, output) }
        end
      end
    end

    def compile_operation_test(source, executable)
      verify_toolchain
      with_sqlite_link_flags do |sqlite|
        command(@spinel, '-O1', *sqlite, *package_flags, '-I', @app, source, '-o', executable)
      end
    end

    def facet_runtime
      resolve_facet_runtime(package_flags)
    end

    def build_browser(output, components)
      verify_toolchain
      compile_browser(output, components, package_flags)
    end

    private

    def verify_toolchain
      version, status = Open3.capture2(@spinel, '--version')
      revision = version[/\Aspinel #{Regexp.escape(SPINEL_RELEASE)} \(([0-9a-f]{8,40})\)(?:\s|\z)/, 1]
      return if status.success? && revision && SPINEL_COMMIT.start_with?(revision)

      raise "Expected #{VERSION}, got #{version.strip}"
    end

    def installed_command(name, env)
      path = env.fetch('PATH', '').split(File::PATH_SEPARATOR, -1).lazy.map do |directory|
        File.expand_path(name, directory.empty? ? '.' : directory)
      end.find { |candidate| File.file?(candidate) && File.executable?(candidate) }
      raise "Install Spinel with #{name} on PATH or set SPINEL_DIR" unless path

      path
    end

    def publish(stage, output)
      previous = Dir.mktmpdir('.facet-previous-', File.dirname(output))
      moves = []
      move = lambda do |source, target|
        File.rename(source, target)
        moves << [target, source]
      end

      ARTIFACTS.each do |name|
        source = File.join(stage, name)
        target = File.join(output, name)
        move.call(target, File.join(previous, name)) if File.exist?(target) || File.symlink?(target)
        move.call(source, target) if File.exist?(source)
      end
    rescue SystemCallError => e
      begin
        moves&.reverse_each { |source, target| File.rename(source, target) }
      rescue SystemCallError => restore_error
        raise "#{e.message}\nCould not restore prior build from #{previous}: #{restore_error.message}"
      end
      FileUtils.rm_rf(previous) if previous
      raise
    else
      FileUtils.rm_rf(previous)
    end

    def command(*args)
      raise "Failed running #{args.find { |arg| arg.is_a?(String) }}" unless system(*args)
    end

    def package_flags
      manifest = File.join(@app, 'spin.toml')
      raise "Missing Spinel app manifest: #{manifest}" unless File.file?(manifest)

      output, status = Open3.capture2(@spin, 'flags', chdir: @app)
      raise "Could not resolve Spinel packages in #{@app}" unless status.success?

      # Pinned Spinel prints include and RBS paths without shell quoting.
      # Split at option boundaries so a path containing spaces stays one argument.
      output.chomp.split(/ (?=-I |--rbs |--link )/).flat_map do |option|
        flag, separator, argument = option.partition(' ')
        next flag if separator.empty?

        arguments = argument.start_with?("'") ? Shellwords.split(argument) : [argument]
        [flag, *arguments]
      end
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

    def compile(stage, output, dev_version, cache)
      components = BuildRoutes.new(@app, stage, output, dev_version).run
      packages = package_flags
      flags = dev_version ? %w[--incremental --no-line-map -O0] : []
      environment = cache ? { 'SPINEL_CACHE_DIR' => File.join(cache, 'native') } : {}
      with_sqlite_link_flags do |sqlite|
        command(environment, @spinel, *flags, *sqlite, *packages, File.join(stage, 'server.rb'), '-o',
                File.join(stage, 'server'))
      end
      raise 'Spinel did not write the server executable' unless File.file?(File.join(stage, 'server'))

      compile_browser(stage, components, packages, cache)
    end

    def compile_browser(stage, components, packages, cache = nil)
      assets = File.join(stage, 'assets')
      copy_app_adapters(assets)
      return if components.empty?

      # Spin's link flags contain native objects. WASI only shares the Ruby load paths.
      includes = packages.each_cons(2).select { |flag, _path| flag == '-I' }.flatten
      runtime = resolve_facet_runtime(includes)

      browser = File.join(runtime, 'browser')
      copy_browser_assets(browser, assets)
      raise 'Set WASI_SDK to the WASI SDK 34 directory' unless File.executable?(File.join(@sdk, 'bin/clang'))

      host = File.join(browser, 'host.c')
      components.each { |component| compile_client(stage, component, includes, host, cache) }
    end

    def resolve_facet_runtime(packages)
      includes = packages.each_cons(2).select { |flag, _path| flag == '-I' }.map(&:last)
      includes.find { |path| File.file?(File.join(path, 'facet/browser.rb')) } ||
        raise("The app's Facet package must provide facet/browser")
    end

    def copy_app_adapters(assets)
      directory = File.join(@app, 'assets/adapters')
      files = Dir.glob('*.js', base: directory).select do |name|
        name.match?(/\A[a-z][a-z0-9_]*\.js\z/) && File.file?(File.join(directory, name))
      end
      return if files.empty?

      target = File.join(assets, 'adapters')
      FileUtils.mkdir_p(target)
      files.each { |name| FileUtils.cp(File.join(directory, name), target) }
    end

    def copy_browser_assets(browser, assets)
      vendor = File.join(browser, 'vendor')
      shim = File.join(vendor, 'wasi')
      morphdom = File.join(vendor, 'morphdom.js')
      unless File.directory?(vendor)
        modules = File.expand_path('../../node_modules', browser)
        shim = File.join(modules, '@bjorn3/browser_wasi_shim/dist')
        morphdom = File.join(modules, 'morphdom/dist/morphdom-esm.js')
      end
      raise 'Missing browser assets in the declared Facet package. Run npm ci for a source checkout.' unless File.file?(File.join(
                                                                                                                          shim, 'index.js'
                                                                                                                        )) && File.file?(morphdom)

      FileUtils.mkdir_p([File.join(assets, 'client'), File.join(assets, 'wasi')])
      %w[enhanced_form.mjs component_request.mjs focus_ref.mjs javascript_adapters.mjs
         native_event.mjs].each do |script|
        FileUtils.cp(File.join(browser, script), assets)
      end
      FileUtils.cp(File.join(browser, 'runtime.js'), File.join(assets, 'facet.js'))
      FileUtils.cp(morphdom, File.join(assets, 'morphdom.js'))
      FileUtils.cp(Dir[File.join(shim, '*.js')], File.join(assets, 'wasi'))
    end

    def compile_client(stage, browser_component, includes, host, cache)
      name = browser_component.name
      directory = File.join(stage, 'generated/client', name)
      FileUtils.mkdir_p(directory)
      entry = File.join(directory, 'entry.rb')
      component = File.join(directory, 'component.c')
      BuildClient.write(browser_component, entry)
      flags = cache ? ['--no-line-map'] : []
      command(@spinel, *flags, *includes, '--strict-require', '--target=wasm32-wasi', '--exceptions=abort', '-c', '--ext-init',
              'facet_client', '--ext-entry', EXPORTS, entry, '-o', component)
      packages = File.read(component).scan(%r{^/\* SPINEL_LINK_OBJ: (packages/[^ ]+)\.o \*/$}).flatten
      objects = packages.map { |package| File.join(@spinel_dir, "#{package}_wasi_noexc.o") }
      lib = File.join(@spinel_dir, 'lib')
      wasm = File.join(stage, "assets/client/#{name}.wasm")
      runtime = File.join(lib, 'wasm32-wasi/libspinel_rt_noexc.a')
      if cache
        # Spinel has already resolved transitive Ruby imports into this C/header pair.
        inputs = [component, File.join(directory, 'component.h'), host, __FILE__, runtime, *objects]
        key = Digest::SHA256.hexdigest(inputs.map { |path| Digest::SHA256.file(path).hexdigest }.join)
        cached = File.join(cache, 'wasm', name)
        if File.file?(cached)
          File.open(cached, 'rb') do |artifact|
            if artifact.read(key.bytesize) == key
              IO.copy_stream(artifact, wasm)
              return
            end
          end
        end
      end
      command(File.join(@sdk, 'bin/clang'), '-O2', '-mexec-model=reactor', '-DSP_EXC_ABORT',
              *%w[SIGNAL PROCESS_CLOCKS GETPID MMAN].map { |flag| "-D_WASI_EMULATED_#{flag}" },
              "-I#{directory}", '-isystem', lib, '-isystem', File.join(lib, 'wasi'), component,
              host, *objects, runtime,
              *%w[signal process-clocks getpid mman].map { |flag| "-lwasi-emulated-#{flag}" },
              '-Wl,-z,stack-size=1048576', '-o', wasm)
      return unless cached

      cache_directory = File.dirname(cached)
      FileUtils.mkdir_p(cache_directory)
      # Store the key and output together so readers see one complete artifact.
      Tempfile.create('wasm-', cache_directory, binmode: true) do |artifact|
        artifact.write(key)
        IO.copy_stream(wasm, artifact)
        artifact.close
        File.rename(artifact.path, cached)
      end
    end
  end
end
