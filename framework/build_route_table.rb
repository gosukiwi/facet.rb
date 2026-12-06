# frozen_string_literal: true

require_relative 'route_paths'
require_relative 'build_route_middleware'
require_relative 'route_settings'

# Builds the ordered route cases and attaches each route's generated response.
class BuildRouteTable
  PARAMETER_SEGMENT = Facet::PARAMETER_SEGMENT
  METADATA = '    metadata = content.is_a?(HTML::Fragment) ? content.metadata : nil'

  # The request match and generated response for one method and path.
  Route = Data.define(:method, :path, :parts, :condition, :captures, :body) do
    def pattern = "/#{parts.join('/')}"
  end

  attr_reader :constraints

  def initialize(views, layout_metadata, declarations)
    @views = views
    @layout_metadata = layout_metadata
    @declarations = declarations
    @settings = RouteSettings.new(declarations)
    @routes = {}
    @constraints = {}
  end

  def build(pages, handlers)
    @middleware = BuildRouteMiddleware.new(@declarations)
    @middleware.validate
    pages.each { |path| add_page(path) }
    handlers.each { |path| add_handlers(path) }
    @routes.values
  end

  def self.segments(directory) = directory == '.' ? [] : directory.split('/')

  private

  def add_page(path)
    directory = File.dirname(path)
    body = ['response = request.render do', "  content = #{@views.fetch(path)}.render(request)",
            '  unless content.nil?', *apply_layouts(directory), '    Response.html(content)', '  end', 'end',
            'response = request.not_found if response.nil?']
    register('GET', path, body, 'response')
  end

  def apply_layouts(directory)
    layouts = layout_paths(directory)
    body = layouts.any? { |layout| @layout_metadata.fetch(layout) } ? [METADATA] : []
    body.concat(layouts.map { |layout| layout_render(layout) })
  end

  def layout_render(layout)
    name = @views.fetch(layout)
    call = "#{name}.render(content, request)"
    return "    content = #{call}" unless @layout_metadata.fetch(layout)

    "    content = metadata ? #{name}.render(content, request, metadata: metadata) : #{call}"
  end

  def add_handlers(path)
    directory = File.dirname(path)
    file = @declarations.fetch(directory)
    file.handlers.each do |definition|
      method = definition.name
      register(method.to_s.upcase, path, [], "#{file.name}.#{method}(request)")
    end
  end

  def route_body(directory, method, body, expression, cache)
    middleware = @middleware.source_for(directory, method) { |result| response_return(result, cache) }
    middleware + body + [response_return(expression, cache)]
  end

  def response_return(expression, cache)
    expression = "request.commit_session(#{expression})"
    return "return #{expression}" unless cache

    "response = #{expression}; return response.cache_control.empty? ? " \
      "Response.copy(response, cache_control: #{cache.dump}) : response"
  end

  def register(method, path, body, expression)
    directory = File.dirname(path)
    parts = self.class.segments(directory)
    settings = @settings.for(directory)
    shape, condition, captures = match(parts, settings['constraints'] || {})
    key = [method, shape]
    raise "Duplicate #{method} route in #{@routes.fetch(key).path} and #{path}" if @routes.key?(key)

    body = route_body(directory, method, body, expression, settings['cache_control'])
    @routes[key] = Route.new(method, path, parts, condition, captures, body)
  end

  def match(parts, constraints)
    return [[], 'path == "/"', '{}'] if parts.empty?

    shape, conditions, captures, checks = parts.each_with_index.map do |part, index|
      match_segment(part, index, constraints)
    end.transpose
    conditions.unshift("parts.length == #{parts.length}")
    conditions.concat(checks.compact)
    [shape, conditions.join(' && '), "{#{captures.compact.join(', ')}}"]
  end

  def match_segment(segment, index, constraints)
    parameter = segment[PARAMETER_SEGMENT, 1]
    field = "parts[#{index}]"
    return [segment, "#{field} == #{segment.dump}", nil, nil] unless parameter

    rule = constraints[parameter]
    check = "#{constraint_name(rule)}.match?(#{field})" if rule
    [:dynamic, "!#{field}.empty?", "#{parameter.dump} => #{field}", check]
  end

  def constraint_name(rule)
    @constraints[rule] ||= "ROUTE_CONSTRAINT_#{@constraints.length + 1}"
  end

  def layout_paths(directory)
    parts = self.class.segments(directory)
    paths = parts.length.downto(0).map { |length| File.join(*parts.take(length), 'layout.rbx') }
    paths.select { |path| @views.key?(path) }
  end
end
