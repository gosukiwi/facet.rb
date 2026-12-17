# frozen_string_literal: true

class RBX
  # Resolves imports, uid calls, and render and mail scopes without moving source locations.
  module Rewrites # rubocop:disable Metrics/ModuleLength
    private

    def import_edits(program)
      replacements = []
      each_node(program) do |node|
        next unless import_call?(node)

        literal = import_argument(node)
        location = literal.location
        resolved = yield(literal.unescaped, location.start_line)
        replacements << [location.start_offset, location.length, resolved.dump]
      end
      replacements
    end

    def import_call?(node)
      node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :require_relative
    end

    def import_argument(node)
      arguments = node.arguments&.arguments || []
      literal = arguments.first
      return literal if arguments.length == 1 && literal.is_a?(Prism::StringNode)

      raise "#{@path}:#{node.location.start_line}: require_relative needs a literal path in RBX"
    end

    def uid_call_edits(program)
      edits = []
      each_node(program) do |node|
        next unless node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :uid

        location = node.message_loc
        edits << [location.start_offset, location.length, '::HTML.uid']
      end
      edits
    end

    def method_scope_edits(program, mail: false)
      edits = []
      each_node(program) do |node|
        next unless node.is_a?(Prism::DefNode)

        wrap_render = method_has_markup?(node)
        wrap_mail = mail && node.name == :render
        next unless wrap_render || wrap_mail

        edits.concat(method_scope_edits_for(node, wrap_render, wrap_mail))
      end
      edits
    end

    def method_has_markup?(node)
      first = node.location.start_line
      last = node.location.end_line
      @markup_lines.any? { |line| line.between?(first, last) }
    end

    def method_scope_edits_for(node, wrap_render, wrap_mail)
      wrappers = []
      wrappers << render_scope_wrapper(node) if wrap_render
      wrappers << mail_scope_wrapper(node) if wrap_mail
      start, finish = combine_wrappers(wrappers)
      mail_edits = wrap_mail ? mail_defaults(node.parameters, wrappers.last[:start], wrappers.last[:finish]) : []
      mail_edits + method_body_edits(node, start, finish)
    end

    def combine_wrappers(wrappers)
      [wrappers.map { |wrapper| wrapper[:start] }.join,
       wrappers.reverse.map { |wrapper| wrapper[:finish] }.join]
    end

    def render_scope_wrapper(node)
      previous = unique_local(node, '__facet_previous_render_scope')
      call_site = method_call_site(node)
      {
        start: "; #{previous} = ::HTML::Scope.push_method_scope(#{call_site.dump}); begin; ",
        finish: "; end; ensure; ::HTML::Scope.restore_scope(#{previous}); "
      }
    end

    def mail_scope_wrapper(node)
      previous = unique_local(node, '__facet_previous_mail_render')
      {
        start: "; #{previous} = ::Fiber[:facet_mail_render]; ::Fiber[:facet_mail_render] = true; begin; ",
        finish: "; end; ensure; ::Fiber[:facet_mail_render] = #{previous}; "
      }
    end

    def unique_local(node, base)
      previous = base
      previous += '_' while node.locals.include?(previous.to_sym)
      previous
    end

    def method_call_site(node)
      location = node.location
      offset = (source_line_offsets[location.start_line - 1] || 0) + location.start_column
      "#{@path}:#{offset}"
    end

    def source_line_offsets
      @source_line_offsets ||= begin
        offsets = [0]
        @source.bytes.each_with_index { |byte, index| offsets << index + 1 if byte == 10 }
        offsets
      end
    end

    def mail_defaults(parameters, start, finish)
      return [] unless parameters

      # Default arguments run before the method body establishes the mail scope.
      defaults = parameters.optionals + parameters.keywords.grep(Prism::OptionalKeywordParameterNode)
      defaults.flat_map do |parameter|
        location = parameter.value.location
        [[location.start_offset, 0, "(begin#{start}"], [location.end_offset, 0, "#{finish}end)"]]
      end
    end

    def method_body_edits(node, start, finish)
      if node.equal_loc
        [[node.equal_loc.start_offset, node.equal_loc.length, start],
         [node.location.end_offset, 0, "#{finish}end"]]
      else
        header = node.rparen_loc || node.parameters&.location || node.name_loc
        [[header.end_offset, 0, start], [node.end_keyword_loc.start_offset, 0, finish]]
      end
    end
  end
  private_constant :Rewrites
end
