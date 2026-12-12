# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require 'securerandom'
require_relative 'javascript_pins'
require_relative 'facet/environment'
require_relative 'facet/base_path'
require_relative 'dev_snapshot'
require_relative 'dev_server'

module Facet
  # Runs the development server and rebuilds when app source changes.
  class Dev
    def initialize(app, port, env: Environment.new)
      @app = File.realpath(app)
      @javascript_config = File.join(@app, JavaScriptPins::PATH)
      @port = Integer(port)
      raise ArgumentError, 'port must be between 1 and 65535' unless (1..65_535).cover?(@port)

      @env = env
      @server = DevServer.new(@port)
    end

    def snapshot
      Snapshot.new(@app, __dir__, @javascript_config).files
    end

    def run
      build = File.join(@app, 'build')
      FileUtils.mkdir_p(build)
      workspace = Dir.mktmpdir('dev-', build)
      watch(workspace)
      nil
    ensure
      stop_server
      FileUtils.rm_rf(workspace) if workspace
    end

    def shutdown
      @stopping = true
    end

    private

    def watch(workspace)
      dirty = true
      snapshots.each_cons(2) do |previous, current|
        if current != previous
          dirty = true
        elsif dirty
          rebuild(workspace)
          dirty = false
        end
      end
    end

    def snapshots
      Enumerator.new do |frames|
        until @stopping
          frames << snapshot
          sleep 0.15
        end
      end
    end

    def rebuild(workspace)
      started = monotonic_time
      version = SecureRandom.hex(8)
      candidate = File.join(workspace, version)
      return unless compile(workspace, candidate, version) && !@stopping

      base_path = candidate_base_path(candidate)
      return unless base_path

      restart(candidate, base_path, started)
    end

    def compile(workspace, candidate, version)
      # Load build tooling afresh so edits to the compiler apply on the next save.
      program = 'Facet::Build.new(ARGV[0]).run(ARGV[1], dev_version: ARGV[2], cache: ARGV[3])'
      return true if system(@env.to_h, RbConfig.ruby, '-r', File.join(__dir__, 'build'), '-e', program, @app,
                            candidate, version, File.join(workspace, 'cache'))

      FileUtils.rm_rf(candidate)
      warn 'Build failed. Watching for changes.'
      false
    end

    def candidate_base_path(candidate)
      environment = @env.to_h
      Environment.load_file(environment)
      BasePath.parse(environment.fetch('FACET_BASE_PATH', '/'))
    rescue ArgumentError, EncodingError, SystemCallError => e
      FileUtils.rm_rf(candidate)
      warn "#{e.message}. Build failed. Watching for changes."
      nil
    end

    def restart(candidate, base_path, started)
      stop_server
      unless start_server(candidate, base_path)
        recover(candidate, base_path)
        return
      end

      FileUtils.rm_rf(@active) if @active
      @active = candidate
      warn format('Rebuilt in %.2fs', monotonic_time - started)
    end

    def recover(candidate, base_path)
      FileUtils.rm_rf(candidate)
      return if @stopping

      if @active && start_server(@active, base_path)
        warn 'Server startup failed. Restored the previous build.'
      else
        warn 'Server startup failed. Watching for changes.'
      end
    end

    def start_server(build, base_path)
      @server.start(build, base_path) { @stopping }
    end

    def stop_server
      @server&.stop
    end

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
