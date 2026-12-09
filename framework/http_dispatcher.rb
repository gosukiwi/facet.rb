# frozen_string_literal: true

module HTTP
  # Dispatches complete requests using an app build and its route table.
  class Dispatcher
    def initialize(build, operations, dev_version = '', routes = Routes)
      @build = build
      @operations = operations
      @dev_version = dev_version
      @routes = routes
    end

    def read_request(socket, origin)
      input = RequestBuffer.new(origin)
      loop do
        head = input.next_head
        return head.error || dispatch(head, input.take_body(head)) if head && input.ready?(head)

        input.append(socket.readpartial(8192))
      end
    rescue EOFError
      input.empty? ? nil : Response.text('Bad request', 400)
    end

    def dispatch(head, body, report = nil)
      path, query = head.target.split('?', 2)
      path = Facet::BasePath.strip(path)
      return rejected(report, 'Not found', 404) unless path
      return dispatch_write(head, path, query, body, report) if RequestHead::WRITE_METHODS.include?(head.method)
      return dispatch_asset(path, report) if asset_request?(head, path)

      dispatch_read(head, path, query, report)
    end

    private

    def asset_request?(head, path)
      head.method == 'GET' && (version_path?(path) || path.start_with?('/assets/'))
    end

    def version_path?(path)
      !@dev_version.empty? && path.eql?(Facet::DevVersion::PATH)
    end

    def dispatch_asset(path, report)
      report.route = 'asset' if report
      return Response.text(@dev_version) if version_path?(path)

      HTTP.asset(@build, path.delete_prefix('/assets/'))
    end

    def dispatch_write(head, path, query, body, report)
      form = parse_form(body)
      return rejected(report, 'Invalid form data', 400) unless form

      report_write_query(report, query) if report && query
      dispatch_route(head, path, form, report)
    end

    def parse_form(body)
      Facet::FormData.new(HTTP.form_pairs(body))
    rescue ArgumentError
      nil
    end

    def report_write_query(report, query)
      pairs = query_pairs(query)
      report.query_pairs = pairs if pairs
    end

    def query_pairs(query)
      query.nil? ? [] : HTTP.form_pairs(query)
    rescue ArgumentError
      nil
    end

    def dispatch_read(head, path, query, report)
      pairs = query_pairs(query)
      return rejected(report, 'Invalid query', 400) unless pairs

      report.query_pairs = pairs if report
      response = dispatch_route(head, path, pairs.to_h, report)
      head.method == 'GET' && !@dev_version.empty? ? HTTP.with_live_reload(response, @dev_version) : response
    end

    def dispatch_route(head, path, fields, report)
      accept = head.headers.fetch('accept', '')
      cookie = head.headers.fetch('cookie', '')
      if report
        @routes.dispatch(head.method, path, fields, @operations, accept, cookie, report)
      else
        @routes.dispatch(head.method, path, fields, @operations, accept, cookie)
      end
    end

    def rejected(report, message, status)
      report.route = 'rejected' if report
      Response.text(message, status)
    end
  end
end
