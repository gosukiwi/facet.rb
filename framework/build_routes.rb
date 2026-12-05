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
    @views.write_stylesheets
    endpoints = Dir.glob("**/route.rb", base: @app)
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
        body = if parameters && parameters.requireds.length + parameters.optionals.length + parameters.posts.length > usual_arity
          [
            "request = report ? Request.new(accept, cookies, slot.session_config, report.id) : Request.new(accept, cookies, slot.session_config)",
            "return request.commit_session(#{name}.#{method}(#{args}, request))"
          ]
        else
          ["return #{name}.#{method}(#{args})"]
        end
        register(routes, method.to_s.upcase, path, body)
      end
    end

    route_lines = <<~'RUBY'.lines(chomp: true)
      module Routes
        class HandlerSlot
          attr_reader :operations, :session_config

          def initialize(operations, session_config)
            @operations = operations
            @session_config = session_config
          end
        end

        def self.handler_slot(build, args)
          operations = Application.operations(build, args)
          config = Application.session_config(operations) if Application.respond_to?(:session_config)
          HandlerSlot.new(operations, config)
        end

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
    route_lines.concat(['    Response.text("Not found", 404)', "  end", "end", ""])

    executable = @dev_version ? '""' : "HTTP::Production.executable_path($PROGRAM_NAME)"
    runtime = @dev_version ? @runtime.dump : "File.dirname(EXECUTABLE)"
    entry = <<~RUBY
      require "facet"

      module Facet
        EXECUTABLE = #{executable}
        BUILD_DIR = #{runtime}
      end

    RUBY
    entry += imports.map { |path| "require_relative #{path.dump}" }.join("\n")
    entry += "\n"
    entry += migration
    entry += <<~RUBY

      reporting = -> { Application.public_send(:reporting) if Application.respond_to?(:reporting) }

    RUBY
    entry += jobs_entry(operations_build)
    entry += route_lines.join("\n")
    entry += <<~RUBY

      if ENV["FACET_ENV"] == "production"
        #{"raise \"Production requires a release build\"" if @dev_version}
        if ENV["FACET_WORKER"] == "1"
          Facet::Reporting.configure(reporting.call) if defined?(Facet::Reporting)
          operations_slots = Array.new(ENV.fetch("FACET_HANDLERS_PER_WORKER").to_i) do
            Routes.handler_slot(#{operations_build}, ARGV.drop(1))
          end
          HTTP::ProductionWorker.run(Facet::BUILD_DIR, operations_slots)
        else
          HTTP::Production.new(Facet::EXECUTABLE, ARGV).run
        end
      else
        Facet::Reporting.configure(reporting.call) if defined?(Facet::Reporting)
        port = ARGV.fetch(0, "3000").to_i
        slot = Routes.handler_slot(#{operations_build}, ARGV.drop(1))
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
        if Application.respond_to?(:database)
          Facet::SQLiteMigrations.run(Application.public_send(:database, #{operations_build}, ARGV.drop(1)), [
      #{entries.join("\n")}
          ])
        else
          raise "SQLite migrations require Application.database(build, args). For PostgreSQL, run facet migrate with a PostgreSQL URL."
        end
        exit
      end

    RUBY
  end

  def jobs_entry(operations_build)
    <<~RUBY
      if ARGV.first == "worker" || ARGV.first == "jobs"
        if defined?(Facet::Jobs) && Application.respond_to?(:jobs)
          if Application.respond_to?(:database)
            database = ->(args) { Application.public_send(:database, #{operations_build}, args) }
            handlers = -> { Application.public_send(:jobs) }
            operations = ->(args) { Application.operations(#{operations_build}, args) }
            Facet::Jobs.run_command(ARGV, database, handlers, operations, reporting)
            exit
          end
        end
        abort 'Job commands require Application.jobs and Application.database(build, args), plus require "facet/jobs" in the application.'
      end

    RUBY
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
      definition if definition.receiver.is_a?(Prism::SelfNode) && %i[get post put patch delete].include?(definition.name)
    end
    raise "#{path}: define self.get, self.post, self.put, self.patch, or self.delete in #{name}" if methods.empty?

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
