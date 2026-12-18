# frozen_string_literal: true

class RBX
  # Resolves imports, uid calls, and method/default scope transactions without moving source locations.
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
      @markup_methods = markup_methods(program)
      edits = []
      collect_scope_edits(program, [], mail, edits)
      each_node(program) { |node| edits.concat(method_edits(node, mail)) if node.is_a?(Prism::DefNode) }
      edits
    end

    def method_edits(node, mail)
      state = method_scope_state(node, mail)
      return [] unless state

      state_local, call_site, mail_flag = state
      start = "; #{method_state_init(state_local, call_site, mail_flag)}; #{state_local}.enter; begin; "
      method_body_edits(node, start, "; end; ensure; #{state_local}.leave; ")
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

      state = method_scope_state(def_node, mail)
      return unless state

      state_local, call_site, mail_flag = state
      location = parameter.value.location
      edits.push([location.start_offset, 0, default_scope_start(state_local, call_site, mail_flag)],
                 [location.end_offset, 0, ') })'])
    end

    def default_scope_start(state_local, call_site, mail_flag)
      "(#{method_state_init(state_local, call_site, mail_flag)}; #{state_local}.evaluate_default { ("
    end

    def markup_methods(program)
      defs = []
      each_node(program) { |node| defs << node if node.is_a?(Prism::DefNode) }
      marked = {}.compare_by_identity
      @markup_spans.each { |span_start, span_end| mark_span_owner(marked, defs, span_start, span_end) }
      marked
    end

    def mark_span_owner(marked, defs, span_start, span_end)
      owner = defs.select { |node| contains_span?(node, span_start, span_end) }
                  .min_by { |node| node.location.end_offset - node.location.start_offset }
      marked[owner] = true if owner
    end

    def contains_span?(node, span_start, span_end)
      node.location.start_offset <= span_start && span_end <= node.location.end_offset
    end

    def method_has_markup?(node)
      @markup_methods.key?(node)
    end

    def render_method?(node) = node.name == :render || method_has_markup?(node)

    def method_scope_state(node, mail)
      return unless render_method?(node)

      [unique_local(node, '__facet_render_scope_state'), node_call_site(node), mail && node.name == :render]
    end

    def method_state_init(state_local, call_site, mail_flag)
      "#{state_local} ||= ::HTML::Scope::MethodState.new(#{call_site.dump}, mail: #{mail_flag})"
    end

    def unique_local(node, base)
      base += '_' while node.locals.include?(base.to_sym)
      base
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
