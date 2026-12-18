# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'tempfile'
require_relative 'client'

module Facet
  # Compiles the Ruby client components into WASI binaries and publishes their assets.
  class BuildBrowser
    EXPORTS = %w[mount value request focus js update unmount]
              .map { |name| "FacetClient.#{name}" }.join(',').freeze
    EMULATION = %w[SIGNAL PROCESS_CLOCKS GETPID MMAN].map { |flag| "-D_WASI_EMULATED_#{flag}" }.freeze
    LINK_LIBRARIES = %w[signal process-clocks getpid mman].map { |flag| "-lwasi-emulated-#{flag}" }.freeze

    def initialize(toolchain, stage, packages, cache: nil)
      @toolchain = toolchain
      @stage = stage
      @assets = File.join(stage, 'assets')
      @cache = cache
      @includes = toolchain.include_flags(packages) # Native link flags never pass to WASI.
      @lib = File.join(toolchain.spinel_dir, 'lib')
      @clang = File.join(toolchain.sdk, 'bin/clang')
    end

    def run(components)
      copy_app_adapters(@assets)
      return if components.empty?

      browser = File.join(@toolchain.runtime(@includes), 'browser')
      copy_assets(browser)
      raise 'Set WASI_SDK to the WASI SDK 34 directory' unless File.executable?(@clang)

      host = File.join(browser, 'host.c')
      components.each { |component| compile_component(component, host) }
    end

    def compile_component(browser_component, host)
      name = browser_component.name
      directory = File.join(@stage, 'generated/client', name)
      component = emit_c(browser_component, directory)
      objects = link_objects(component)
      wasm = File.join(@assets, "client/#{name}.wasm")
      runtime = File.join(@lib, 'wasm32-wasi/libspinel_rt_noexc.a')
      cache = wasm_cache(name, component, host, runtime, objects)
      return if cache&.restore(wasm)

      link(component, host, runtime, objects, wasm)
      cache&.store(wasm)
    end

    private

    def wasm_cache(name, component, host, runtime, objects)
      return unless @cache

      # Spinel has already resolved transitive Ruby imports into this C/header pair.
      inputs = [component, component.sub(/\.c\z/, '.h'), host, __FILE__, runtime, *objects]
      key = Digest::SHA256.hexdigest(inputs.map { |path| Digest::SHA256.file(path).hexdigest }.join)
      Cache.new(File.join(@cache, 'wasm', name), key)
    end

    def emit_c(browser_component, directory)
      FileUtils.mkdir_p(directory)
      entry = File.join(directory, 'entry.rb')
      component = File.join(directory, 'component.c')
      BuildClient.write(browser_component, entry)
      flags = @cache ? ['--no-line-map'] : []
      @toolchain.command(@toolchain.spinel, *flags, *@includes, '--strict-require', '--target=wasm32-wasi',
                         '--exceptions=abort', '-c', '--ext-init', 'facet_client', '--ext-entry', EXPORTS,
                         entry, '-o', component)
      component
    end

    def link_objects(component)
      packages = File.read(component).scan(%r{^/\* SPINEL_LINK_OBJ: (packages/[^ ]+)\.o \*/$}).flatten
      packages.map { |package| File.join(@toolchain.spinel_dir, "#{package}_wasi_noexc.o") }
    end

    def link(component, host, runtime, objects, wasm)
      directory = File.dirname(component)
      @toolchain.command(@clang, '-O2', '-mexec-model=reactor', '-DSP_EXC_ABORT', *EMULATION,
                         "-I#{directory}", '-isystem', @lib, '-isystem', File.join(@lib, 'wasi'),
                         component, host, *objects, runtime, *LINK_LIBRARIES,
                         '-Wl,-z,stack-size=1048576', '-o', wasm)
    end

    def copy_app_adapters(assets)
      directory = File.join(@toolchain.app, 'assets/adapters')
      files = Dir.glob('*.js', base: directory).select do |name|
        name.match?(/\A[a-z][a-z0-9_]*\.js\z/) && File.file?(File.join(directory, name))
      end
      return if files.empty?

      target = File.join(assets, 'adapters')
      FileUtils.mkdir_p(target)
      files.each { |name| FileUtils.cp(File.join(directory, name), target) }
    end

    def copy_assets(browser)
      shim, morphdom = vendor_paths(browser)
      unless File.file?(File.join(shim, 'index.js')) && File.file?(morphdom)
        raise 'Missing browser assets in the declared Facet package. Run npm ci for a source checkout.'
      end

      FileUtils.mkdir_p([File.join(@assets, 'client'), File.join(@assets, 'wasi')])
      copy_runtime_scripts(browser)
      FileUtils.cp(morphdom, File.join(@assets, 'morphdom.js'))
      FileUtils.cp(Dir[File.join(shim, '*.js')], File.join(@assets, 'wasi'))
    end

    def copy_runtime_scripts(browser)
      scripts = %w[enhanced_form.mjs component_request.mjs focus_ref.mjs javascript_adapters.mjs native_event.mjs
                   js_interop.mjs client_tree.mjs dom.mjs dom_keys.mjs range_patch.mjs ownership.mjs portal.mjs
                   portal_target.mjs portal_content.mjs portal_runtime.mjs stderr.mjs]
      scripts.each { |script| FileUtils.cp(File.join(browser, script), @assets) }
      FileUtils.cp(File.join(browser, 'runtime.js'), File.join(@assets, 'facet.js'))
    end

    def vendor_paths(browser)
      vendor = File.join(browser, 'vendor')
      return [File.join(vendor, 'wasi'), File.join(vendor, 'morphdom.js')] if File.directory?(vendor)

      modules = File.expand_path('../../node_modules', browser)
      [File.join(modules, '@bjorn3/browser_wasi_shim/dist'), File.join(modules, 'morphdom/dist/morphdom-esm.js')]
    end

    # Keeps only the latest successfully linked binary for a component.
    class Cache
      def initialize(path, key)
        @path = path
        @key = key
      end

      def restore(wasm)
        return false unless File.file?(@path)

        File.open(@path, 'rb') do |artifact|
          next false unless artifact.read(@key.bytesize) == @key

          IO.copy_stream(artifact, wasm)
          true
        end
      end

      def store(wasm)
        directory = File.dirname(@path)
        FileUtils.mkdir_p(directory)
        # Store the key and output together so readers see one complete artifact.
        Tempfile.create('wasm-', directory, binmode: true) do |artifact|
          artifact.write(@key)
          IO.copy_stream(wasm, artifact)
          artifact.close
          File.rename(artifact.path, @path)
        end
      end
    end
    private_constant :Cache
  end
end
