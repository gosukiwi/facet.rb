# frozen_string_literal: true

require 'timeout'
require_relative 'http'
require_relative 'response'
require_relative 'test_component_view'

module Facet
  # Serves the page into which browser tests mount components.
  class TestMountPage
    PAGE = <<~HTML
      <!doctype html>
      <html lang="en">
      <head>
        <meta charset="utf-8">
        <title>Facet component tests</title>
        <!-- stylesheets -->
        <script>
          window.facetTestErrors = [];
          window.addEventListener("error", event => {
            facetTestErrors.push(event.message || "Could not load " + event.target.src);
          }, true);
          window.addEventListener("unhandledrejection", event => {
            facetTestErrors.push(String(event.reason));
          });
          const originalError = console.error.bind(console);
          console.error = (...args) => {
            facetTestErrors.push(args.map(String).join(" "));
            originalError(...args);
          };
        </script>
        <!-- import map -->
        <script type="module" src="/assets/facet.js"></script>
      </head>
      <body></body>
      </html>
    HTML

    APPEND = <<~JS
      const [id, markup, stylesheet, done] = arguments;

      async function append() {
        if (stylesheet) {
          const previous = document.getElementById("facet-test-modules");
          await new Promise((resolve, reject) => {
            const link = document.createElement("link");
            link.rel = "stylesheet";
            link.href = stylesheet;
            link.onload = () => {
              previous?.remove();
              link.id = "facet-test-modules";
              resolve();
            };
            link.onerror = () => {
              link.remove();
              reject(new Error("Could not load " + stylesheet));
            };
            document.head.append(link);
          });
        }

        const { componentsReady } = await import("/assets/facet.js");
        const component = document.createElement("div");
        component.id = id;
        component.innerHTML = markup;
        document.body.append(component);

        await componentsReady(component);
        done(null);
      }

      append().catch(error => done(String(error)));
    JS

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
      if @next_id == 1
        @driver.navigate(@origin)
      elsif modules_revision.positive? && modules_revision != @modules_revision
        stylesheet = "/assets/modules.css?v=#{modules_revision}"
      end
      id = "facet-component-#{@next_id}"
      @next_id += 1
      error = @driver.evaluate(APPEND, id, markup, stylesheet, async: true)
      raise error if error

      @modules_revision = modules_revision

      TestMountedComponent.new(@driver, id)
    end

    def dispatch(method, path, _form, _operations, _accept, _cookies)
      if method == 'GET' && path == '/'
        stylesheets = []
        if File.file?(File.join(@build, 'assets/global.css'))
          stylesheets << '<link rel="stylesheet" href="/assets/global.css">'
        end
        if File.file?(File.join(@build, 'assets/modules.css'))
          stylesheets << '<link rel="stylesheet" href="/assets/modules.css" id="facet-test-modules">'
        end
        return Response.new(200, 'text/html; charset=utf-8', @page.sub('<!-- stylesheets -->', stylesheets.join("\n")))
      end

      Response.text('Not found', 404)
    end

    def close
      @thread&.kill
      @thread&.join
      @server&.close
    end

    private

    def serve
      loop do
        socket = @server.accept
        begin
          Timeout.timeout(5) do
            response = HTTP.read_request(socket, @build, @origin, nil, '', self)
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
