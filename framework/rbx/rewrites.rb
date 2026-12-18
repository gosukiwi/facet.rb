# frozen_string_literal: true

class RBX
  # Resolves imports, uid calls, and render/mail scope wrappers without moving source locations.
  module Rewrites
    private

    def import_edits(program)
      replacements = []
      each_node(program) do |node|
        next unless node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :require_relative

        literal = import_argument(node)
        path = yield(literal.unescaped, literal.location.start_line)
        replacements << [literal.location.start_offset, literal.location.length, path.dump]
      end
      replacements
    end

    def import_argument(node)
      arguments = node.arguments&.arguments || []
      return arguments.first if arguments.length == 1 && arguments.first.is_a?(Prism::StringNode)

      raise "#{@path}:#{node.location.start_line}: require_relative needs a literal path in RBX"
    end

    def scope_edits(program, mail: false)
      edits = []
      collect_scope_edits(program, [], mail, edits)
      each_node(program) { |node| edits.concat(method_edits(node, mail)) if node.is_a?(Prism::DefNode) }
      edits
    end

    def method_edits(node, mail)
      wrappers = method_wrappers(node, mail)
      return [] if wrappers.empty?

      method_body_edits(node, "; #{scope_setup(wrappers)}; begin; ", "; end; ensure; #{scope_restore(wrappers)} ")
    end

    def collect_scope_edits(node, ancestors, mail, edits)
      case node
      when Prism::CallNode
        edits << [node.message_loc.start_offset, node.message_loc.length, '::HTML.uid'] if
          node.receiver.nil? && node.name == :uid
      when Prism::OptionalKeywordParameterNode, Prism::OptionalParameterNode
        record_default_edits(node, ancestors, mail, edits)
      end
      node.compact_child_nodes.each { |child| collect_scope_edits(child, ancestors + [node], mail, edits) }
    end

    def record_default_edits(parameter, ancestors, mail, edits)
      def_node = ancestors[-2]
      return unless ancestors[-1].is_a?(Prism::ParametersNode) && def_node.is_a?(Prism::DefNode)

      wrappers = method_wrappers(def_node, mail, default_expression: true)
      return if wrappers.empty?

      ok_local, result_local = %w[ok result].map { |name| unique_local(def_node, "__facet_default_scope_#{name}") }
      location = parameter.value.location
      edits.push([location.start_offset, 0, default_scope_start(wrappers, ok_local, result_local)],
                 [location.end_offset, 0, default_scope_finish(wrappers, ok_local, result_local)])
    end

    def default_scope_start(wrappers, ok_local, result_local)
      "(begin;#{scope_setup(wrappers)};#{ok_local}=false;#{result_local}=nil;begin;#{result_local}="
    end

    def default_scope_finish(wrappers, ok_local, result_local)
      "; #{ok_local} = true; ensure; unless #{ok_local}; #{scope_restore(wrappers)}; end; end; #{result_local}; end)"
    end

    def method_has_markup?(node)
      @markup_lines.any? { |line| line.between?(node.location.start_line, node.location.end_line) }
    end

    def render_method?(node) = node.name == :render || method_has_markup?(node)

    def method_wrappers(node, mail, default_expression: false)
      render = render_method?(node)
      return [] if default_expression && @client && node.name == :render

      wrappers = render ? [[:render, unique_local(node, '__facet_render_scope_state'), method_call_site(node)]] : []
      wrappers << [:mail, unique_local(node, '__facet_mail_render_state'), nil] if mail && node.name == :render
      wrappers
    end

    def scope_setup(wrappers) = wrappers.map { |wrapper| scope_enter(*wrapper) }.join('; ')

    def scope_enter(kind, state, call_site)
      if kind == :mail
        "#{state} ||= []; if #{state}.empty?; #{state} << ::Fiber[:facet_mail_render]; " \
          '::Fiber[:facet_mail_render] = true; end'
      else
        "#{state} ||= []; if #{state}.empty?; #{state} << ::HTML::Scope.push_method_scope(#{call_site.dump}); end"
      end
    end

    def scope_restore(wrappers)
      wrappers.map do |kind, state,|
        expression = kind == :mail ? '::Fiber[:facet_mail_render] = ' : '::HTML::Scope.restore_scope('
        "#{expression}#{state}.pop#{kind == :mail ? '' : ')'} unless #{state}.empty?"
      end.join('; ')
    end

    def unique_local(node, base)
      base += '_' while node.locals.include?(base.to_sym)
      base
    end

    def method_call_site(node)
      "#{@path}:#{(source_line_offsets[node.location.start_line - 1] || 0) + node.location.start_column}"
    end

    def source_line_offsets
      @source_line_offsets ||= @source.bytes.each_with_index.with_object([0]) do |(byte, index), offsets|
        offsets << index + 1 if byte == 10
      end
    end

    def method_body_edits(node, start, finish)
      if node.equal_loc
        return [[node.equal_loc.start_offset, node.equal_loc.length, start],
                [node.location.end_offset, 0, "#{finish}end"]]
      end

      header = node.rparen_loc || node.parameters&.location || node.name_loc
      [[header.end_offset, 0, start], [node.end_keyword_loc.start_offset, 0, finish]]
    end
  end
  private_constant :Rewrites
end
