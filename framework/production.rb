require_relative "socket_handoff"

module HTTP
  class Production
    BOOT_TIMEOUT = 10
    POLL_INTERVAL = 0.05

    def self.executable_path(program)
      return File.realpath(program) if program.include?("/")

      path = ENV.fetch("PATH", "")
      directories = path.empty? ? ["."] : path.split(":", -1)
      directories.each do |directory|
        candidate = File.join(directory.empty? ? "." : directory, program)
        return File.realpath(candidate) if File.file?(candidate) && File.executable?(candidate)
      end
      raise "Could not locate Facet executable #{program}"
    end

    def initialize(executable, args)
      @executable = executable
      @args = args
      @origin = ENV.fetch("FACET_ORIGIN")
      unless @origin.match?(%r{\Ahttps?://[a-zA-Z0-9.\-]+(:[0-9]+)?\z})
        raise "FACET_ORIGIN must contain an HTTP(S) scheme and host with optional port"
      end

      @bind = ENV.fetch("FACET_BIND")
      raise "FACET_BIND must name a bind address" if @bind.strip.empty? || @bind.include?("/")
      @port = setting("FACET_PORT", "3000", 1, 65_535)
      @worker_count = setting("FACET_WORKERS", "4", 1, 65_535)
      @queue_limit = setting("FACET_QUEUE_LIMIT", "128", 0, 65_535)
      @queue_timeout = setting("FACET_QUEUE_TIMEOUT", "2", 1, 65_535)
      @shutdown_timeout = setting("FACET_SHUTDOWN_TIMEOUT", "15", 1, 65_535)
      @handlers_per_worker = setting("FACET_HANDLERS_PER_WORKER", "2", 1, 65_535)
      @workers = {}
      @stopping = false
    end

    def run
      Signal.trap("INT") { @stopping = true }
      Signal.trap("TERM") { @stopping = true }
      listener = TCPServer.new(@bind, @port)
      listener.close_on_exec = true
      $stdout.sync = true
      deadline = clock + BOOT_TIMEOUT
      quota = @queue_limit / @worker_count
      remainder = @queue_limit % @worker_count
      @worker_count.times do |index|
        break if @stopping

        start_worker(index < remainder ? quota + 1 : quota)
      end
      channels = @workers.keys
      await_workers(channels, deadline)
      return if @stopping

      puts "Facet.rb at #{@origin} (#{@worker_count} workers)"
      distribute(listener, channels)
    ensure
      listener&.close
      stop_workers
    end

    private

    def setting(name, default, min, max)
      text = ENV.fetch(name, default)
      if text.match?(/\A[0-9]{1,5}\z/) && text.to_i.between?(min, max)
        return text.to_i
      end

      raise "#{name} must be between #{min} and #{max}"
    end

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def start_worker(queue_limit)
      environment = {
        "FACET_WORKER" => "1",
        "FACET_ENV_FILE" => nil,
        "FACET_ORIGIN" => @origin,
        "FACET_LOCAL_QUEUE_LIMIT" => queue_limit.to_s,
        "FACET_QUEUE_TIMEOUT" => @queue_timeout.to_s,
        "FACET_HANDLERS_PER_WORKER" => @handlers_per_worker.to_s,
        "SPINEL_WORKERS" => ENV.fetch("SPINEL_WORKERS", "1")
      }
      parent, child = UNIXSocket.pair
      begin
        parent.close_on_exec = true
        if SocketHandoff.facet_prepare_handoff_channel(parent.fileno) < 0
          raise IOError, "Could not configure Facet worker socket handoff"
        end
        pid = Process.spawn(environment, [@executable, @executable], *@args, SocketHandoff::FD => child, pgroup: true)
        @workers[parent] = pid
      rescue
        parent.close
        raise
      ensure
        child.close
      end
    end

    def await_workers(channels, deadline)
      waiting = channels.dup
      until @stopping || waiting.empty?
        raise "Timed out starting Facet workers" if clock >= deadline

        ready = IO.select(channels, [], nil, POLL_INTERVAL)
        next unless ready && !@stopping

        ready[0].each do |channel|
          marker = channel.read_nonblock(1, exception: false)
          next if marker == :wait_readable

          raise EOFError, "Facet worker exited during startup" if marker.nil?
          unless marker == SocketHandoff::READY && waiting.delete(channel)
            raise IOError, "Facet worker sent an invalid readiness marker"
          end
        end
      end
    end

    def distribute(listener, channels)
      readers = channels + [listener]
      next_worker = 0
      client = nil
      until @stopping
        # Hold one accepted socket while waiting for a worker that can take it.
        writers = client ? channels.rotate(next_worker) : []
        ready = IO.select(client ? channels : readers, writers, nil, POLL_INTERVAL)
        next unless ready && !@stopping

        worker = client ? ready[1].first : channels[next_worker]
        ready[0].each do |input|
          if input == listener
            client = accept_client(listener)
            next
          end

          marker = input.read_nonblock(1, exception: false)
          next if marker == :wait_readable

          raise EOFError, "Facet worker exited unexpectedly" if marker.nil?
          raise IOError, "Facet worker sent unexpected data"
        end
        next unless client && worker && !@stopping

        sent = SocketHandoff.facet_send_client_socket(worker.fileno, client.fileno)
        raise IOError, "Could not hand an accepted socket to a Facet worker" if sent < 0
        next if sent.zero?

        client.close
        client = nil
        next_worker = channels.index(worker) unless worker == channels[next_worker]
        next_worker = (next_worker + 1) % channels.size
      end
    ensure
      client&.close
    end

    def accept_client(listener)
      socket = listener.accept_nonblock(exception: false)
      socket unless socket == :wait_readable
    rescue Errno::ECONNABORTED, Errno::ECONNRESET
      # The client disconnected while waiting to be accepted.
    end

    def stop_workers
      pids = @workers.values
      deadline = clock + @shutdown_timeout
      pids.each { |pid| stop_worker(pid, "TERM") }
      until pids.empty? || clock >= deadline
        pids.delete_if { |pid| Process.waitpid(pid, Process::WNOHANG) }
        sleep 0.01 unless pids.empty?
      end
      pids.each { |pid| stop_worker(pid, "KILL") }
      pids.each { |pid| Process.waitpid(pid) }
    ensure
      @workers.each_key { |channel| channel.close }
    end

    def stop_worker(pid, signal)
      Process.kill(signal, pid)
    rescue Errno::ESRCH
      nil
    end
  end
end
