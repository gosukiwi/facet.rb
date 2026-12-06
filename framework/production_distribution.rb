# frozen_string_literal: false

module HTTP
  # Hands each accepted socket to an available worker in rotation.
  class ProductionDistribution
    def initialize(listener, channels)
      @listener = listener
      @channels = channels
      @readers = channels + [listener]
      @next_worker = 0
      @client = nil
    end

    def run(&stopping)
      until stopping.call
        ready = select_channels
        process_ready(ready, &stopping) if ready && !stopping.call
      end
    ensure
      @client&.close
    end

    private

    def process_ready(ready)
      worker = @client ? ready[1].first : @channels[@next_worker]
      ready[0].each { |input| check_reader(input) }
      handoff(worker) if @client && worker && !yield
    end

    def select_channels
      # Hold one accepted socket while waiting for a worker that can take it.
      writers = @client ? @channels.rotate(@next_worker) : []
      IO.select(@client ? @channels : @readers, writers, nil, ProductionProcesses::POLL_INTERVAL)
    end

    def check_reader(input)
      if input == @listener
        @client = accept_client
        return
      end

      marker = input.read_nonblock(1, exception: false)
      return if marker == :wait_readable
      raise EOFError, 'Facet worker exited unexpectedly' if marker.nil?

      raise IOError, 'Facet worker sent unexpected data'
    end

    def handoff(worker)
      sent = SocketHandoff.facet_send_client_socket(worker.fileno, @client.fileno)
      raise IOError, 'Could not hand an accepted socket to a Facet worker' if sent.negative?
      return if sent.zero?

      @client.close
      @client = nil
      @next_worker = @channels.index(worker) unless worker == @channels[@next_worker]
      @next_worker = (@next_worker + 1) % @channels.size
    end

    def accept_client
      socket = @listener.accept_nonblock(exception: false)
      socket unless socket == :wait_readable
    rescue Errno::ECONNABORTED, Errno::ECONNRESET
      # The client disconnected while waiting to be accepted.
    end
  end
end
