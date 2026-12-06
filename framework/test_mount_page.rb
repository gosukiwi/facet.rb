# frozen_string_literal: true

require 'timeout'
require_relative 'http'
require_relative 'response'
require_relative 'test_component_view'

module Facet
  # Serves the page into which browser tests mount components.
  class TestMountPage
    PAGE = File.read(File.join(__dir__, 'test_mount_page.html')).freeze
    APPEND = File.read(File.join(__dir__, 'test_mount_page.js')).freeze

    def initialize(build, driver, javascript_import_map:)
      @build = build
      @driver = driver
      @page = PAGE.sub('<!-- import map -->') { javascript_import_map }
      @next_id = 1
      @server = TCPServer.new('127.0.0.1', 0)
      @origin = "http://127.0.0.1:#{@server.addr[1]}"
      @thread = Thread.new { serve }
    end

    def append(markup, modules_revision:)
      stylesheet = prepare_stylesheet(modules_revision)
      id = "facet-component-#{@next_id}"
      @next_id += 1
      error = @driver.evaluate(APPEND, id, markup, stylesheet, async: true)
      raise error if error

      @modules_revision = modules_revision

      TestMountedComponent.new(@driver, id)
    end

    def dispatch(method, path, *)
      return Response.text('Not found', 404) unless method == 'GET' && path == '/'

      Response.new(200, 'text/html; charset=utf-8', @page.sub('<!-- stylesheets -->', stylesheet_tags))
    end

    def close
      @thread&.kill
      @thread&.join
      @server&.close
    end

    private

    def prepare_stylesheet(revision)
      if @next_id == 1
        @driver.navigate(@origin)
        nil
      elsif revision.positive? && revision != @modules_revision
        "/assets/modules.css?v=#{revision}"
      end
    end

    def stylesheet_tags
      tags = []
      tags << '<link rel="stylesheet" href="/assets/global.css">' if File.file?(File.join(@build, 'assets/global.css'))
      if File.file?(File.join(@build, 'assets/modules.css'))
        tags << '<link rel="stylesheet" href="/assets/modules.css" id="facet-test-modules">'
      end
      tags.join("\n")
    end

    def serve
      dispatcher = HTTP::Dispatcher.new(@build, nil, '', self)
      loop { serve_connection(@server.accept, dispatcher) }
    end

    def serve_connection(socket, dispatcher)
      Timeout.timeout(5) do
        response = dispatcher.read_request(socket, @origin)
        HTTP.write_response(socket, response) if response
      end
    rescue IOError, SystemCallError, Timeout::Error
      # A closed browser connection no longer needs a response.
    rescue StandardError => e
      warn "Component test server error: #{e.message}"
    ensure
      socket.close
    end
  end

  # Drives one mounted component and exposes its rendered HTML.
  class TestMountedComponent
    include ComponentQueries

    Element = Data.define(:driver, :id) do
      def value
        driver.value(id)
      end

      def text(wait_for: nil)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        loop do
          errors = driver.evaluate('return window.facetTestErrors;')
          raise "Browser error: #{errors.join('; ')}" unless errors.empty?

          actual = driver.text(id)
          if wait_for.nil? || actual == wait_for || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            return actual
          end

          sleep 0.05
        end
      end

      def fill_in(text)
        driver.fill_in(id, text)
      end
    end

    def initialize(driver, id)
      @driver = driver
      @selector = "##{id}"
    end

    private

    def find_element(selector, kind, name)
      root = @driver.elements(@selector).first
      raise 'The mounted component is no longer on the page' unless root

      matches = @driver.descendants(root, selector)
      matches = matches.select { |element| @driver.label(element) == name } if name
      Element.new(@driver, one_element(matches, kind, name))
    end
  end
end
