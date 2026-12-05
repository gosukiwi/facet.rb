require "pathname"
require_relative "build_views"

class BuildRoutes
  PARAMETER_SEGMENT = /\A\[([a-z_]\w*)\]\z/

  def initialize(root, build = File.join(root, "build"), runtime = build, dev_version = nil)
    @dev_version = dev_version
    @root = File.realpath(root)
    @build = File.realpath(build)
    @runtime = File.expand_path(runtime)
    @app = File.join(@root, "app")
    @views = BuildViews.new(@root, @build)
  end

  def run
    views = Dir.glob("**/{layout,page}.rbx", base: @app).to_h do |path|
      source = File.join(@app, path)
      @views.compile(source)
      [path, module_name(source)]
    end
    @views.write_stylesheets
    endpoints = Dir.glob("**/route.rb", base: @app)
    app = Pathname.new(@root).relative_path_from(Pathname.new(@build).realpath).to_s
    imports = ["#{app}/application"]
    imports.concat(views.keys.map { |path| "./views/app/#{path.delete_suffix('.rbx')}" })
    imports.concat(endpoints.map { |path| "#{app}/app/#{path.delete_suffix('.rb')}" })

    application_path = File.join(@root, "application.rb")
    application = Prism.parse_file(application_path) if File.file?(application_path)
    app_module = application&.value&.statements&.body&.grep(Prism::ModuleNode)&.find { |node| node.constant_path.slice == "Application" }
    session_enabled = (app_module&.body&.body || []).grep(Prism::DefNode).any? { |node| node.receiver.is_a?(Prism::SelfNode) && node.name == :session_config }

    routes = {}
    pages = views.keys.select { |path| File.basename(path) == "page.rbx" }
    pages.each do |path|
      directory = File.dirname(path)
      _, params = match(directory)
      body = ["content = #{views.fetch(path)}.render(operations, form.merge(#{params}))",
              'return Response.text("Not found", 404) if content.nil?']
      layouts(directory).each do |layout|
        body << "content = #{views.fetch(layout)}.render(content)" if views.key?(layout)
      end
      body << "return Response.html(content)"
      register(routes, "GET", path, body)
    end

    endpoints.each do |path|
      name, methods = endpoint_methods(File.join(@app, path))
      _, params = match(File.dirname(path))
      methods.each do |definition|
        method = definition.name
        args = method == :get ? "operations, form.merge(#{params})" : "operations, #{params}, form"
        usual_arity = method == :get ? 2 : 3
        parameters = definition.parameters
        if parameters && parameters.requireds.length + parameters.optionals.length + parameters.posts.length > usual_arity
          if session_enabled
            args += ", request"
          else
            args += ", Request.new(accept, cookies)"
          end
        end
        body = if session_enabled && args.end_with?(", request")
          ["request = Request.new(accept, cookies, session_config)", "return request.commit_session(#{name}.#{method}(#{args}))"]
        else
          ["return #{name}.#{method}(#{args})"]
        end
        register(routes, method.to_s.upcase, path, body)
      end
    end

    route_lines = [
      "module Routes",
      '  def self.dispatch(method, path, form, operations, accept = "", cookies = "")',
      '    parts = Request.path_segments(path)',
      '    return Response.text("Bad request", 400) if parts.nil?'
    ]
    if session_enabled
      route_lines << '    session_config = operations.config'
      route_lines << '    operations = operations.operations'
    end
    ordered(routes).each do |(method, condition), (_, body)|
      route_lines << "    if method == #{method.dump} && #{condition}"
      route_lines.concat(body.map { |line| "      #{line}" })
      route_lines << "    end"
    end
    route_lines.concat(['    Response.text("Not found", 404)', "  end", "end", ""])

    entry = <<~RUBY
      require "facet"

      module Facet
        EXECUTABLE = ENV["FACET_ENV"] == "production" ? HTTP::Production.executable_path($PROGRAM_NAME) : ""
        BUILD_DIR = EXECUTABLE.empty? ? #{@runtime.dump} : File.dirname(EXECUTABLE)
      end

    RUBY
    entry += imports.map { |path| "require_relative #{path.dump}" }.join("\n")
    entry += "\n\n" + route_lines.join("\n")
    operations_build = @dev_version ? File.join(@root, "build").dump : "Facet::BUILD_DIR"
    entry += <<~RUBY

      if ENV["FACET_ENV"] == "production"
        #{"raise \"Production requires a release build\"" if @dev_version}
        if ENV["FACET_WORKER"] == "1"
          operations_slots = Array.new(ENV.fetch("FACET_HANDLERS_PER_WORKER").to_i) do
            operations = Application.operations(#{operations_build}, ARGV.drop(1))
            #{session_enabled ? "Facet::SessionSlot.new(operations, Application.session_config(operations))" : "operations"}
          end
          HTTP::ProductionWorker.run(Facet::BUILD_DIR, operations_slots)
        else
          HTTP::Production.new(Facet::EXECUTABLE, ARGV).run
        end
      else
        port = ARGV.fetch(0, "3000").to_i
        operations = Application.operations(#{operations_build}, ARGV.drop(1))
        #{session_enabled ? "operations = Facet::SessionSlot.new(operations, Application.session_config(operations))" : ""}
        HTTP.run(Facet::BUILD_DIR, port, operations#{", #{@dev_version.dump}" if @dev_version})
      end
    RUBY
    File.write(File.join(@build, "server.rb"), entry)
    @views.browser_components
  end

  private

  def module_name(path)
    File.read(path)[/^module ([A-Z]\w*)$/, 1] || raise("expected a named module in #{path}")
  end

  def endpoint_methods(path)
    name = module_name(path)
    parsed = Prism.parse_file(path)
    raise "#{path}: #{parsed.errors.first.message}" unless parsed.success?

    route = parsed.value.statements.body.grep(Prism::ModuleNode).find { |node| node.constant_path.slice == name }
    methods = (route&.body&.body || []).grep(Prism::DefNode).filter_map do |definition|
      definition if definition.receiver.is_a?(Prism::SelfNode) && %i[get post].include?(definition.name)
    end
    raise "#{path}: define self.get or self.post in #{name}" if methods.empty?

    [name, methods]
  end

  def register(routes, method, path, body)
    condition, = match(File.dirname(path))
    key = [method, condition]
    if routes.key?(key)
      raise "Duplicate #{method} route in #{routes.fetch(key).first} and #{path}"
    end

    routes[key] = [path, body]
  end

  def segments(directory)
    directory == "." ? [] : directory.split("/")
  end

  def ordered(routes)
    routes.sort_by do |_, (path, _)|
      segments(File.dirname(path)).map { |segment| PARAMETER_SEGMENT.match?(segment) ? 1 : 0 }
    end
  end

  def match(directory)
    segments = segments(directory)
    return ['path == "/"', "{}"] if segments.empty?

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
    [conditions.join(" && "), "{#{captures.join(', ')}}"]
  end

  def layouts(directory)
    paths = segments(directory)
    paths.length.downto(0).map { |length| File.join(*paths.take(length), "layout.rbx") }
  end
end

BuildRoutes.new(*ARGV).run if $PROGRAM_NAME == __FILE__
