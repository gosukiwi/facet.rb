# frozen_string_literal: true

require 'fileutils'
require 'net/http'
require 'tmpdir'
require 'securerandom'
require 'timeout'
require_relative 'javascript_pins'
require_relative 'facet/environment'
require_relative 'facet/base_path'
require_relative 'facet/dev_version'

module Facet
  # Runs the development server and rebuilds when app source changes.
  class Dev
    SERVER_START_TIMEOUT = 3
    SERVER_STOP_TIMEOUT = 1

    def initialize(app, port)
      @app = File.realpath(app)
      @javascript_config = File.join(@app, JavaScriptPins::PATH)
      @port = Integer(port)
      raise ArgumentError, 'port must be between 1 and 65535' unless (1..65_535).cover?(@port)
    end

    def snapshot
      files = {}
      build = generated_directory
      pending = [@app, __dir__]
      visited = {}
      until pending.empty?
        path = pending.pop
        begin
          stat = File.stat(path)
          if stat.directory?
            directory = File.realpath(path)
            next if directory == build || directory.start_with?(build + File::SEPARATOR)
            next if %w[.git node_modules].include?(File.basename(directory))

            files[path] = directory if path != directory
            next if visited[directory]

            visited[directory] = true
            pending.concat(Dir.children(directory).map { |name| File.join(directory, name) })
          elsif path == @javascript_config || %w[.rb .rbx .css .js .mjs .c].include?(File.extname(path)) ||
                %w[spin.toml spin.lock].include?(File.basename(path))
            files[path] = File.symlink?(path) ? [File.realpath(path), stat.mtime] : stat.mtime
          end
        rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES
          # The next poll picks up entries that move or become readable.
        end
      end
      files
    end

    def run
      build = File.join(@app, 'build')
      FileUtils.mkdir_p(build)
      workspace = Dir.mktmpdir('dev-', build)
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
      FileUtils.rm_rf(workspace) if workspace
    end

    def shutdown
      @stopping = true
    end

    private

    def generated_directory
      path = File.join(@app, 'build')
      File.realdirpath(path)
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES
      path
    end

    def rebuild(workspace)
      started = monotonic_time
      version = SecureRandom.hex(8)
      candidate = File.join(workspace, version)
      # Load build tooling afresh so edits to the compiler apply on the next save.
      program = 'Facet::Build.new(ARGV[0]).run(ARGV[1], dev_version: ARGV[2], cache: ARGV[3])'
      unless system(RbConfig.ruby, '-r', File.join(__dir__, 'build'), '-e', program, @app, candidate, version,
                    File.join(workspace, 'cache'))
        FileUtils.rm_rf(candidate)
        warn 'Build failed. Watching for changes.'
        return
      end
      return if @stopping

      begin
        environment = ENV.to_h
        Environment.load_file(environment)
        base_path = BasePath.parse(environment.fetch('FACET_BASE_PATH', '/'))
      rescue ArgumentError, EncodingError, SystemCallError => e
        FileUtils.rm_rf(candidate)
        warn "#{e.message}. Build failed. Watching for changes."
        return
      end
      stop_server
      unless start_server(candidate, base_path)
        FileUtils.rm_rf(candidate)
        return if @stopping

        if @active && start_server(@active, base_path)
          warn 'Server startup failed. Restored the previous build.'
        else
          warn 'Server startup failed. Watching for changes.'
        end
        return
      end
      FileUtils.rm_rf(@active) if @active
      @active = candidate
      warn format('Rebuilt in %.2fs', monotonic_time - started)
    end

    def start_server(build, base_path)
      @pid = Process.spawn({ 'FACET_BASE_PATH' => base_path }, File.join(build, 'server'), @port.to_s)
      version = File.basename(build)
      deadline = monotonic_time + SERVER_START_TIMEOUT
      until @stopping || monotonic_time >= deadline
        if Process.waitpid(@pid, Process::WNOHANG)
          @pid = nil
          return false
        end
        return true if server_ready?(version, base_path)

        sleep 0.05
      end
      stop_server
      false
    rescue SystemCallError => e
      warn e.message
      stop_server
      false
    end

    def server_ready?(version, base_path)
      http = Net::HTTP.new('127.0.0.1', @port, nil)
      response = Timeout.timeout(0.15) { http.get(DevVersion.path(base_path)) }
      response.code == '200' && response.body == version
    rescue SystemCallError, IOError, Net::HTTPBadResponse, Net::ProtocolError, Timeout::Error
      false
    end

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def stop_server
      return unless @pid

      Process.kill('TERM', @pid)
      begin
        Timeout.timeout(SERVER_STOP_TIMEOUT) { Process.wait(@pid) }
      rescue Timeout::Error
        Process.kill('KILL', @pid)
        Process.wait(@pid)
      end
    rescue Errno::ESRCH, Errno::ECHILD
      # The child has already exited.
    ensure
      @pid = nil
    end
  end
end
