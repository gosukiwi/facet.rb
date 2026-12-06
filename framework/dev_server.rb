# frozen_string_literal: true

require 'net/http'
require 'timeout'
require_relative 'facet/dev_version'

module Facet
  # Starts a development build and verifies that it owns the HTTP endpoint.
  class DevServer
    START_TIMEOUT = 3
    STOP_TIMEOUT = 1

    def initialize(port)
      @port = port
    end

    def start(build, base_path, &stopping)
      @pid = Process.spawn({ 'FACET_BASE_PATH' => base_path }, File.join(build, 'server'), @port.to_s)
      wait_until_ready(File.basename(build), base_path, stopping)
    rescue SystemCallError => e
      warn e.message
      stop
      false
    end

    def stop
      return unless @pid

      Process.kill('TERM', @pid)
      Timeout.timeout(STOP_TIMEOUT) { Process.wait(@pid) }
    rescue Timeout::Error
      Process.kill('KILL', @pid)
      Process.wait(@pid)
    rescue Errno::ESRCH, Errno::ECHILD
      # The child has already exited.
    ensure
      @pid = nil
    end

    private

    def wait_until_ready(version, base_path, stopping)
      deadline = monotonic_time + START_TIMEOUT
      until stopping.call || monotonic_time >= deadline
        return false if exited?
        return true if server_ready?(version, base_path)

        sleep 0.05
      end
      stop
      false
    end

    def exited?
      return false unless Process.waitpid(@pid, Process::WNOHANG)

      @pid = nil
      true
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
  end
end
