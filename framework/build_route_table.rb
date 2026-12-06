# frozen_string_literal: true

require_relative 'route_paths'
require_relative 'build_route_middleware'

# Builds the ordered route cases and attaches each route's generated response.
class BuildRouteTable
  PARAMETER_SEGMENT = Facet::PARAMETER_SEGMENT
  METADATA = '    metadata = content.is_a?(HTML::Fragment) ? content.metadata : nil'

  # The request match and generated response for one method and path.
  Route = Data.define(:method, :path, :parts, :condition, :captures, :body) do
    def pattern = "/#{parts.join('/')}"
  end

  def initialize(views, layout_metadata, declarations)
    @views = views
    @layout_metadata = layout_metadata
    @declarations = declarations
    @routes = {}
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
    body = middleware_body(directory, 'GET')
    body += ['response = request.render do', "  content = #{@views.fetch(path)}.render(request)",
             '  unless content.nil?', *apply_layouts(directory), '    Response.html(content)', '  end', 'end',
             'response = request.not_found if response.nil?',
             response_return('request.commit_session(response)', settings_for(directory))]
    register('GET', path, body)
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
    settings = settings_for(directory)
    file.handlers.each do |definition|
      method = definition.name
      body = middleware_body(directory, method.to_s.upcase)
      body << response_return("request.commit_session(#{file.name}.#{method}(request))", settings)
      register(method.to_s.upcase, path, body)
    end
  end

  def middleware_body(directory, method)
    @middleware.for(directory).filter_map do |name, selector, owner|
      next unless selector == :all || selector.to_s.upcase == method

      ["middleware_response = #{owner}.#{name}(request)",
       'unless middleware_response.nil?',
       '  raise "invalid middleware response" unless middleware_response.is_a?(Response)',
       "  #{response_return('request.commit_session(middleware_response)', settings_for(directory))}",
       'end']
    end.flatten
  end

  def settings_for(directory)
    parts = self.class.segments(directory)
    (0..parts.length).each_with_object({}) do |length, result|
      dir = length.zero? ? '.' : File.join(*parts.take(length))
      settings = @declarations[dir]&.settings
      result.merge!(settings) if settings
    end
  end

  def response_return(expression, settings)
    cache = settings['cache_control']
    return "return #{expression}" unless cache

    "response = #{expression}; return response.cache_control.empty? ? " \
      "Response.copy(response, cache_control: #{cache.dump}) : response"
  end

  def register(method, path, body)
    parts = self.class.segments(File.dirname(path))
    condition, captures = match(parts)
    key = [method, condition]
    raise "Duplicate #{method} route in #{@routes.fetch(key).path} and #{path}" if @routes.key?(key)

    @routes[key] = Route.new(method, path, parts, condition, captures, body)
  end

  def match(parts)
    return ['path == "/"', '{}'] if parts.empty?

    cases = parts.each_with_index.map { |part, index| match_segment(part, index) }
    conditions = ["parts.length == #{parts.length}", *cases.map(&:first)]
    [conditions.join(' && '), "{#{cases.filter_map(&:last).join(', ')}}"]
  end

  def match_segment(segment, index)
    parameter = segment[PARAMETER_SEGMENT, 1]
    field = "parts[#{index}]"
    return ["#{field} == #{segment.dump}", nil] unless parameter

    ["!#{field}.empty?", "#{parameter.dump} => #{field}"]
  end

  def layout_paths(directory)
    parts = self.class.segments(directory)
    paths = parts.length.downto(0).map { |length| File.join(*parts.take(length), 'layout.rbx') }
    paths.select { |path| @views.key?(path) }
  end
end
