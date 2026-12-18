# frozen_string_literal: true

class RBX
  # Validates a client render and promotes it into server and browser entry points.
  class ClientView
    include SourceEdits
    include ClientEntry
    include ClientJsHandlers
    include ClientRequestHandlers

    Events = Data.define(:handlers, :request_start, :types)

    def initialize(path, program, options, events, source_positions)
      @path = path
      @program = program
      @options = options
      @events = events
      @source_positions = source_positions
    end

    def rewrite(output, roots, edits)
      owner, render = render_method
      @methods = instance_methods(owner).to_h { |method| [method.name, method] }
      handlers = render_handlers(@methods)
      edits.concat(mount_edits(render, roots))
      keywords = render_keywords(render)
      name = owner.constant_path.slice
      component = write_browser(output, edits, name, keywords, handlers)
      append_server_entry(output, edits, name, keywords, render)
      component
    end

    private

    def append_server_entry(output, edits, name, keywords, render)
      edits << [output.bytesize, 0, server_entry(name, keywords, edits, root_call_site(render))]
    end

    def render_method
      renders = @program.statements.body.grep(Prism::ClassNode).flat_map do |owner|
        instance_methods(owner).filter_map { |method| [owner, method] if method.name == :render }
      end
      owner, render = renders.first
      unless renders.length == 1 && render.body.is_a?(Prism::StatementsNode)
        raise "#{@path}: a client view needs one class with an instance render method"
      end

      [owner, render]
    end

    def instance_methods(owner)
      body = owner.body
      return [] unless body.is_a?(Prism::StatementsNode)

      body.body.grep(Prism::DefNode).select { |method| method.receiver.nil? }
    end

    def render_handlers(methods)
      handlers = @events.handlers + request_handlers(methods)
      validate_handlers(methods, handlers)
      validate_js_handlers(methods)
      handlers
    end

    def validate_handlers(methods, handlers)
      handlers.uniq.each do |handler|
        raise "#{@path}: unknown event handler #{handler}" unless methods.key?(handler.to_sym)
      end
      @events.request_start.each do |handler|
        parameters = methods.fetch(handler.to_sym).parameters
        if parameters && !parameters.compact_child_nodes.empty?
          raise "#{@path}: on_request_start handler #{handler} must take no parameters"
        end
      end
    end

    def render_keywords(render)
      parameters = render.parameters
      keywords = parameters&.keywords || []
      if (parameters && parameters.compact_child_nodes != keywords) || keywords.any? { |prop| prop.name == :value }
        raise "#{@path}:#{render.location.start_line}: client render takes keyword props other than value"
      end

      keywords
    end

    def write_browser(output, edits, name, keywords, handlers)
      target = @options.browser_output
      return unless target

      entry = browser_entry(name, keywords, @methods, handlers)
      File.write(target, apply_edits(output, edits + [[output.bytesize, 0, entry]]))
      Facet::BrowserComponent.new(@options.client, target, name)
    end

    def root_call_site(render)
      @source_positions.node_call_site(render)
    end

    def mount_edits(render, roots)
      opening = root_opening(render, roots)
      attributes = " + HTML.attribute(\"data-ruby-component\", #{@options.client.dump})" \
                   ", HTML.attribute(\"data-ruby-events\", #{@events.types.uniq.join(' ').dump})"
      [[opening, 0, attributes], [0, 0, "require \"json\"\n"]]
    end

    def root_opening(render, roots)
      expression = last_render_expression(render)
      tag, opening = roots[expression&.location&.start_offset]
      return opening if opening && tag.match?(/\A<[a-z]/) && root_count(render.body.location, roots) == 1

      raise "#{@path}:#{render.location.start_line}: client render must end with one root HTML tag"
    end

    def last_render_expression(render)
      expression = render.body.body.last
      return expression unless expression.is_a?(Prism::ReturnNode)

      expression.arguments&.arguments&.first
    end

    def root_count(body, roots)
      roots.keys.count { |offset| offset >= body.start_offset && offset < body.end_offset }
    end
  end
  private_constant :ClientView
end
