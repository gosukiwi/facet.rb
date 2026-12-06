# frozen_string_literal: true

require 'json'
require 'net/http'
require 'socket'
require 'timeout'

module Facet
  # Starts a local WebDriver process for app component tests.
  class TestWebDriver
    START_TIMEOUT = 10
    COMMAND_TIMEOUT = 30
    ELEMENT = 'element-6066-11e4-a52e-4f735466cecf'

    def initialize(workspace, env = ENV)
      @browser = env.fetch('FACET_BROWSER', 'safari')
      raise 'FACET_BROWSER must be safari or chrome' unless %w[safari chrome].include?(@browser)

      @driver = env.fetch('FACET_WEBDRIVER', @browser == 'safari' ? 'safaridriver' : 'chromedriver')
      @url = URI(env['FACET_WEBDRIVER_URL']) if env['FACET_WEBDRIVER_URL']
      if @url && (@url.scheme != 'http' || @url.host != '127.0.0.1' || @url.userinfo || @url.query || @url.fragment)
        raise 'FACET_WEBDRIVER_URL must be an http://127.0.0.1 address'
      end

      @log = File.join(workspace, 'webdriver.log')
    end

    def start
      start_local_driver unless @url
      capabilities = if @browser == 'chrome'
                       { 'browserName' => 'chrome',
                         'goog:chromeOptions' => { 'args' => ['--headless=new'] } }
                     else
                       {}
                     end
      result = request(Net::HTTP::Post, '/session', { 'capabilities' => { 'alwaysMatch' => capabilities } })
      @session = result.fetch('sessionId')
      @select_all = if result.fetch('capabilities').fetch('platformName',
                                                          '').downcase.start_with?('mac')
                      "\uE03D"
                    else
                      "\uE009"
                    end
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
      actions = [
        { 'type' => 'keyDown', 'value' => @select_all },
        { 'type' => 'keyDown', 'value' => 'a' },
        { 'type' => 'keyUp', 'value' => 'a' },
        { 'type' => 'keyUp', 'value' => @select_all },
        { 'type' => 'keyDown', 'value' => "\uE003" },
        { 'type' => 'keyUp', 'value' => "\uE003" }
      ]
      command('actions', { 'actions' => [{ 'id' => 'keyboard', 'type' => 'key', 'actions' => actions }] })
      command("element/#{element}/value", { 'text' => text }) unless text.empty?
    end

    def close
      request(Net::HTTP::Delete, "/session/#{@session}", timeout: 3) if @session
    rescue StandardError => e
      warn "Could not close the browser session: #{e.message}"
    ensure
      stop_local_driver
    end

    private

    def start_local_driver
      port = TCPServer.open('127.0.0.1', 0) { |socket| socket.addr[1] }
      arguments = @browser == 'safari' ? ['-p', port.to_s] : ["--port=#{port}"]
      @pid = Process.spawn(@driver, *arguments, pgroup: true, out: @log, err: %i[child out])
      @url = URI("http://127.0.0.1:#{port}")
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + START_TIMEOUT
      loop do
        if Process.waitpid(@pid, Process::WNOHANG)
          @pid = nil
          raise "#{@driver} exited during startup\n#{File.read(@log)}"
        end
        begin
          return if request(Net::HTTP::Get, '/status', timeout: 1)['ready']
        rescue SystemCallError, Timeout::Error
          # Driver is still starting.
        end
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          raise "#{@driver} did not become ready within #{START_TIMEOUT} seconds\n#{File.read(@log)}"
        end

        sleep 0.05
      end
    rescue Errno::ENOENT
      raise "Install #{@driver} or set FACET_WEBDRIVER to its executable path"
    end

    def stop_local_driver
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

    def find_elements(path, selector)
      command(path, { 'using' => 'css selector', 'value' => selector }).map { |element| element.fetch(ELEMENT) }
    end

    def command(path, data)
      request(Net::HTTP::Post, "/session/#{@session}/#{path}", data)
    end

    def get(path)
      request(Net::HTTP::Get, "/session/#{@session}/#{path}")
    end

    def request(method, path, data = nil, timeout: COMMAND_TIMEOUT)
      http = Net::HTTP.new(@url.host, @url.port, nil)
      http.open_timeout = [timeout, 2].min
      http.read_timeout = http.write_timeout = timeout
      http.max_retries = 0
      query = method.new(@url.path.delete_suffix('/') + path)
      if data
        query['Content-Type'] = 'application/json'
        query.body = JSON.generate(data)
      end
      response = Timeout.timeout(timeout) { http.request(query) }
      result = JSON.parse(response.body).fetch('value')
      if !response.is_a?(Net::HTTPSuccess) || (result.is_a?(Hash) && result.key?('error'))
        raise "WebDriver #{path}: #{result.is_a?(Hash) ? result.fetch('message', result) : result}"
      end

      result
    rescue Timeout::Error
      raise Timeout::Error, "WebDriver #{path} timed out after #{timeout} seconds"
    end
  end
end
