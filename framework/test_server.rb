# frozen_string_literal: true

require 'timeout'
require 'tmpdir'
require_relative 'browser_session'
require_relative 'build'
require_relative 'facet/environment'

module Facet
  # Starts an isolated native server for app route tests.
  class TestServer
    START_TIMEOUT = 10
    STOP_TIMEOUT = 1
    StartupExited = Class.new(RuntimeError)
    private_constant :StartupExited

    def initialize(app, workspace, env: Environment.new)
      @app = app
      @workspace = workspace
      @env = env
      @build = File.join(workspace, 'build')
    end

    # Builds once, then starts the default server for the route suite.
    def run(&block)
      Build.new(@app, @env).run(@build)
      start(@workspace, {}, &block)
    end

    def with_test_server(env: {}, &block)
      Dir.mktmpdir('server-', @workspace) do |directory|
        start(directory, env, &block)
      end
    end

    # Public handle for a running test server.
    Server = Struct.new(:origin, :database) do
      def browser_session
        BrowserSession.new(origin)
      end
    end

    def start(directory, overrides, &block)
      database = File.join(directory, 'app.sqlite3')
      log = File.join(directory, 'server.log')
      env = server_environment(database, overrides)
      executable = File.join(@build, 'server')
      raise 'Test database migration failed' unless system(env, executable, 'migrate', chdir: @app)

      pid = Process.spawn(env, executable, '0', database, chdir: @app, out: log, err: %i[child out])
      run_process(pid, log, database, &block)
    end
    private :start

    private

    def run_process(pid, log, database)
      begin
        origin = wait_for_origin(pid, log)
      rescue StartupExited
        pid = nil
        raise
      end
      yield Server.new(origin, database)
    ensure
      stop(pid) if pid
    end

    def server_environment(database, overrides)
      env = @env.to_h.merge(overrides)
      env['FACET_ENV_FILE'] = File.expand_path(env['FACET_ENV_FILE'], @app) if env['FACET_ENV_FILE']
      Environment.load_file(env)
      env.merge!(overrides)
      env.merge('FACET_ENV_FILE' => nil, 'FACET_ENV' => 'test', 'FACET_DATABASE' => database,
                'FACET_BASE_PATH' => overrides.fetch('FACET_BASE_PATH', '/'), 'FACET_BIND' => nil, 'FACET_PORT' => nil,
                'FACET_ORIGIN' => overrides.fetch('FACET_ORIGIN', nil))
    end

    def wait_for_origin(pid, log_path)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + START_TIMEOUT
      loop do
        log = File.read(log_path)
        ensure_running(pid, log_path)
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

    def ensure_running(pid, log_path)
      return unless Process.waitpid(pid, Process::WNOHANG)

      raise StartupExited, "Test server exited during startup\n#{File.read(log_path)}"
    end

    def terminate(pid)
      Process.kill('TERM', pid)
    rescue Errno::ESRCH
      nil
    end

    def stop(pid)
      terminate(pid)
      Timeout.timeout(STOP_TIMEOUT) { Process.waitpid(pid) }
    rescue Timeout::Error
      Process.kill('KILL', pid)
      Process.waitpid(pid)
    rescue Errno::ECHILD
      nil
    end
  end
end
