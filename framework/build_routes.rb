# frozen_string_literal: true

require 'pathname'
require_relative 'build_views'
require_relative 'route_file'
require_relative 'migrate'
require_relative 'build_route_paths'
require_relative 'route_paths'

# Routes from the app’s files become a generated Ruby server entry point.
class BuildRoutes
  PARAMETER_SEGMENT = Facet::PARAMETER_SEGMENT

  def initialize(root, build = File.join(root, 'build'), runtime = build, dev_version = nil)
    @dev_version = dev_version
    @root = File.realpath(root)
    @build = File.realpath(build)
    @runtime = File.expand_path(runtime)
    @app = File.join(@root, 'app')
    @view_paths = Dir.glob('**/{layout,page}.rbx', base: @app)
    @endpoints = Dir.glob('**/route.rb', base: @app)
    @pages = @view_paths.select { |path| File.basename(path) == 'page.rbx' }
  end

  def run
    declarations = @endpoints.to_h do |path|
      source = File.join(@app, path)
      [File.dirname(path), RouteFile.read(source, module_name(source))]
    end
    handler_paths = @endpoints.reject { |path| declarations.fetch(File.dirname(path)).handlers.empty? }
    patterns = (@pages + handler_paths).to_h do |path|
      parts = segments(File.dirname(path))
      ["/#{parts.join('/')}", parts.filter_map { |part| part[PARAMETER_SEGMENT, 1] }.uniq]
    end
    route_paths = BuildRoutePaths.new(patterns)
    excluded = %w[build test node_modules].map { |name| File.join(@root, name) }
    excluded.concat([@build, @runtime].reject { |path| path == @root })
    route_paths.validate_ruby_sources(@root, excluded)
    view_builder = BuildViews.new(@root, @build, route_paths: route_paths)
    operations_build = @dev_version ? File.join(@root, 'build').dump : 'Facet::BUILD_DIR'
    migration = migration_entry(operations_build)
    mailers = view_builder.compile_mailers
    layout_metadata = {}
    views = @view_paths.to_h do |path|
      source = File.join(@app, path)
      compiled = view_builder.compile(source)
      name = module_name(source)
      layout_metadata[path] = accepts_metadata?(compiled, name) if File.basename(path) == 'layout.rbx'
      [path, name]
    end
    %w[not-found.rbx error.rbx].each do |path|
      source = File.join(@app, path)
      next unless File.file?(source)

      view_builder.compile(source)
      views[path] = module_name(source)
    end
    view_builder.write_stylesheets
    app = Pathname.new(@root).relative_path_from(Pathname.new(@build).realpath).to_s
    imports = mailers + ["#{app}/application"]
    imports.concat(views.keys.map { |path| "./views/app/#{path.delete_suffix('.rbx')}" })
    imports.concat(@endpoints.map { |path| "#{app}/app/#{path.delete_suffix('.rb')}" })

    routes = {}
    @pages.each do |path|
      directory = File.dirname(path)
      body = ['response = request.render do',
              "  content = #{views.fetch(path)}.render(request)",
              '  unless content.nil?']
      page_layouts = layouts(directory).select { |layout| views.key?(layout) }
      if page_layouts.any? { |layout| layout_metadata.fetch(layout) }
        body << '    metadata = content.is_a?(HTML::Fragment) ? content.metadata : nil'
      end

      page_layouts.each do |layout|
        call = "#{views.fetch(layout)}.render(content, request)"
        body << if layout_metadata.fetch(layout)
                  "    content = metadata ? #{views.fetch(layout)}.render(content, request, metadata: metadata) : #{call}"
                else
                  "    content = #{call}"
                end
      end
      body.concat(['    Response.html(content)', '  end', 'end'])
      body << 'response = request.not_found if response.nil?'
      body << response_return('request.commit_session(response)', settings_for(directory, declarations))
      register(routes, 'GET', path, body)
    end

    handler_paths.each do |path|
      directory = File.dirname(path)
      route_file = declarations.fetch(directory)
      settings = settings_for(directory, declarations)
      route_file.handlers.each do |definition|
        method = definition.name
        body = [response_return("request.commit_session(#{route_file.name}.#{method}(request))", settings)]
        register(routes, method.to_s.upcase, path, body)
      end
    end

    route_lines = <<~'RUBY'.lines(chomp: true)
      module Routes
        def self.dispatch(method, path, fields, slot, accept = "", cookies = "", report = nil)
          parts = Request.path_segments(path)
          if parts.nil?
            report.route = "rejected" if report
            return Response.text("Bad request", 400)
          end
          query = method == "GET" ? fields : {}
          form = HTTP::RequestHead::WRITE_METHODS.include?(method) ? fields : nil
          request_id = report&.id
    RUBY
    ordered(routes).each do |(method, condition), (path, body)|
      route = "/#{segments(File.dirname(path)).join('/')}"
      _, captures = match(File.dirname(path))
      params = method == 'GET' ? "query.merge(#{captures})" : captures
      route_lines << "    if method == #{method.dump} && #{condition}"
      route_lines << "      report.match(#{route.dump}) if report"
      route_lines << "      request = Request.new(accept, cookies, slot.session_config, request_id, operations: slot.operations, params: #{params}, form: form, method: method, path: path)"
      route_lines.concat(body.map { |line| "      #{line}" })
      route_lines << '    end'
    end
    route_lines.concat([
                         '    request = Request.new(accept, cookies, slot.session_config, request_id, operations: slot.operations, params: query, form: form, method: method, path: path)',
                         '    request.commit_session(request.not_found)', '  end', '', '  def self.not_found(request)'
                       ])
    if views.key?('not-found.rbx')
      route_lines << '    return Response.text("Not found", 404).with_vary_accept if request.accepts_json?'
      route_lines << "    content = #{views.fetch('not-found.rbx')}.render"
      route_lines << "    content = #{views.fetch('layout.rbx')}.render(content, request)" if views.key?('layout.rbx')
      route_lines << '    Response.html(content, 404).with_vary_accept'
    else
      route_lines << '    Response.text("Not found", 404)'
    end
    route_lines.concat(['  end', '', '  def self.error_view'])
    route_lines << (views.key?('error.rbx') ? "    #{views.fetch('error.rbx')}.render" : '    nil')
    route_lines.concat(['  end', 'end', ''])

    executable = @dev_version ? '""' : 'HTTP::Production.executable_path($PROGRAM_NAME)'
    runtime = @dev_version ? @runtime.dump : 'File.dirname(EXECUTABLE)'
    entry = <<~RUBY
      require "facet"
      require "facet/environment"
      Facet::Environment.load_file

      module Facet
        EXECUTABLE = #{executable}
        BUILD_DIR = #{runtime}
      end

    RUBY
    entry += imports.map { |path| "require_relative #{path.dump}" }.join("\n")
    entry += "\n"
    entry += migration
    entry += <<~RUBY

      reporting = -> { Application.reporting }

    RUBY
    entry += jobs_entry(operations_build)
    entry += route_lines.join("\n")
    entry += <<~RUBY

      Facet::BasePath.configure
      if ENV["FACET_ENV"] == "production"
        #{'raise "Production requires a release build"' if @dev_version}
        if ENV["FACET_WORKER"] == "1"
          Facet::Reporting.configure(reporting.call) if defined?(Facet::Reporting)
          operations_slots = Array.new(ENV.fetch("FACET_HANDLERS_PER_WORKER").to_i) do
            Application.handler_slot(#{operations_build}, ARGV.drop(1))
          end
          HTTP::ProductionWorker.run(Facet::BUILD_DIR, operations_slots)
        else
          HTTP::Production.new(Facet::EXECUTABLE, ARGV).run
        end
      else
        Facet::Reporting.configure(reporting.call) if defined?(Facet::Reporting)
        port = ARGV.fetch(0, "3000").to_i
        slot = Application.handler_slot(#{operations_build}, ARGV.drop(1))
        HTTP.run(Facet::BUILD_DIR, port, slot#{", #{@dev_version.dump}" if @dev_version})
      end
    RUBY
    File.write(File.join(@build, 'server.rb'), entry)
    view_builder.browser_components
  end

  private

  def migration_entry(operations_build)
    migrations = Facet::Migrate.files(@root)
    return "\nexit if ARGV.first == \"migrate\"\n\n" if migrations.empty?

    entries = migrations.map do |version, path|
      fields = [version.to_s, File.basename(path), File.read(path)]
      "      [#{fields.map(&:dump).join(', ')}],"
    end
    # Spinel resolves the optional hook inside the respond_to? branch at compile time.
    <<~RUBY
      require "facet/sqlite_migrations"

      if ARGV.first == "migrate"
        Facet::SQLiteMigrations.run(Application.database(#{operations_build}, ARGV.drop(1)), [
      #{entries.join("\n")}
        ])
        exit
      end

    RUBY
  end

  def jobs_entry(operations_build)
    <<~RUBY
      if ARGV.first == "worker" || ARGV.first == "jobs"
        if defined?(Facet::Jobs) && Application.jobs_configured?
          database = ->(args) { Application.database(#{operations_build}, args) }
          handlers = -> { Application.jobs }
          operations = ->(args) { Application.operations(#{operations_build}, args) }
          Facet::Jobs.run_command(ARGV, database, handlers, operations, reporting)
          exit
        end
        abort 'Job commands require an application jobs registry and database factory, plus require "facet/jobs" in the application.'
      end

    RUBY
  end

  def module_name(path)
    File.read(path)[/^module ([A-Z]\w*)$/, 1] || raise("expected a named module in #{path}")
  end

  def accepts_metadata?(path, name)
    parsed = Prism.parse_file(path)
    raise "#{path}: #{parsed.errors.first.message}" unless parsed.success?

    owner = parsed.value.statements.body.grep(Prism::ModuleNode).find { |node| node.constant_path.slice == name }
    definitions = (owner&.body&.body || []).grep(Prism::DefNode)
    render = definitions.find { |node| node.receiver.is_a?(Prism::SelfNode) && node.name == :render }
    render&.parameters&.keywords&.any? do |keyword|
      keyword.is_a?(Prism::OptionalKeywordParameterNode) && keyword.name == :metadata
    end || false
  end

  def settings_for(directory, declarations)
    result = {}
    parts = segments(directory)
    (0..parts.length).each do |length|
      dir = length.zero? ? '.' : File.join(*parts.take(length))
      info = declarations[dir]
      result.merge!(info.settings) if info && info.settings
    end
    result
  end

  def response_return(expression, settings)
    cache = settings['cache_control']
    return "return #{expression}" unless cache

    "response = #{expression}; return response.cache_control.empty? ? Response.copy(response, cache_control: #{cache.dump}) : response"
  end

  def register(routes, method, path, body)
    condition, = match(File.dirname(path))
    key = [method, condition]
    raise "Duplicate #{method} route in #{routes.fetch(key).first} and #{path}" if routes.key?(key)

    routes[key] = [path, body]
  end

  def segments(directory)
    directory == '.' ? [] : directory.split('/')
  end

  def ordered(routes)
    routes.sort_by do |_, (path, _)|
      segments(File.dirname(path)).map { |segment| PARAMETER_SEGMENT.match?(segment) ? 1 : 0 }
    end
  end

  def match(directory)
    segments = segments(directory)
    return ['path == "/"', '{}'] if segments.empty?

    conditions = ["parts.length == #{segments.length}"]
    captures = []
    segments.each_with_index do |segment, index|
      if (parameter = segment[PARAMETER_SEGMENT, 1])
        conditions << "!parts[#{index}].empty?"
        captures << "#{parameter.dump} => parts[#{index}]"
      else
        conditions << "parts[#{index}] == #{segment.dump}"
      end
    end
    [conditions.join(' && '), "{#{captures.join(', ')}}"]
  end

  def layouts(directory)
    paths = segments(directory)
    paths.length.downto(0).map { |length| File.join(*paths.take(length), 'layout.rbx') }
  end
end

BuildRoutes.new(*ARGV).run if $PROGRAM_NAME == __FILE__
