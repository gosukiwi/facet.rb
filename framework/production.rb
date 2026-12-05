module HTTP
  class Production
    BOOT_TIMEOUT = 10
    STOP_GRACE = 1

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

    class Job
      attr_reader :connection, :head, :body, :deadline

      def initialize(connection, head, body, deadline)
        @connection = connection
        @head = head
        @body = body
        @deadline = deadline
      end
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
      @workers = {}
      @active = {}
      @queue = []
      @ready = false
      @stopping = false
      @stop_deadline = 0.0
      @boot_deadline = 0.0
    end

    def run
      Signal.trap("INT") { @stopping = true }
      Signal.trap("TERM") { @stopping = true }
      listener = TCPServer.new(@bind, @port)
      $stdout.sync = true
      @boot_deadline = clock + BOOT_TIMEOUT
      @worker_count.times do
        break if @stopping

        worker = ProductionWorker.new(@executable, @args)
        @workers[worker.socket.fileno] = worker
      end
      HTTP.serve(listener, "", @origin, nil, "", self)
    ensure
      listener.close if listener && !listener.closed?
      stop_workers
    end

    def stopping?
      @stopping
    end

    def accepting?
      @ready && !@stopping
    end

    def connection_limit
      128 + @worker_count + @queue_limit
    end

    def drained?(now, no_clients)
      !@stop_deadline.zero? && (now >= @stop_deadline || (@active.empty? && no_clients))
    end

    def update(now)
      if @stopping
        if @stop_deadline.zero?
          @stop_deadline = now + @shutdown_timeout
          @queue.each { |job| reject(job.connection) }
          @queue.clear
        end
      elsif !@ready
        if @workers.values.all? { |worker| worker.ready? }
          @ready = true
          puts "Facet.rb at #{@origin} (#{@worker_count} workers)"
        elsif now >= @boot_deadline
          raise "Timed out starting Facet workers"
        end
      else
        assign_queued(now)
      end
    end

    def watch(readers, writers)
      @workers.each_value do |worker|
        readers << worker.socket
        writers << worker.socket if worker.writing?
      end
    end

    def worker_socket?(fd)
      @workers.key?(fd)
    end

    def read(fd)
      response = @workers.fetch(fd).read
      return unless response

      connection = @active.delete(fd)
      raise "Facet worker replied without a request" unless connection

      connection.finish(response, @stopping) unless connection.socket.closed?
      assign_queued(clock) unless @stopping
    end

    def write(fd)
      @workers.fetch(fd).write
    end

    def schedule(connection, head, body)
      now = clock
      assign_queued(now) unless @stopping
      if @stopping
        reject(connection)
      elsif (fd = idle_worker)
        assign(fd, connection, head, body)
      elsif @queue.size >= @queue_limit
        reject(connection)
      else
        @queue << Job.new(connection, head, body, now + @queue_timeout)
      end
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

    def idle_worker
      @workers.each do |fd, worker|
        return fd if worker.ready? && !@active.key?(fd)
      end
      nil
    end

    def assign_queued(now)
      while (job = @queue.first)
        if job.deadline <= now
          @queue.shift
          reject(job.connection)
        elsif (fd = idle_worker)
          @queue.shift
          assign(fd, job.connection, job.head, job.body)
        else
          break
        end
      end
    end

    def assign(fd, connection, head, body)
      @workers.fetch(fd).submit(head.method, head.target, head.headers.fetch("accept", ""), head.headers.fetch("cookie", ""), body)
      @active[fd] = connection
    end

    def reject(connection)
      connection.finish(Response.text("Service unavailable", 503), true) unless connection.socket.closed?
    end

    def stop_workers
      pids = @workers.values.map do |worker|
        worker.socket.close
        worker.pid
      end
      # Idle workers exit on EOF. An executing handler needs a signal.
      pids.each { |pid| stop_worker(pid, "TERM") }
      deadline = clock + STOP_GRACE
      until pids.empty? || clock >= deadline
        pids.delete_if { |pid| Process.waitpid(pid, Process::WNOHANG) }
        sleep 0.01 unless pids.empty?
      end
      pids.each do |pid|
        stop_worker(pid, "KILL")
        Process.waitpid(pid)
      end
    end

    def stop_worker(pid, signal)
      Process.kill(signal, pid)
    rescue Errno::ESRCH
      nil
    end
  end
end
