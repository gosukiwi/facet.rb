# frozen_string_literal: true

require_relative 'build/views'
require_relative 'facet'
require_relative 'facet/environment'
require_relative 'test_assertions'

module Facet
  # Builds and runs app component tests against a real browser.
  class TestComponents
    def initialize(app, workspace, env: Environment.new)
      @app = app
      @workspace = workspace
      @env = env
      @built = []
      @views = BuildViews.new(app, workspace)
    end

    def run(files)
      original_load_path = $LOAD_PATH.dup
      $LOAD_PATH.unshift(__dir__, @app)
      FacetTest.reset
      scope = test_scope
      files.each { |file| load(file, scope) }
      FacetTest.success?
    ensure
      $LOAD_PATH.replace(original_load_path)
      close_page
      @driver&.close
    end

    def require_component(path)
      source = File.realpath(path, @app)
      unless source.start_with?("#{@app}/") && source.end_with?('.rbx')
        raise ArgumentError, 'require_component expects an RBX path within the app'
      end

      require @views.compile(source)
    end

    def render(component, *args, **props)
      require_relative 'test_component_view'
      TestComponentView.new(markup(component, *args, **props))
    end

    def browser_test(name, &block)
      FacetTest.run(name) do
        raise 'browser_test cannot be nested' if @browser_test

        @browser_test = true
        begin
          block.call
        ensure
          @browser_test = false
          close_page
        end
      end
    end

    def mount(component, *args, **props)
      raise 'Call mount inside a browser_test' unless @browser_test

      load_browser_dependencies
      html = component_markup(component, *args, **props)
      build_pending_components
      modules_revision = @views.write_stylesheets
      @page ||= TestMountPage.new(@workspace, browser_driver, javascript_import_map: @views.javascript_import_map)
      @page.append(html, modules_revision: modules_revision)
    end

    def close_page
      @page&.close
      @page = nil
    end

    private

    def test_scope
      runner = self
      scope = Module.new do
        define_method(:require_component) { |path| runner.require_component(path) }
        define_method(:render) { |component, *args, **props| runner.render(component, *args, **props) }
      end
      scope.define_method(:browser_test) { |name, &block| runner.browser_test(name, &block) }
      scope.define_method(:mount) { |component, *args, **props| runner.mount(component, *args, **props) }
      scope
    end

    def load_browser_dependencies
      require_relative 'build'
      require_relative 'test_web_driver'
      require_relative 'test_mount_page'
    end

    def component_markup(component, *args, **props)
      html = markup(component, *args, **props)
      unless Nokolexbor::DocumentFragment.parse(html).at_css('[data-ruby-component]')
        raise 'Server markup contains no client component'
      end

      html
    end

    def build_pending_components
      components = @views.browser_components
      pending = components - @built
      return if pending.empty?

      Build.new(@app, @env).build_browser(@workspace, pending)
      @built = components
    end

    def browser_driver
      return @driver if @driver

      driver = TestWebDriver.new(@workspace, @env)
      @driver = driver.start
    ensure
      driver&.close unless @driver
    end

    def markup(component, *args, **props)
      HTML.child(component.render(*args, **props))
    end
  end
end
