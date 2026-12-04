require "fileutils"
require "open3"
require "tmpdir"
require_relative "build_routes"

module RubyJSX
  class Build
    ROOT = File.expand_path("..", __dir__)
    VERSION = "spinel 2026.11.29 (355f03cb)"
    EXPORTS = %w[mount value update unmount].map { |name| "RubyJSXClient.#{name}" }.join(",")
    ARTIFACTS = %w[views generated assets server.rb client_views.list server].freeze

    def initialize(app, env = ENV)
      @app = File.realpath(app)
      @spinel_dir = File.expand_path(env.fetch("SPINEL_DIR"))
      @spinel = File.join(@spinel_dir, "spinel")
      @sdk = env["WASI_SDK"]
    end

    def run(output = File.join(@app, "build"), dev_version: nil)
      version, status = Open3.capture2(@spinel, "--version")
      raise "Expected #{VERSION}, got #{version.strip}" unless status.success? && version.start_with?(VERSION)
      FileUtils.mkdir_p(output)
      output = File.realpath(output)
      # A sibling directory keeps generated relative imports valid after publication.
      Dir.mktmpdir(".ruby-jsx-", File.dirname(output)) do |stage|
        compile(stage, output, dev_version)
        File.open(output) do |lock|
          raise "Could not lock build directory #{output}" unless lock.flock(File::LOCK_EX)

          # Finish publishing or rolling back before acting on INT or TERM.
          Thread.handle_interrupt(SignalException => :never) { publish(stage, output) }
        end
      end
    end

    private

    def publish(stage, output)
      previous = Dir.mktmpdir(".ruby-jsx-previous-", File.dirname(output))
      moves = []
      move = ->(source, target) do
        File.rename(source, target)
        moves << [target, source]
      end

      ARTIFACTS.each do |name|
        source = File.join(stage, name)
        target = File.join(output, name)
        move.call(target, File.join(previous, name)) if File.exist?(target) || File.symlink?(target)
        move.call(source, target) if File.exist?(source)
      end
    rescue SystemCallError => error
      begin
        moves&.reverse_each { |source, target| File.rename(source, target) }
      rescue SystemCallError => restore_error
        raise "#{error.message}\nCould not restore prior build from #{previous}: #{restore_error.message}"
      end
      FileUtils.rm_rf(previous) if previous
      raise
    else
      FileUtils.rm_rf(previous)
    end

    def command(*args)
      raise "Failed running #{args.first}" unless system(*args)
    end

    def compile(stage, output, dev_version)
      BuildRoutes.new(@app, stage, output, dev_version).run
      server = File.join(stage, "server")
      command(@spinel, "--strict-require", File.join(stage, "server.rb"), "-o", server)
      raise "Spinel did not write the server executable" unless File.file?(server)
      list = File.join(stage, "client_views.list")
      views = File.readlines(list, chomp: true)
      sources = Dir[File.join(@app, "client/*.client.rb")] + views
      return if sources.empty?

      raise "Set WASI_SDK to the WASI SDK 34 directory" unless @sdk
      shim = File.join(ROOT, "node_modules/@bjorn3/browser_wasi_shim/dist")
      raise "Run npm ci to install the WASI shim" unless File.directory?(shim)
      assets = File.join(stage, "assets")
      FileUtils.mkdir_p([File.join(assets, "client"), File.join(assets, "wasi")])
      sources.each { |source| compile_client(stage, source) }
      File.write(list, views.map { |path| path.sub(stage, output) + "\n" }.join)
      FileUtils.cp(File.join(__dir__, "browser/runtime.js"), File.join(assets, "ruby-jsx.js"))
      FileUtils.cp(File.join(ROOT, "node_modules/morphdom/dist/morphdom-esm.js"), File.join(assets, "morphdom.js"))
      FileUtils.cp(Dir[File.join(shim, "*.js")], File.join(assets, "wasi"))
    end

    def compile_client(stage, source)
      match = /\A([a-z][a-z0-9_]*)\.client\.rb(\.browser\.rb)?\z/.match(File.basename(source))
      raise "Invalid client component filename: #{source}" unless match
      name = match[1]
      directory = File.join(stage, "generated/client", name)
      FileUtils.mkdir_p(directory)
      entry = File.join(directory, "entry.rb")
      component = File.join(directory, "component.c")
      command(RbConfig.ruby, File.join(__dir__, "build_client.rb"), source, entry, match[2] ? "label" : "value")
      command(@spinel, "--strict-require", "--target=wasm32-wasi", "--exceptions=abort", "-c", "--ext-init",
              "ruby_jsx_client", "--ext-entry", EXPORTS, entry, "-o", component)
      packages = File.read(component).scan(%r{^/\* SPINEL_LINK_OBJ: (packages/[^ ]+)\.o \*/$}).flatten
      objects = packages.map { |package| File.join(@spinel_dir, "#{package}_wasi_noexc.o") }
      lib = File.join(@spinel_dir, "lib")
      command(File.join(@sdk, "bin/clang"), "-O2", "-mexec-model=reactor", "-DSP_EXC_ABORT",
              *%w[SIGNAL PROCESS_CLOCKS GETPID MMAN].map { |flag| "-D_WASI_EMULATED_#{flag}" },
              "-I#{directory}", "-isystem", lib, "-isystem", File.join(lib, "wasi"), component,
              File.join(__dir__, "browser/host.c"), *objects, File.join(lib, "wasm32-wasi/libspinel_rt_noexc.a"),
              *%w[signal process-clocks getpid mman].map { |flag| "-lwasi-emulated-#{flag}" },
              "-Wl,-z,stack-size=1048576", "-o", File.join(stage, "assets/client/#{name}.wasm"))
    end
  end
end
