# frozen_string_literal: true

require 'pathname'
require_relative 'views'
require_relative 'route_file'
require_relative '../migrate'
require_relative 'route_table'
require_relative 'route_dispatch'
require_relative 'server_entry'
require_relative 'route_paths'
require_relative '../route_paths'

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
    declarations = route_declarations
    handlers = @endpoints.reject { |path| declarations.fetch(File.dirname(path)).handlers.empty? }
    builder = build_views(handlers)
    mailers = builder.compile_mailers
    views, metadata = compile_views(builder)
    builder.write_stylesheets
    components = builder.browser_components
    write_entry(views, mailers, BuildRouteTable.new(views, metadata, declarations), handlers, components)
    components
  end

  private

  def route_declarations
    @endpoints.to_h do |path|
      source = File.join(@app, path)
      [File.dirname(path), RouteFile.read(source, module_name(source))]
    end
  end

  def build_views(handlers)
    patterns = (@pages + handlers).to_h do |path|
      parts = BuildRouteTable.segments(File.dirname(path))
      ["/#{parts.join('/')}", parts.filter_map { |part| part[PARAMETER_SEGMENT, 1] }.uniq]
    end
    route_paths = BuildRoutePaths.new(patterns)
    route_paths.validate_ruby_sources(@root, excluded_paths)
    BuildViews.new(@root, @build, route_paths: route_paths, development: !@dev_version.nil?)
  end

  def excluded_paths
    paths = %w[build test node_modules].map { |name| File.join(@root, name) }
    paths + [@build, @runtime].reject { |path| path == @root }
  end

  def compile_views(builder)
    metadata = {}
    views = @view_paths.to_h do |path|
      source = File.join(@app, path)
      compiled = builder.compile(source)
      name = module_name(source)
      metadata[path] = accepts_metadata?(compiled, name) if File.basename(path) == 'layout.rbx'
      [path, name]
    end
    compile_fallbacks(builder, views)
    [views, metadata]
  end

  def compile_fallbacks(builder, views)
    %w[not-found.rbx error.rbx].each do |path|
      source = File.join(@app, path)
      next unless File.file?(source)

      builder.compile(source)
      views[path] = module_name(source)
    end
  end

  def imports(views, mailers)
    app = Pathname.new(@root).relative_path_from(Pathname.new(@build).realpath).to_s
    imports = mailers + ["#{app}/application"]
    imports.concat(views.keys.map { |path| "./views/app/#{path.delete_suffix('.rbx')}" })
    imports.concat(@endpoints.map { |path| "#{app}/app/#{path.delete_suffix('.rb')}" })
  end

  def write_entry(views, mailers, table, handlers, browser_components)
    routes = table.build(@pages, handlers)
    dispatch = BuildRouteDispatch.new(routes, views, table.constraints).source
    entry = BuildServerEntry.new(@root, @runtime, @dev_version)
    source = entry.source(imports(views, mailers), dispatch, browser_components.any?)
    File.write(File.join(@build, 'server.rb'), source)
  end

  def module_name(path)
    File.read(path)[/^module ([A-Z]\w*)$/, 1] || raise("expected a named module in #{path}")
  end

  def accepts_metadata?(path, name)
    owner = named_module(path, name)
    definitions = (owner&.body&.body || []).grep(Prism::DefNode)
    render = definitions.find { |node| node.receiver.is_a?(Prism::SelfNode) && node.name == :render }
    metadata_keyword?(render&.parameters)
  end

  def named_module(path, name)
    parsed = Prism.parse_file(path)
    raise "#{path}: #{parsed.errors.first.message}" unless parsed.success?

    parsed.value.statements.body.grep(Prism::ModuleNode).find { |node| node.constant_path.slice == name }
  end

  def metadata_keyword?(parameters)
    (parameters&.keywords || []).any? do |keyword|
      keyword.is_a?(Prism::OptionalKeywordParameterNode) && keyword.name == :metadata
    end
  end
end

BuildRoutes.new(*ARGV).run if $PROGRAM_NAME == __FILE__
