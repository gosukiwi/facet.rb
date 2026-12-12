# frozen_string_literal: true

require_relative 'socket_handoff'
require_relative 'production_processes'
require_relative 'production_distribution'
require_relative 'facet/environment'

module HTTP
  # Supervises worker processes and hands off accepted connections.
  class Production
    BOOT_TIMEOUT = 10

    def self.executable_path(program, env: Facet::Environment.new)
      return File.realpath(program) if program.include?('/')

      path = env.fetch('PATH', '')
      directories = path.empty? ? ['.'] : path.split(':', -1)
      directories.each do |directory|
        candidate = File.join(directory.empty? ? '.' : directory, program)
        return File.realpath(candidate) if File.file?(candidate) && File.executable?(candidate)
      end
      raise "Could not locate Facet executable #{program}"
    end

    def initialize(executable, args, env: Facet::Environment.new)
      @env = env
      @origin = @env.fetch('FACET_ORIGIN')
      @bind = @env.fetch('FACET_BIND')
      validate_addresses
      @port = setting('FACET_PORT', '3000')
      @worker_count = setting('FACET_WORKERS', '4')
      @queue_limit = setting('FACET_QUEUE_LIMIT', '128', 0)
      @shutdown_timeout = setting('FACET_SHUTDOWN_TIMEOUT', '15')
      @processes = ProductionProcesses.new(executable, args, worker_environment)
      @stopping = false
    end

    def run
      Signal.trap('INT') { @stopping = true }
      Signal.trap('TERM') { @stopping = true }
      listener = open_listener
      serve_ready_workers(listener)
    ensure
      listener&.close
      @processes.stop(@shutdown_timeout)
    end

    private

    def serve_ready_workers(listener)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + BOOT_TIMEOUT
      start_workers
      channels = @processes.channels
      @processes.await_ready(channels, deadline) { @stopping }
      return if @stopping

      puts "Facet.rb at #{@origin} (#{@worker_count} workers)"
      ProductionDistribution.new(listener, channels).run { @stopping }
    end

    def validate_addresses
      unless @origin.match?(%r{\Ahttps?://[a-zA-Z0-9.-]+(:[0-9]+)?\z})
        raise 'FACET_ORIGIN must contain an HTTP(S) scheme and host with optional port'
      end

      raise 'FACET_BIND must name a bind address' if @bind.strip.empty? || @bind.include?('/')
    end

    def setting(name, default, min = 1)
      max = 65_535
      text = @env.fetch(name, default)
      return text.to_i if text.match?(/\A[0-9]{1,5}\z/) && text.to_i.between?(min, max)

      raise "#{name} must be between #{min} and #{max}"
    end

    def open_listener
      listener = TCPServer.new(@bind, @port)
      listener.close_on_exec = true
      $stdout.sync = true
      listener
    end

    def start_workers
      quota = @queue_limit / @worker_count
      remainder = @queue_limit % @worker_count
      @worker_count.times do |index|
        break if @stopping

        @processes.start(index < remainder ? quota + 1 : quota)
      end
    end

    def worker_environment
      {
        'FACET_WORKER' => '1',
        'FACET_ENV_FILE' => nil,
        'FACET_ORIGIN' => @origin,
        'FACET_QUEUE_TIMEOUT' => setting('FACET_QUEUE_TIMEOUT', '2').to_s,
        'FACET_HANDLERS_PER_WORKER' => setting('FACET_HANDLERS_PER_WORKER', '2').to_s,
        'SPINEL_WORKERS' => @env.fetch('SPINEL_WORKERS', '1')
      }
    end
  end
end
