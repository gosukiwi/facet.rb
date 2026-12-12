# frozen_string_literal: true

require 'json'
require 'net/http'
require 'socket'
require 'timeout'
require_relative 'facet/environment'

module Facet
  # Starts a local WebDriver process for app component tests.
  class TestWebDriver
    ELEMENT = 'element-6066-11e4-a52e-4f735466cecf'

    def initialize(workspace, env = Facet::Environment.new)
      @browser = env.fetch('FACET_BROWSER', 'safari')
      raise 'FACET_BROWSER must be safari or chrome' unless %w[safari chrome].include?(@browser)

      @driver = env.fetch('FACET_WEBDRIVER', @browser == 'safari' ? 'safaridriver' : 'chromedriver')
      @url = configured_url(env['FACET_WEBDRIVER_URL'])
      @log = File.join(workspace, 'webdriver.log')
    end

    def start
      @connection = connection
      result = @connection.request(Net::HTTP::Post, '/session', { 'capabilities' => { 'alwaysMatch' => capabilities } })
      @session = result.fetch('sessionId')
      platform = result.fetch('capabilities').fetch('platformName', '').downcase
      @select_all = platform.start_with?('mac') ? "\uE03D" : "\uE009"
      command('timeouts', { 'pageLoad' => 15_000, 'script' => 10_000 })
      self
    end

    def navigate(url)
      command('url', { 'url' => url })
    end

    def evaluate(script, *args, async: false)
      command(async ? 'execute/async' : 'execute/sync', { 'script' => script, 'args' => args })
    end

    def elements(selector)
      find_elements('elements', selector)
    end

    def descendants(element, selector)
      find_elements("element/#{element}/elements", selector)
    end

    def label(element)
      get("element/#{element}/computedlabel")
    end

    def value(element)
      get("element/#{element}/property/value")
    end

    def text(element)
      get("element/#{element}/text")
    end

    def fill_in(element, text)
      command("element/#{element}/click", {})
      command('actions', { 'actions' => [{ 'id' => 'keyboard', 'type' => 'key', 'actions' => clear_field }] })
      command("element/#{element}/value", { 'text' => text }) unless text.empty?
    end

    def close
      @connection.request(Net::HTTP::Delete, "/session/#{@session}", timeout: 3) if @session
    rescue StandardError => e
      warn "Could not close the browser session: #{e.message}"
    ensure
      @process&.stop
    end

    private

    def connection
      return Connection.new(@url) if @url

      @process = DriverProcess.new(@driver, @browser, @log)
      @process.start
    end

    def configured_url(address)
      return unless address

      url = URI(address)
      unless url.scheme == 'http' && url.host == '127.0.0.1' && !url.userinfo && !url.query && !url.fragment
        raise 'FACET_WEBDRIVER_URL must be an http://127.0.0.1 address'
      end

      url
    end

    def capabilities
      return {} unless @browser == 'chrome'

      { 'browserName' => 'chrome', 'goog:chromeOptions' => { 'args' => ['--headless=new'] } }
    end

    def clear_field
      [
        { 'type' => 'keyDown', 'value' => @select_all },
        { 'type' => 'keyDown', 'value' => 'a' },
        { 'type' => 'keyUp', 'value' => 'a' },
        { 'type' => 'keyUp', 'value' => @select_all },
        { 'type' => 'keyDown', 'value' => "\uE003" },
        { 'type' => 'keyUp', 'value' => "\uE003" }
      ]
    end

    def find_elements(path, selector)
      command(path, { 'using' => 'css selector', 'value' => selector }).map { |element| element.fetch(ELEMENT) }
    end

    def command(path, data)
      @connection.request(Net::HTTP::Post, "/session/#{@session}/#{path}", data)
    end

    def get(path)
      @connection.request(Net::HTTP::Get, "/session/#{@session}/#{path}")
    end

    # Manages a driver subprocess when the test does not specify a remote endpoint.
    class DriverProcess
      START_TIMEOUT = 10

      def initialize(driver, browser, log)
        @driver = driver
        @browser = browser
        @log = log
      end

      def start
        port = TCPServer.open('127.0.0.1', 0) { |socket| socket.addr[1] }
        arguments = @browser == 'safari' ? ['-p', port.to_s] : ["--port=#{port}"]
        @pid = Process.spawn(@driver, *arguments, pgroup: true, out: @log, err: %i[child out])
        connection = Connection.new(URI("http://127.0.0.1:#{port}"))
        wait_until_ready(connection)
        connection
      rescue Errno::ENOENT
        raise "Install #{@driver} or set FACET_WEBDRIVER to its executable path"
      end

      def stop
        return unless @pid

        Process.kill('TERM', -@pid)
        Timeout.timeout(1) { Process.waitpid(@pid) }
      rescue Timeout::Error
        Process.kill('KILL', -@pid)
        Process.waitpid(@pid)
      rescue Errno::ESRCH
        Process.waitpid(@pid)
      ensure
        @pid = nil
      end

      private

      def wait_until_ready(connection)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + START_TIMEOUT
        loop do
          ensure_running
          return if ready?(connection)

          check_timeout(deadline)
          sleep 0.05
        end
      end

      def ready?(connection)
        connection.request(Net::HTTP::Get, '/status', timeout: 1)['ready']
      rescue SystemCallError, Timeout::Error
        # Driver is still starting.
        false
      end

      def ensure_running
        return unless Process.waitpid(@pid, Process::WNOHANG)

        @pid = nil
        raise "#{@driver} exited during startup\n#{File.read(@log)}"
      end

      def check_timeout(deadline)
        return if Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline

        raise "#{@driver} did not become ready within #{START_TIMEOUT} seconds\n#{File.read(@log)}"
      end
    end

    # Encodes requests and recognizes failures in the WebDriver HTTP protocol.
    class Connection
      COMMAND_TIMEOUT = 30

      def initialize(url)
        @url = url
      end

      def request(method, path, data = nil, timeout: COMMAND_TIMEOUT)
        query = prepare_query(method, path, data)
        response = Timeout.timeout(timeout) { client(timeout).request(query) }
        parse_response(response, path)
      rescue Timeout::Error
        raise Timeout::Error, "WebDriver #{path} timed out after #{timeout} seconds"
      end

      private

      def client(timeout)
        http = Net::HTTP.new(@url.host, @url.port, nil)
        http.open_timeout = [timeout, 2].min
        http.read_timeout = http.write_timeout = timeout
        http.max_retries = 0
        http
      end

      def prepare_query(method, path, data)
        query = method.new(@url.path.delete_suffix('/') + path)
        if data
          query['Content-Type'] = 'application/json'
          query.body = JSON.generate(data)
        end
        query
      end

      def parse_response(response, path)
        result = JSON.parse(response.body).fetch('value')
        if !response.is_a?(Net::HTTPSuccess) || (result.is_a?(Hash) && result.key?('error'))
          raise "WebDriver #{path}: #{result.is_a?(Hash) ? result.fetch('message', result) : result}"
        end

        result
      end
    end

    private_constant :DriverProcess, :Connection
  end
end
