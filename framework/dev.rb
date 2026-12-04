require "find"
require "fileutils"
require "tmpdir"
require "securerandom"

module RubyJSX
  class Dev
    def initialize(app, port, args)
      @app = File.realpath(app)
      @port = Integer(port)
      raise ArgumentError, "port must be between 1 and 65535" unless (1..65_535).cover?(@port)
      @args = args
    end

    def snapshot
      files = {}
      [@app, __dir__].each do |root|
        Find.find(root) do |path|
          if File.directory?(path)
            Find.prune if path != root && (File.basename(path).start_with?(".") || %w[build node_modules].include?(File.basename(path)))
          elsif %w[.rb .rbx .js .c].include?(File.extname(path))
            begin
              files[path] = File.stat(path).mtime
            rescue Errno::ENOENT
              # A source can disappear, or be a dangling symlink.
            end
          end
        end
      end
      files
    rescue Errno::ENOENT
      retry
    end

    def run
      build = File.join(@app, "build")
      FileUtils.mkdir_p(build)
      Dir.mktmpdir("dev-", build) do |workspace|
        previous = nil
        dirty = true
        until @stopping
          current = snapshot
          if current != previous
            previous = current
            dirty = true
          elsif dirty
            rebuild(workspace)
            dirty = false
          end
          sleep 0.15
        end
      ensure
        stop_server
      end
    end

    def shutdown
      @stopping = true
    end

    private

    def rebuild(workspace)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      version = SecureRandom.hex(8)
      candidate = File.join(workspace, version)
      # Load build tooling afresh so edits to the compiler apply on the next save.
      program = 'RubyJSX::Build.new(ARGV[0]).run(ARGV[1], dev_version: ARGV[2])'
      unless system(RbConfig.ruby, "-r", File.join(__dir__, "build"), "-e", program, @app, candidate, version)
        FileUtils.rm_rf(candidate)
        warn "Build failed. Watching for changes."
        return
      end
      return if @stopping
      stop_server
      @pid = Process.spawn(File.join(candidate, "server"), @port.to_s, *@args)
      FileUtils.rm_rf(@active) if @active
      @active = candidate
      warn format("Rebuilt in %.2fs", Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
    end

    def stop_server
      return unless @pid
      Process.kill("TERM", @pid)
      Process.wait(@pid)
    rescue Errno::ESRCH, Errno::ECHILD
      # The child has already exited.
    ensure
      @pid = nil
    end
  end
end
