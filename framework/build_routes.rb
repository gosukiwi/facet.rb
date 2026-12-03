require "fileutils"
require "pathname"
require_relative "rbx"

class BuildRoutes
  def initialize(root)
    @root = root
    @build = File.join(root, "build")
    @app = File.join(root, "app")
  end

  def run
    views = Dir.glob("**/{layout,page}.rbx", base: @app).to_h do |path|
      [path, compile_view("app/#{path}")]
    end
    components = Dir.glob("components/**/*.rbx", base: @root)
    components.each { |path| compile_view(path) }
    actions = Dir.glob("**/action.rb", base: @app)
    endpoints = Dir.glob("**/route.rb", base: @app)
    framework = Pathname.new(__dir__).relative_path_from(Pathname.new(@build)).to_s
    imports = ["#{framework}/html", "#{framework}/response", "../application"]
    imports.concat(components.map { |path| "./views/#{path.delete_suffix('.rbx')}" })
    imports.concat(views.keys.map { |path| "./views/app/#{path.delete_suffix('.rbx')}" })
    imports.concat((actions + endpoints).map { |path| "../app/#{path.delete_suffix('.rb')}" })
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

    actions.each do |path|
      name = module_name(File.join(@app, path))
      register(routes, "POST", path, ["return #{name}.run(operations, form)"])
    end

    endpoints.each do |path|
      name, methods = endpoint_methods(File.join(@app, path))
      _, params = match(File.dirname(path))
      methods.each do |method|
        args = method == :get ? "operations, #{params}" : "operations, #{params}, form"
        register(routes, method.to_s.upcase, path, ["return #{name}.#{method}(#{args})"])
      end
    end

    route_lines = [
      "module Routes",
      "  def self.dispatch(method, path, form, operations)",
      '    parts = path.delete_prefix("/").split("/", -1)'
    ]
    ordered(routes).each do |(method, condition), (_, body)|
      route_lines << "    if method == #{method.dump} && #{condition}"
      route_lines.concat(body.map { |line| "      #{line}" })
      route_lines << "    end"
    end
    route_lines.concat(['    Response.text("Not found", 404)', "  end", "end", ""])

    entry = imports.map { |path| "require_relative #{path.dump}" }.join("\n")
    entry += "\n\n" + route_lines.join("\n")
    entry += <<~RUBY

      port = ARGV.fetch(0, "3000").to_i
      operations = Application.operations(__dir__, ARGV.drop(1))
      HTTP.run(__dir__, port, operations)
    RUBY
    File.write(File.join(@build, "server.rb"), entry)
  end

  private

  def compile_view(path)
    source = File.join(@root, path)
    output = File.join(@build, "views", path.delete_suffix(".rbx") + ".rb")
    FileUtils.mkdir_p(File.dirname(output))
    File.write(output, RBX.new(File.read(source), source).compile)
    module_name(source)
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
      definition.name if definition.receiver.is_a?(Prism::SelfNode) && %i[get post].include?(definition.name)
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
      segments(File.dirname(path)).map { |segment| segment.start_with?("[") ? 1 : 0 }
    end
  end

  def match(directory)
    segments = segments(directory)
    return ['path == "/"', "{}"] if segments.empty?

    conditions = ["parts.length == #{segments.length}"]
    captures = []
    segments.each_with_index do |segment, index|
      if (parameter = segment[/\A\[([a-z_]\w*)\]\z/, 1])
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

BuildRoutes.new(File.expand_path(ARGV.fetch(0))).run
