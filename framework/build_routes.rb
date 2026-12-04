require "fileutils"
require "pathname"
require_relative "rbx"

class BuildRoutes
  PARAMETER_SEGMENT = /\A\[([a-z_]\w*)\]\z/

  def initialize(root, build = File.join(root, "build"), runtime = build, dev_version = nil)
    @dev_version = dev_version
    @root = File.realpath(root)
    @build = File.realpath(build)
    @runtime = File.expand_path(runtime)
    @app = File.join(@root, "app")
    @compiled_views = {}
    @client_views = {}
  end

  def run
    views = Dir.glob("**/{layout,page}.rbx", base: @app).to_h do |path|
      source = File.join(@app, path)
      compile_view(source)
      [path, module_name(source)]
    end
    endpoints = Dir.glob("**/route.rb", base: @app)
    framework = Pathname.new(__dir__).realpath.relative_path_from(Pathname.new(@build).realpath).to_s
    app = Pathname.new(@root).relative_path_from(Pathname.new(@build).realpath).to_s
    imports = ["#{framework}/html", "#{framework}/response", "#{app}/application"]
    imports.concat(views.keys.map { |path| "./views/app/#{path.delete_suffix('.rbx')}" })
    imports.concat(endpoints.map { |path| "#{app}/app/#{path.delete_suffix('.rb')}" })
    imports << "#{framework}/http"

    routes = {}
    pages = views.keys.select { |path| File.basename(path) == "page.rbx" }
    pages.each do |path|
      directory = File.dirname(path)
      _, params = match(directory)
      body = ["content = #{views.fetch(path)}.render(operations, #{params})",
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
        args = method == :get ? "operations, #{params}" : "operations, #{params}, form"
        usual_arity = method == :get ? 2 : 3
        parameters = definition.parameters
        if parameters && parameters.requireds.length + parameters.optionals.length + parameters.posts.length > usual_arity
          args += ", Request.new(accept)"
        end
        register(routes, method.to_s.upcase, path, ["return #{name}.#{method}(#{args})"])
      end
    end

    route_lines = [
      "module Routes",
      '  def self.dispatch(method, path, form, operations, accept = "")',
      '    parts = Request.path_segments(path)',
      '    return Response.text("Bad request", 400) if parts.nil?'
    ]
    ordered(routes).each do |(method, condition), (_, body)|
      route_lines << "    if method == #{method.dump} && #{condition}"
      route_lines.concat(body.map { |line| "      #{line}" })
      route_lines << "    end"
    end
    route_lines.concat(['    Response.text("Not found", 404)', "  end", "end", ""])

    entry = <<~RUBY
      module Facet
        BUILD_DIR = #{@runtime.dump}
      end

    RUBY
    entry += imports.map { |path| "require_relative #{path.dump}" }.join("\n")
    entry += "\n\n" + route_lines.join("\n")
    operations_build = @dev_version ? File.join(@root, "build").dump : "Facet::BUILD_DIR"
    entry += <<~RUBY

      port = ARGV.fetch(0, "3000").to_i
      operations = Application.operations(#{operations_build}, ARGV.drop(1))
      HTTP.run(Facet::BUILD_DIR, port, operations#{", #{@dev_version.dump}" if @dev_version})
    RUBY
    File.write(File.join(@build, "server.rb"), entry)
    @client_views.values.sort_by(&:name)
  end

  private

  def compile_view(source)
    return @compiled_views.fetch(source) if @compiled_views.key?(source)

    path = source.delete_prefix("#{@root}/")
    output = File.join(@build, "views", path.delete_suffix(".rbx") + ".rb")
    @compiled_views[source] = output
    FileUtils.mkdir_p(File.dirname(output))
    client = client_component(source)
    browser_output = "#{output}.browser.rb" if client
    @client_views[client] = nil if client # Reserve the name while resolving nested imports.
    compiled = RBX.new(File.read(source), source).compile_view(client: client, browser_output: browser_output) do |requested, line|
      resolve_view_import(source, output, requested, line)
    end
    @client_views[client] = compiled.browser_component if client
    File.write(output, compiled.server_source)
    output
  end

  def client_component(source)
    return unless source.end_with?(".client.rbx")

    name = File.basename(source, ".client.rbx")
    raise "#{source}: invalid client component name" unless name.match?(/\A[a-z][a-z0-9_]*\z/)
    if @client_views.key?(name) || File.file?(File.join(@root, "client", "#{name}.client.rb"))
      raise "#{source}: duplicate client component #{name}"
    end
    name
  end

  def resolve_view_import(source, output, requested, line)
    base = File.expand_path(requested, File.dirname(source))
    target = [base, "#{base}.rb"].find { |candidate| File.file?(candidate) }
    raise "#{source}:#{line}: cannot find require_relative #{requested.inspect}" unless target

    target = File.realpath(target)
    if target.end_with?(".rbx")
      unless target.start_with?("#{@root}/")
        raise "#{source}:#{line}: RBX imports must be inside the app directory"
      end
      target = compile_view(target)
    end

    Pathname.new(target).relative_path_from(Pathname.new(File.dirname(output))).to_s
  end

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
