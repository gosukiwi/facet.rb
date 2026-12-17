# frozen_string_literal: true

class RBX
  # Resolves imports, uid calls, render and mail scopes, and direct call scopes without moving source locations.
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

    def invocation_edits(program, helpers)
      edits = []
      record_invocation_calls(program, [], helpers, edits)
      edits
    end

    def record_invocation_calls(node, ancestors, helpers, edits)
      record_invocation_call(node, ancestors, helpers, edits)
      node.compact_child_nodes.each do |child|
        record_invocation_calls(child, ancestors + [node], helpers, edits)
      end
    end

    def record_invocation_call(node, ancestors, helpers, edits)
      return unless node.is_a?(Prism::CallNode)
      return if component_invocation_target?(node, ancestors)
      return if default_value_call?(node, ancestors)

      target = direct_invocation_target(node, helpers)
      return unless target

      location = node.location
      prefix, suffix = invocation_wrapper_parts(node, target)
      edits << [location.start_offset, 0, prefix]
      edits << [location.end_offset, 0, suffix]
    end

    def invocation_wrapper_parts(node, target)
      offset = node.location.start_offset
      token = "__facet_invocation_#{offset}"
      call_site = "#{@path}:c#{offset}"
      development = @development ? 'true' : 'false'
      prefix = "(begin; #{token} = HTML.component_invocation(#{call_site.dump}, nil, #{target.dump}, " \
               "development: #{development}); begin; "
      suffix = "; ensure; HTML.finish_component_invocation(#{token}); end; end)"
      [prefix, suffix]
    end

    def default_value_call?(node, ancestors)
      parent = ancestors[-1]
      return false unless default_parameter_node?(parent)

      parent.value.equal?(node)
    end

    def default_parameter_node?(node)
      node.is_a?(Prism::OptionalKeywordParameterNode) || node.is_a?(Prism::OptionalParameterNode)
    end

    def direct_invocation_target(node, helpers)
      return node.receiver.slice if node.name == :render && constant_receiver?(node.receiver)
      return unless helpers.include?(node.name)
      return unless node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)

      node.name.to_s
    end

    def constant_receiver?(receiver)
      receiver.is_a?(Prism::ConstantReadNode) || receiver.is_a?(Prism::ConstantPathNode)
    end

    def component_invocation_target?(node, ancestors)
      statements = ancestors[-1]
      block = ancestors[-2]
      call = ancestors[-3]
      direct_block_call?(node, statements, block) && component_invocation_call?(call)
    end

    def direct_block_call?(node, statements, block)
      statements.is_a?(Prism::StatementsNode) &&
        statements.body.length == 1 &&
        statements.body.first.equal?(node) &&
        block.is_a?(Prism::BlockNode) &&
        block.body.equal?(statements)
    end

    def component_invocation_call?(node)
      node.is_a?(Prism::CallNode) &&
        node.name == :component_invocation &&
        html_receiver?(node.receiver)
    end

    def local_helper_names(program)
      names = {}
      each_node(program) do |node|
        next unless node.is_a?(Prism::DefNode)
        next if %i[render uid].include?(node.name)

        names[node.name] = true if method_has_markup?(node) && !keyed_root_helper?(node)
      end
      names
    end

    def keyed_root_helper?(node)
      expression = node.body
      expression = expression.body.last if expression.is_a?(Prism::StatementsNode)
      expression = expression.arguments&.arguments&.first if expression.is_a?(Prism::ReturnNode)
      keyed_markup_call?(expression)
    end

    def keyed_markup_call?(node)
      return false unless node.is_a?(Prism::CallNode) && html_receiver?(node.receiver)
      return true if node.name == :scoped_html_element
      return keyed_component_call?(node) if node.name == :component_invocation
      return keyed_markup_call?(first_argument(node)) if node.name == :mail_child

      false
    end

    def keyed_component_call?(node)
      key = node.arguments&.arguments&.[](1)
      !key.nil? && !key.is_a?(Prism::NilNode)
    end

    def first_argument(node)
      node.arguments&.arguments&.first
    end

    def html_receiver?(receiver)
      receiver.is_a?(Prism::ConstantReadNode) && receiver.name == :HTML
    end

    def method_scope_edits(program, helpers, mail: false)
      edits = []
      each_node(program) do |node|
        next unless node.is_a?(Prism::DefNode)

        wrap_render = node.name == :render || method_has_markup?(node)
        wrap_mail = mail && node.name == :render
        next unless wrap_render || wrap_mail

        edits.concat(method_scope_edits_for(node, wrap_render, wrap_mail, helpers))
      end
      edits
    end

    def method_has_markup?(node)
      first = node.location.start_line
      last = node.location.end_line
      @markup_lines.any? { |line| line.between?(first, last) }
    end

    def method_scope_edits_for(node, wrap_render, wrap_mail, helpers)
      wrappers = []
      wrappers << render_scope_wrapper(node) if wrap_render
      wrappers << mail_scope_wrapper(node) if wrap_mail
      start = "; #{scope_setup(wrappers)}; begin; "
      finish = "; end; ensure; #{scope_restore(wrappers)} "
      default_edits = default_wrappers(node, wrappers, helpers)
      default_edits + method_body_edits(node, start, finish)
    end

    def render_scope_wrapper(node)
      call_site = method_call_site(node)
      {
        kind: :render,
        state: unique_local(node, '__facet_render_scope_state'),
        push: "::HTML::Scope.push_method_scope(#{call_site.dump})"
      }
    end

    def mail_scope_wrapper(node)
      {
        kind: :mail,
        state: unique_local(node, '__facet_mail_render_state')
      }
    end

    def scope_setup(wrappers)
      wrappers.map do |wrapper|
        state = wrapper[:state]
        push = if wrapper[:kind] == :mail
                 "#{state} << ::Fiber[:facet_mail_render]; ::Fiber[:facet_mail_render] = true"
               else
                 "#{state} << #{wrapper[:push]}"
               end
        "#{state} ||= []; if #{state}.empty?; #{push}; end"
      end.join('; ')
    end

    def scope_restore(wrappers)
      wrappers.map do |wrapper|
        state = wrapper[:state]
        "#{wrapper_restore(wrapper, "#{state}.pop")} unless #{state}.empty?"
      end.join('; ')
    end

    def wrapper_restore(wrapper, value)
      case wrapper[:kind]
      when :render then "::HTML::Scope.restore_scope(#{value})"
      else "::Fiber[:facet_mail_render] = #{value}"
      end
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

    def default_wrappers(node, wrappers, helpers)
      parameters = node.parameters
      return [] unless parameters && !wrappers.empty?

      defaults = parameters.optionals + parameters.keywords.grep(Prism::OptionalKeywordParameterNode)
      defaults.flat_map { |parameter| default_wrapper_edits(node, parameter, wrappers, helpers) }
    end

    def default_wrapper_edits(node, parameter, wrappers, helpers)
      value = parameter.value
      target = value.is_a?(Prism::CallNode) && direct_invocation_target(value, helpers)
      start, finish = default_wrapper_boundaries(node, wrappers, value, target)
      location = value.location
      [[location.start_offset, 0, start], [location.end_offset, 0, finish]]
    end

    def default_wrapper_boundaries(node, wrappers, value, target)
      ok_local = unique_local(node, '__facet_default_scope_ok')
      result = unique_local(node, '__facet_default_scope_result')
      start = default_wrapper_start(wrappers, ok_local, result)
      prefix, suffix = target ? invocation_wrapper_parts(value, target) : ['', '']
      [start + prefix, "#{suffix}#{default_wrapper_finish(ok_local, wrappers, result)}"]
    end

    def default_wrapper_start(wrappers, ok_local, result)
      "(begin; #{scope_setup(wrappers)}; #{ok_local} = false; #{result} = nil; begin; #{result} = "
    end

    def default_wrapper_finish(ok_local, wrappers, result)
      "; #{ok_local} = true; ensure; #{scope_restore(wrappers)} unless #{ok_local}; end; #{result}; end)"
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
