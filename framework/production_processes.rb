# frozen_string_literal: false

module HTTP
  # Owns worker processes and their private Unix sockets.
  class ProductionProcesses
    POLL_INTERVAL = 0.05

    def initialize(executable, args, environment)
      @executable = executable
      @args = args
      @environment = environment
      @workers = {}
    end

    def channels
      @workers.keys
    end

    def start(queue_limit)
      parent, child = UNIXSocket.pair
      begin
        prepare_channel(parent)
        @workers[parent] = spawn_worker(child, queue_limit)
      rescue StandardError
        parent.close
        raise
      ensure
        child.close
      end
    end

    def await_ready(channels, deadline)
      waiting = channels.dup
      until waiting.empty? || yield
        raise 'Timed out starting Facet workers' if clock >= deadline

        ready = IO.select(channels, [], nil, POLL_INTERVAL)
        next if ready.nil? || yield

        ready[0].each { |channel| check_ready(channel, waiting) }
      end
    end

    def stop(timeout)
      pids = @workers.values
      deadline = clock + timeout
      pids.each { |pid| signal_worker(pid, 'TERM') }
      wait_until(pids, deadline)
      pids.each { |pid| signal_worker(pid, 'KILL') }
      wait_for_exit(pids)
    ensure
      @workers.each_key(&:close)
    end

    private

    def prepare_channel(channel)
      channel.close_on_exec = true
      return unless SocketHandoff.facet_prepare_handoff_channel(channel.fileno).negative?

      raise IOError, 'Could not configure Facet worker socket handoff'
    end

    def spawn_worker(child, queue_limit)
      environment = @environment.merge('FACET_LOCAL_QUEUE_LIMIT' => queue_limit.to_s)
      Process.spawn(environment, [@executable, @executable], *@args, SocketHandoff::FD => child, pgroup: true)
    end

    def check_ready(channel, waiting)
      marker = channel.read_nonblock(1, exception: false)
      return if marker == :wait_readable
      raise EOFError, 'Facet worker exited during startup' if marker.nil?
      return if marker == SocketHandoff::READY && waiting.delete(channel)

      raise IOError, 'Facet worker sent an invalid readiness marker'
    end

    def wait_until(pids, deadline)
      until pids.empty? || clock >= deadline
        pids.delete_if { |pid| Process.waitpid(pid, Process::WNOHANG) }
        sleep 0.01 unless pids.empty?
      end
    end

    def wait_for_exit(pids)
      pids.each { |pid| Process.waitpid(pid) }
    end

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def signal_worker(pid, signal)
      Process.kill(signal, pid)
    rescue Errno::ESRCH
      nil
    end
  end
end
