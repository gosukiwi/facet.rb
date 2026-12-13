# frozen_string_literal: true

require_relative '../route_paths'

# Emits the method that dispatches matched routes and the generated fallback views.
class BuildRouteDispatch
  DISPATCH = <<~'RUBY'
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

  REQUEST = 'Request.new(accept, cookies, slot.session_config, request_id, operations: slot.operations, ' \
            'rate_limit_store: slot.rate_limit_store, params: %<params>s, query_params: query, ' \
            'form: form, method: method, path: path)'

  def initialize(routes, views, constraints)
    @routes = routes
    @views = views
    @constraints = constraints
  end

  def source
    dispatch = [dispatch_prefix, *ordered.flat_map { |route| dispatch_route(route) }]
    fallback = ["    request = #{format(REQUEST, params: 'query')}",
                '    request.commit_session(request.not_found)', '  end', '']
    (dispatch + fallback + not_found + error_view + ['end', '']).join("\n")
  end

  private

  def dispatch_prefix
    constants = @constraints.map { |regexp, name| "  #{name} = Regexp.new(#{regexp.source.dump}, #{regexp.options})" }
    prefix = (['module Routes'] + constants).join("\n")
    DISPATCH.sub('module Routes') { prefix }.chomp
  end

  def ordered
    @routes.sort_by do |route|
      route.parts.map { |segment| Facet::PARAMETER_SEGMENT.match?(segment) ? 1 : 0 }
    end
  end

  def dispatch_route(route)
    params = route.method == 'GET' ? "query.merge(#{route.captures})" : route.captures
    ["    if method == #{route.method.dump} && #{route.condition}",
     "      report.match(#{route.pattern.dump}) if report", "      request = #{format(REQUEST, params: params)}",
     *route.body.map { |line| "      #{line}" }, '    end']
  end

  def not_found
    body = @views.key?('not-found.rbx') ? custom_not_found : ['    Response.text("Not found", 404)']
    ['  def self.not_found(request)', *body, '  end', '']
  end

  def custom_not_found
    layout = "    content = #{@views.fetch('layout.rbx')}.render(content, request)" if @views.key?('layout.rbx')
    ['    return Response.text("Not found", 404).with_vary_accept if request.accepts_json?',
     "    content = #{@views.fetch('not-found.rbx')}.render", layout,
     '    Response.html(content, 404).with_vary_accept'].compact
  end

  def error_view
    body = @views.key?('error.rbx') ? "    #{@views.fetch('error.rbx')}.render" : '    nil'
    ['  def self.error_view', body, '  end']
  end
end
