require "pathname"
require_relative "build_views"
require_relative "migrate"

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
    operations_build = @dev_version ? File.join(@root, "build").dump : "Facet::BUILD_DIR"
    migration = migration_entry(operations_build)
    mailers = @views.compile_mailers
    views = Dir.glob("**/{layout,page}.rbx", base: @app).to_h do |path|
      source = File.join(@app, path)
      @views.compile(source)
      [path, module_name(source)]
    end
    %w[not-found.rbx error.rbx].each do |path|
      source = File.join(@app, path)
      next unless File.file?(source)

      @views.compile(source)
      views[path] = module_name(source)
    end
    @views.write_stylesheets
    endpoints = Dir.glob("**/route.rb", base: @app)
    declarations = endpoints.to_h { |path| [File.dirname(path), endpoint_info(File.join(@app, path))] }
    app = Pathname.new(@root).relative_path_from(Pathname.new(@build).realpath).to_s
    imports = mailers + ["#{app}/application"]
    imports.concat(views.keys.map { |path| "./views/app/#{path.delete_suffix('.rbx')}" })
    imports.concat(endpoints.map { |path| "#{app}/app/#{path.delete_suffix('.rb')}" })

    routes = {}
    pages = views.keys.select { |path| File.basename(path) == "page.rbx" }
    pages.each do |path|
      directory = File.dirname(path)
      _, params = match(directory)
      body = ["content = #{views.fetch(path)}.render(operations, form.merge(#{params}))",
              'return not_found(accept) if content.nil?']
      layouts(directory).each do |layout|
        body << "content = #{views.fetch(layout)}.render(content)" if views.key?(layout)
      end
      body << response_return("Response.html(content)", settings_for(directory, declarations))
      register(routes, "GET", path, body)
    end

    endpoints.each do |path|
      name, methods, = declarations.fetch(File.dirname(path))
      settings = settings_for(File.dirname(path), declarations)
      _, params = match(File.dirname(path))
      methods.each do |definition|
        method = definition.name
        args = method == :get ? "operations, form.merge(#{params})" : "operations, #{params}, form"
        usual_arity = method == :get ? 2 : 3
        parameters = definition.parameters
        body = if parameters && parameters.requireds.length + parameters.optionals.length + parameters.posts.length > usual_arity
          [
            "request = report ? Request.new(accept, cookies, slot.session_config, report.id) : Request.new(accept, cookies, slot.session_config)",
            response_return("request.commit_session(#{name}.#{method}(#{args}, request))", settings)
          ]
        else
          [response_return("#{name}.#{method}(#{args})", settings)]
        end
        register(routes, method.to_s.upcase, path, body)
      end
    end

    route_lines = <<~'RUBY'.lines(chomp: true)
      module Routes
        def self.dispatch(method, path, form, slot, accept = "", cookies = "", report = nil)
          parts = Request.path_segments(path)
          if parts.nil?
            report.route = "rejected" if report
            return Response.text("Bad request", 400)
          end
          operations = slot.operations
    RUBY
    ordered(routes).each do |(method, condition), (path, body)|
      route = "/" + segments(File.dirname(path)).join("/")
      route_lines << "    if method == #{method.dump} && #{condition}"
      route_lines << "      report.match(#{route.dump}) if report"
      route_lines.concat(body.map { |line| "      #{line}" })
      route_lines << "    end"
    end
    route_lines.concat(['    not_found(accept)', "  end", "", "  def self.not_found(accept)"])
    if views.key?("not-found.rbx")
      route_lines << '    return Response.text("Not found", 404).with_vary_accept if Request.new(accept).accepts_json?'
      route_lines << "    content = #{views.fetch('not-found.rbx')}.render"
      route_lines << "    content = #{views.fetch('layout.rbx')}.render(content)" if views.key?("layout.rbx")
      route_lines << "    Response.html(content, 404).with_vary_accept"
    else
      route_lines << '    Response.text("Not found", 404)'
    end
    route_lines.concat(["  end", "", "  def self.error_view"])
    route_lines << (views.key?("error.rbx") ? "    #{views.fetch('error.rbx')}.render" : "    nil")
    route_lines.concat(["  end", "end", ""])

    executable = @dev_version ? '""' : "HTTP::Production.executable_path($PROGRAM_NAME)"
    runtime = @dev_version ? @runtime.dump : "File.dirname(EXECUTABLE)"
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

      if ENV["FACET_ENV"] == "production"
        #{"raise \"Production requires a release build\"" if @dev_version}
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
    File.write(File.join(@build, "server.rb"), entry)
    @views.browser_components
  end

  private

  def migration_entry(operations_build)
    migrations = Facet::Migrate.files(@root)
    return "\nexit if ARGV.first == \"migrate\"\n\n" if migrations.empty?

    entries = migrations.map do |version, path|
      fields = [version.to_s, File.basename(path), File.read(path)]
      "      [#{fields.map(&:dump).join(", ")}],"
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

  def endpoint_info(path)
    name = module_name(path)
    parsed = Prism.parse_file(path)
    raise "#{path}: #{parsed.errors.first.message}" unless parsed.success?

    route = parsed.value.statements.body.grep(Prism::ModuleNode).find { |node| node.constant_path.slice == name }
    statements = route&.body&.body || []
    methods = statements.grep(Prism::DefNode).filter_map do |definition|
      definition if definition.receiver.is_a?(Prism::SelfNode) && %i[get post put patch delete].include?(definition.name)
    end
    invalid = statements.any? { |node| invalid_settings_assignment?(node, name) || nested_settings_assignment?(node, name) }
    invalid ||= parsed.value.statements.body.any? { |node| external_settings_assignment?(node, route, name) }
    raise "#{path}: invalid SETTINGS declaration" if invalid
    declarations = statements.grep(Prism::ConstantWriteNode).select { |node| node.name == :SETTINGS }
    raise "#{path}: duplicate SETTINGS declaration" if declarations.length > 1
    settings = declarations.empty? ? nil : parse_settings(path, declarations.first.value)
    if methods.empty? && settings.nil?
      raise "#{path}: define self.get, self.post, self.put, self.patch, or self.delete in #{name}"
    end
    [name, methods, settings]
  end

  def external_settings_assignment?(node, route, module_name)
    return false if node.equal?(route)
    case node
    when Prism::ModuleNode
      path = node.constant_path
      recognized = path.slice == module_name ||
        (path.is_a?(Prism::ConstantPathNode) && path.parent.nil? && path.name.to_s == module_name)
      return false unless recognized

      return (node.body&.body || []).any? do |statement|
        (statement.is_a?(Prism::ConstantWriteNode) && statement.name == :SETTINGS) ||
          invalid_settings_assignment?(statement, module_name) || nested_settings_assignment?(statement, module_name)
      end
    when Prism::DefNode, Prism::ClassNode, Prism::SingletonClassNode, Prism::LambdaNode
      return false
    when Prism::ConstantPathWriteNode, Prism::ConstantPathOperatorWriteNode,
         Prism::ConstantPathOrWriteNode, Prism::ConstantPathAndWriteNode
      return qualified_settings_target?(node.target, module_name)
    when Prism::MultiWriteNode
      return node.child_nodes.compact.any? { |child| qualified_settings_target?(child, module_name) }
    end
    node.child_nodes.compact.any? { |child| external_settings_assignment?(child, route, module_name) }
  end

  def qualified_settings_target?(node, module_name)
    case node
    when Prism::ConstantPathNode, Prism::ConstantPathTargetNode
      !node.parent.is_a?(Prism::SelfNode) && settings_path?(node, module_name)
    when Prism::MultiTargetNode
      node.child_nodes.compact.any? { |child| qualified_settings_target?(child, module_name) }
    when Prism::SplatNode
      node.expression && qualified_settings_target?(node.expression, module_name)
    else
      false
    end
  end

  def nested_settings_assignment?(node, module_name)
    return false if node.is_a?(Prism::DefNode) || node.is_a?(Prism::ModuleNode) ||
      node.is_a?(Prism::ClassNode) || node.is_a?(Prism::SingletonClassNode) || node.is_a?(Prism::LambdaNode)
    return false if node.is_a?(Prism::ConstantWriteNode) && node.name == :SETTINGS

    node.child_nodes.compact.any? do |child|
      (child.is_a?(Prism::ConstantWriteNode) && child.name == :SETTINGS) ||
        invalid_settings_assignment?(child, module_name) || nested_settings_assignment?(child, module_name)
    end
  end

  def invalid_settings_assignment?(node, module_name)
    case node
    when Prism::ConstantOperatorWriteNode, Prism::ConstantOrWriteNode, Prism::ConstantAndWriteNode
      node.name == :SETTINGS
    when Prism::ConstantPathWriteNode, Prism::ConstantPathOperatorWriteNode,
         Prism::ConstantPathOrWriteNode, Prism::ConstantPathAndWriteNode
      settings_path?(node.target, module_name)
    when Prism::MultiWriteNode, Prism::MultiTargetNode
      node.child_nodes.compact.any? { |child| settings_target?(child, module_name) }
    else
      false
    end
  end

  def settings_target?(node, module_name)
    case node
    when Prism::ConstantTargetNode
      node.name == :SETTINGS
    when Prism::ConstantPathTargetNode
      settings_path?(node, module_name)
    when Prism::MultiTargetNode
      node.child_nodes.compact.any? { |child| settings_target?(child, module_name) }
    when Prism::SplatNode
      node.expression && settings_target?(node.expression, module_name)
    else
      false
    end
  end

  def settings_path?(node, module_name)
    parent = node.parent
    named_module = (parent.is_a?(Prism::ConstantReadNode) ||
      (parent.is_a?(Prism::ConstantPathNode) && parent.parent.nil?)) && parent.name.to_s == module_name
    node.name == :SETTINGS && (parent.is_a?(Prism::SelfNode) || named_module)
  end

  def parse_settings(path, hash)
    invalid = -> { raise "#{path}: invalid SETTINGS declaration" }
    invalid.call unless hash.is_a?(Prism::HashNode) && hash.opening_loc
    settings = {}
    hash.elements.each do |entry|
      invalid.call unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)
      key = entry.key.unescaped
      invalid.call unless key == "cache_control" && !settings.key?(key)
      value = entry.value
      if value.is_a?(Prism::NilNode)
        settings[key] = nil
      elsif value.is_a?(Prism::StringNode)
        string = value.unescaped
        invalid.call if !string.valid_encoding? || string.strip.empty? || string.b.match?(/[\x00-\x08\x0a-\x1f\x7f]/)
        settings[key] = string
      else
        invalid.call
      end
    end
    settings
  end

  def settings_for(directory, declarations)
    result = {}
    parts = segments(directory)
    (0..parts.length).each do |length|
      dir = length.zero? ? "." : File.join(*parts.take(length))
      info = declarations[dir]
      result.merge!(info[2]) if info && info[2]
    end
    result
  end

  def response_return(expression, settings)
    cache = settings["cache_control"]
    return "return #{expression}" unless cache

    "response = #{expression}; return response.cache_control.empty? ? Response.copy(response, cache_control: #{cache.dump}) : response"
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
