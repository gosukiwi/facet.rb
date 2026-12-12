# frozen_string_literal: true

require 'timeout'
require_relative 'build'
require_relative 'facet/environment'

module Facet
  # Starts an isolated native server for app route tests.
  class TestServer
    START_TIMEOUT = 10
    STOP_TIMEOUT = 1

    def initialize(app, workspace, env: Environment.new)
      @app = app
      @workspace = workspace
      @env = env
      @build = File.join(workspace, 'build')
      @database = File.join(workspace, 'app.sqlite3')
      @log = File.join(workspace, 'server.log')
    end

    def run
      Build.new(@app, @env).run(@build)
      env = @env.to_h.merge('FACET_ENV' => 'test', 'FACET_DATABASE' => @database, 'FACET_BASE_PATH' => '/',
                            'FACET_BIND' => nil, 'FACET_PORT' => nil, 'FACET_ORIGIN' => nil)
      executable = File.join(@build, 'server')
      raise 'Test database migration failed' unless system(env, executable, 'migrate', chdir: @app)

      @pid = Process.spawn(env, executable, '0', @database, chdir: @app, out: @log, err: %i[child out])
      yield wait_for_origin
    ensure
      stop
    end

    private

    def wait_for_origin
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + START_TIMEOUT
      loop do
        log = File.read(@log)
        ensure_running
        origin = log[%r{^Facet\.rb at (http://127\.0\.0\.1:\d+)$}, 1]
        return origin if origin

        check_startup_timeout(deadline, log)

        sleep 0.05
      end
    end

    def check_startup_timeout(deadline, log)
      return if Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline

      raise "Test server did not start within #{START_TIMEOUT} seconds\n#{log}"
    end

    def ensure_running
      return unless Process.waitpid(@pid, Process::WNOHANG)

      @pid = nil
      raise "Test server exited during startup\n#{File.read(@log)}"
    end

    def stop
      return unless @pid

      Process.kill('TERM', @pid)
      Timeout.timeout(STOP_TIMEOUT) { Process.waitpid(@pid) }
    rescue Timeout::Error
      Process.kill('KILL', @pid)
      Process.waitpid(@pid)
    rescue Errno::ESRCH
      Process.waitpid(@pid)
    ensure
      @pid = nil
    end
  end
end
