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
        path, helpers = import_resolution(yield(literal.unescaped, location.start_line))
        merge_helper_maps!(@imported_helpers, helpers)
        replacements << [location.start_offset, location.length, path.dump]
      end
      replacements
    end

    def import_resolution(resolved)
      if resolved.is_a?(ImportResolution)
        [resolved.path, resolved.helpers]
      elsif resolved.is_a?(Array)
        [resolved[0], resolved[1]]
      else
        [resolved, nil]
      end
    end

    def empty_helper_map
      { names: {}, qualified: {} }
    end

    def merge_helper_maps!(target, source)
      return target unless source

      target[:names].merge!(source[:names] || {})
      (source[:qualified] || {}).each do |path, methods|
        (target[:qualified][path] ||= {}).merge!(methods)
      end
      target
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

    CallRewrite = Struct.new(:node, :ancestors, :offset, :index, :assignments, :call_edits)

    def scope_edits(program, helpers, mail: false, base_edits: [])
      @scope_helpers = helpers
      @scope_mail = mail
      @scope_base_edits = base_edits
      build_scope_edits(program, base_edits)
    ensure
      @scope_helpers = @scope_mail = @scope_base_edits = nil
    end

    def build_scope_edits(program, base_edits)
      edits = []
      replaced = []
      record_scope_edits(program, [], edits, replaced)
      consumed = base_edits.select { |edit| replaced.any? { |range| base_edit_covered?(range, edit) } }
      [edits, consumed]
    end

    def base_edit_covered?(range, edit)
      range[0] <= edit[0] && edit[0] + edit[1] <= range[1]
    end

    def record_scope_edits(node, ancestors, edits, replaced)
      return if base_edit_for(node)
      return record_uid_edit(node, ancestors, edits, replaced) if uid_call_node?(node)
      return if record_direct_invocation_edit(node, ancestors, edits, replaced)
      return if record_default_value_edit(node, ancestors, edits, replaced)

      record_child_scope_edits(node, ancestors, edits, replaced)
    end

    def record_uid_edit(node, ancestors, edits, replaced)
      location = node.message_loc
      edits << [location.start_offset, location.length, '::HTML.uid']
      record_child_scope_edits(node, ancestors, edits, replaced)
    end

    def record_direct_invocation_edit(node, ancestors, edits, replaced)
      return false unless node.is_a?(Prism::CallNode) && !component_invocation_target?(node, ancestors)

      target = direct_invocation_target(node, @scope_helpers, ancestors)
      return false unless target

      location = node.location
      edits << [location.start_offset, location.length, direct_invocation_replacement(node, ancestors, target)]
      replaced << [location.start_offset, location.end_offset]
      true
    end

    def record_default_value_edit(node, ancestors, edits, replaced)
      return false unless default_parameter_node?(node)

      def_node = enclosing_def_node(ancestors)
      return false unless def_node

      wrappers = method_wrappers(def_node, @scope_mail)
      return false if wrappers.empty?

      value = node.value
      edits << [value.location.start_offset, value.location.length,
                default_value_replacement(node, value, ancestors, def_node, wrappers)]
      replaced << [value.location.start_offset, value.location.end_offset]
      true
    end

    def record_child_scope_edits(node, ancestors, edits, replaced)
      node.compact_child_nodes.each do |child|
        record_scope_edits(child, ancestors + [node], edits, replaced)
      end
    end

    def base_edit_for(node)
      location = node.location
      @scope_base_edits.find { |offset, length, _| offset == location.start_offset && length == location.length }
    end

    def uid_call_node?(node)
      node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :uid
    end

    def scoped_source(node, ancestors)
      base = base_edit_for(node)
      return base[2] if base
      return scoped_uid_source(node, ancestors) if uid_call_node?(node)
      return scoped_direct_source(node, ancestors) if scoped_direct_call?(node, ancestors)

      scoped_children_source(node, ancestors)
    end

    def scoped_uid_source(node, ancestors)
      edits = scoped_child_edits(node, ancestors)
      location = node.message_loc
      edits << [location.start_offset, location.length, '::HTML.uid']
      edited_source(node.location, edits)
    end

    def scoped_direct_call?(node, ancestors)
      node.is_a?(Prism::CallNode) && !component_invocation_target?(node, ancestors) &&
        direct_invocation_target(node, @scope_helpers, ancestors)
    end

    def scoped_direct_source(node, ancestors)
      direct_invocation_replacement(node, ancestors, direct_invocation_target(node, @scope_helpers, ancestors))
    end

    def scoped_children_source(node, ancestors)
      edits = scoped_child_edits(node, ancestors)
      edits.empty? ? node.location.slice : edited_source(node.location, edits)
    end

    def scoped_child_edits(node, ancestors)
      edits = []
      node.compact_child_nodes.each do |child|
        source = scoped_source(child, ancestors + [node])
        next if source == child.location.slice

        location = child.location
        edits << [location.start_offset, location.length, source]
      end
      edits
    end

    def direct_invocation_replacement(node, ancestors, target, source: nil)
      context = CallRewrite.new(node: node, ancestors: ancestors, offset: node.location.start_offset,
                                index: 0, assignments: [], call_edits: [])
      record_dynamic_receiver(node, context) if dynamic_render_receiver?(node)
      (node.arguments&.arguments || []).each { |argument| record_call_argument(argument, context) }
      record_block_argument(node.block, context)
      record_block_body(node, context)
      invocation_replacement(node, context, target, source)
    end

    def invocation_replacement(node, context, target, source = nil)
      call_source = source || edited_source(node.location, context.call_edits)
      call_site = "#{@path}:c#{context.offset}"
      replacement = if helper_invocation_target?(node, @scope_helpers, context.ancestors)
                      helper_invocation_source(call_site, call_source, context.assignments)
                    else
                      component_invocation_source(call_site, target, call_source, context.assignments, context.offset)
                    end
      pad_replacement_newlines(replacement, node.location)
    end

    def dynamic_render_receiver?(node)
      return false unless node.name == :render

      receiver = node.receiver
      !receiver.nil? && !receiver.is_a?(Prism::SelfNode) && !constant_receiver?(receiver)
    end

    def record_dynamic_receiver(node, context)
      receiver = node.receiver
      local = "__facet_receiver_#{context.offset}"
      context.assignments << "#{local} = #{scoped_source(receiver, context.ancestors + [node])}"
      location = receiver.location
      context.call_edits << [location.start_offset, location.length, local]
    end

    def record_call_argument(argument, context)
      case argument
      when Prism::ForwardingArgumentsNode
        nil
      when Prism::SplatNode
        record_operand(argument.expression, context)
      when Prism::KeywordHashNode
        argument.elements.each { |element| record_keyword_element(element, context) }
      else
        record_operand(argument, context)
      end
    end

    def record_keyword_element(element, context)
      case element
      when Prism::AssocSplatNode
        record_operand(element.value, context)
      when Prism::AssocNode
        record_assoc_element(element, context)
      end
    end

    def record_assoc_element(element, context)
      if element.value.is_a?(Prism::ImplicitNode)
        record_implicit_keyword_argument(element, context)
      else
        record_operand(element.value, context)
      end
    end

    def record_implicit_keyword_argument(element, context)
      local = "__facet_call_arg_#{context.offset}_#{context.index}"
      context.index += 1
      expression = implicit_keyword_source(element, context)
      context.assignments << "#{local} = #{expression}"
      location = element.location
      context.call_edits << [location.start_offset, location.length, "#{location.slice} #{local}"]
    end

    def implicit_keyword_source(element, context)
      value = element.value.value
      ancestors = context.ancestors + [context.node]
      if value.is_a?(Prism::CallNode) && !component_invocation_target?(value, ancestors)
        target = direct_invocation_target(value, @scope_helpers, ancestors)
        if target
          return direct_invocation_replacement(value, ancestors, target,
                                               source: "#{value.message_loc.slice}()")
        end
      end
      element.key.slice.sub(/:\z/, '')
    end

    def record_operand(expression, context)
      return unless expression
      return if expression.is_a?(Prism::ForwardingArgumentsNode)

      local = "__facet_call_arg_#{context.offset}_#{context.index}"
      context.index += 1
      source = scoped_source(expression, context.ancestors + [context.node])
      context.assignments << "#{local} = #{source}"
      location = expression.location
      context.call_edits << [location.start_offset, location.length, local]
    end

    def record_block_argument(block, context)
      record_operand(block.expression, context) if block.is_a?(Prism::BlockArgumentNode)
    end

    def record_block_body(node, context)
      block = node.block
      return unless block.is_a?(Prism::BlockNode)

      source = scoped_source(block, context.ancestors + [node])
      return if source == block.location.slice

      location = block.location
      context.call_edits << [location.start_offset, location.length, source]
    end

    def helper_invocation_source(call_site, call_source, assignments)
      invocation = "HTML.helper_invocation(#{call_site.dump}) { (#{call_source}) }"
      return "(#{invocation})" if assignments.empty?

      "(begin; #{assignments.join('; ')}; #{invocation} end)"
    end

    def component_invocation_source(call_site, target, call_source, assignments, offset)
      token = "__facet_invocation_#{offset}"
      development = @development ? 'true' : 'false'
      activation = "#{token} = HTML.component_invocation(#{call_site.dump}, nil, #{target.dump}, " \
                   "development: #{development}); begin; #{call_source}; " \
                   "ensure; HTML.finish_component_invocation(#{token}); end"
      return "(begin; #{activation}; end)" if assignments.empty?

      "(begin; #{assignments.join('; ')}; #{activation}; end)"
    end

    def pad_replacement_newlines(replacement, location)
      missing = location.slice.count("\n") - replacement.count("\n")
      return replacement unless missing.positive?

      replacement.end_with?(')') ? "#{replacement[0...-1]}#{"\n" * missing})" : "#{replacement}#{"\n" * missing}"
    end

    def default_parameter_node?(node)
      node.is_a?(Prism::OptionalKeywordParameterNode) || node.is_a?(Prism::OptionalParameterNode)
    end

    def enclosing_def_node(ancestors)
      ancestors.reverse_each.find { |ancestor| ancestor.is_a?(Prism::DefNode) }
    end

    def default_value_replacement(parameter, value, ancestors, def_node, wrappers)
      ok_local = unique_local(def_node, '__facet_default_scope_ok')
      result = unique_local(def_node, '__facet_default_scope_result')
      source = scoped_source(value, ancestors + [parameter])
      start = "(begin; #{default_scope_setup(wrappers)}; #{ok_local} = false; #{result} = nil; begin; #{result} = "
      finish = "; #{ok_local} = true; ensure; unless #{ok_local}; #{scope_restore(wrappers)}; end; end; #{result}; end)"
      pad_replacement_newlines("#{start}#{source}#{finish}", value.location)
    end

    HelperDef = Struct.new(:node, :name, :namespace, :kind, :qualified_paths, keyword_init: true)
    private_constant :HelperDef

    def direct_invocation_target(node, helpers, ancestors = [])
      return render_invocation_target(node) if node.name == :render
      return node.name.to_s if unqualified_helper_call?(node, helpers)
      return unless qualified_local_helper_call?(node, helpers, ancestors)

      "#{node.receiver.slice}.#{node.name}"
    end

    def helper_invocation_target?(node, helpers, ancestors)
      return false unless node.is_a?(Prism::CallNode) && node.name != :render

      unqualified_helper_call?(node, helpers) || qualified_local_helper_call?(node, helpers, ancestors)
    end

    def unqualified_helper_call?(node, helpers)
      return false unless node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)

      helpers[:names].key?(node.name)
    end

    def qualified_local_helper_call?(node, helpers, ancestors)
      return false unless node.is_a?(Prism::CallNode) && constant_receiver?(node.receiver)

      namespace = namespace_from_ancestors(ancestors)
      qualified_local_helper?(node, helpers[:qualified], namespace)
    end

    def qualified_local_helper?(node, qualified, namespace)
      helper_constant_candidates(node.receiver.slice, namespace).any? do |path|
        qualified[path]&.key?(node.name)
      end
    end

    def helper_constant_candidates(raw, namespace)
      return [raw.delete_prefix('::')] if raw.start_with?('::')

      candidates = []
      if namespace && !namespace.empty?
        parts = namespace.split('::')
        parts.length.downto(1) { |length| candidates << "#{parts.first(length).join('::')}::#{raw}" }
      end
      candidates << raw
      candidates.uniq
    end

    def namespace_from_ancestors(ancestors)
      namespace = nil
      ancestors.each do |ancestor|
        next unless ancestor.is_a?(Prism::ModuleNode) || ancestor.is_a?(Prism::ClassNode)

        namespace = join_helper_namespace(namespace, ancestor.constant_path.slice)
      end
      namespace
    end

    def render_invocation_target(node)
      receiver = node.receiver
      return receiver.slice unless receiver.nil? || receiver.is_a?(Prism::SelfNode)

      receiver ? 'self.render' : 'render'
    end

    def constant_receiver?(receiver)
      receiver.is_a?(Prism::ConstantReadNode) || receiver.is_a?(Prism::ConstantPathNode)
    end

    def component_invocation_target?(node, ancestors)
      statements = ancestors[-1]
      block = ancestors[-2]
      call = ancestors[-3]
      return true if direct_block_call?(node, statements, block) && component_invocation_call?(call)

      phased_component_invocation_target?(node, ancestors)
    end

    def direct_block_call?(node, statements, block)
      statements.is_a?(Prism::StatementsNode) &&
        statements.body.length == 1 &&
        statements.body.first.equal?(node) &&
        block.is_a?(Prism::BlockNode) &&
        block.body.equal?(statements)
    end

    def phased_component_invocation_target?(node, ancestors)
      call, block, block_statements, if_node, else_node, else_statements = ancestors[-6..]
      phased_target_else?(node, else_statements, else_node) &&
        phased_target_block?(if_node, block_statements, block) &&
        component_invocation_call?(call)
    end

    def phased_target_else?(node, statements, else_node)
      else_node.is_a?(Prism::ElseNode) && sole_statement?(statements, node)
    end

    def phased_target_block?(if_node, statements, block)
      if_node.is_a?(Prism::IfNode) &&
        block.is_a?(Prism::BlockNode) &&
        block.body.equal?(statements) &&
        sole_statement?(statements, if_node)
    end

    def sole_statement?(statements, node)
      statements.is_a?(Prism::StatementsNode) &&
        statements.body.length == 1 &&
        statements.body.first.equal?(node)
    end

    def component_invocation_call?(node)
      node.is_a?(Prism::CallNode) &&
        node.name == :component_invocation &&
        html_receiver?(node.receiver)
    end

    def local_helper_names(program)
      defs = collect_helper_defs(program)
      detected = initial_helper_defs(defs)
      detect_transitive_helpers(defs, detected)
      combined_helper_maps(detected)
    end

    def combined_helper_maps(detected)
      names, qualified = helper_maps(detected)
      merge_helper_maps!({ names: names, qualified: qualified }, @imported_helpers)
    end

    def collect_helper_defs(program)
      defs = []
      walk_helper_defs(program, nil, defs)
      defs
    end

    def walk_helper_defs(node, namespace, defs)
      case node
      when Prism::ModuleNode, Prism::ClassNode
        walk_helper_namespace(node, namespace, defs)
      when Prism::DefNode
        defs << helper_def_info(node, namespace)
        walk_helper_children(node, namespace, defs)
      else
        walk_helper_children(node, namespace, defs)
      end
    end

    def walk_helper_namespace(node, namespace, defs)
      nested = join_helper_namespace(namespace, node.constant_path.slice)
      walk_helper_children(node, nested, defs)
    end

    def join_helper_namespace(namespace, path)
      return path.delete_prefix('::') if path.start_with?('::')

      join_namespace(namespace, path)
    end

    def walk_helper_children(node, namespace, defs)
      node.compact_child_nodes.each { |child| walk_helper_defs(child, namespace, defs) }
    end

    def join_namespace(parent, path)
      return path if parent.nil? || parent.empty?
      return parent if path.empty?

      "#{parent}::#{path}"
    end

    def helper_def_info(node, namespace)
      kind = helper_receiver_kind(node.receiver)
      qualified_paths = helper_qualified_paths(node, namespace, kind)
      HelperDef.new(node: node, name: node.name, namespace: namespace, kind: kind,
                    qualified_paths: qualified_paths)
    end

    def helper_receiver_kind(receiver)
      case receiver
      when nil then :instance
      when Prism::SelfNode then :singleton
      when Prism::ConstantReadNode, Prism::ConstantPathNode then :constant
      else :other
      end
    end

    def helper_qualified_paths(node, namespace, kind)
      if kind == :constant
        helper_constant_definition_paths(node.receiver.slice, namespace)
      elsif kind == :singleton && namespace && !namespace.empty?
        [namespace]
      else
        []
      end
    end

    def helper_constant_definition_paths(raw, namespace)
      return [raw.delete_prefix('::')] if raw.start_with?('::')
      return [raw] if namespace.nil? || namespace.empty?

      return [raw] if raw == namespace || raw.start_with?("#{namespace}::")

      candidates = []
      parts = namespace.split('::')
      parts.length.downto(1) { |length| candidates << "#{parts.first(length).join('::')}::#{raw}" }
      candidates << raw
      candidates.uniq
    end

    def initial_helper_defs(defs)
      defs.each_with_object({}) do |info, detected|
        next if excluded_helper_name?(info.name)

        detected[info] = true if method_has_markup?(info.node) || local_component_method?(info.name)
      end
    end

    def excluded_helper_name?(name)
      %i[render uid].include?(name)
    end

    def local_component_method?(name)
      @local_component_methods&.include?(name.to_s)
    end

    def detect_transitive_helpers(defs, detected)
      loop do
        break unless detect_transitive_pass(defs, detected)
      end
    end

    def detect_transitive_pass(defs, detected)
      maps = combined_helper_maps(detected)
      changed = false
      defs.each do |info|
        next if detected[info] || excluded_helper_name?(info.name)
        next unless helper_body_produces_markup?(info, maps[:names], maps[:qualified])

        detected[info] = true
        changed = true
      end
      changed
    end

    def helper_maps(detected)
      names = {}
      qualified = {}
      detected.each_key do |info|
        names[info.name] = true
        info.qualified_paths.each do |path|
          (qualified[path] ||= {})[info.name] = true
        end
      end
      [names, qualified]
    end

    def helper_body_produces_markup?(info, names, qualified)
      each_helper_body_node(info.node) do |node|
        return true if node.is_a?(Prism::CallNode) &&
                       markup_producing_call?(node, info.namespace, names, qualified)
      end
      false
    end

    def markup_producing_call?(node, namespace, names, qualified)
      return true if node.name == :render && render_invocation_target(node)
      return names.key?(node.name) if node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)
      return false unless constant_receiver?(node.receiver)

      qualified_local_helper?(node, qualified, namespace)
    end

    def each_helper_body_node(def_node)
      pending = def_node.compact_child_nodes
      while (node = pending.pop)
        next if node.is_a?(Prism::DefNode) || node.is_a?(Prism::ClassNode) || node.is_a?(Prism::ModuleNode)

        yield node
        pending.concat(node.compact_child_nodes)
      end
    end

    def html_receiver?(receiver)
      receiver.is_a?(Prism::ConstantReadNode) && receiver.name == :HTML
    end

    def method_scope_edits(program, mail: false)
      edits = []
      each_node(program) do |node|
        next unless node.is_a?(Prism::DefNode)

        wrappers = method_wrappers(node, mail)
        next if wrappers.empty?

        edits.concat(method_body_edits(node, "; #{scope_setup(wrappers)}; begin; ",
                                       "; end; ensure; #{scope_restore(wrappers)} "))
      end
      edits
    end

    def method_has_markup?(node)
      first = node.location.start_line
      last = node.location.end_line
      @markup_lines.any? { |line| line.between?(first, last) }
    end

    def method_wrappers(node, mail)
      wrap_render = node.name == :render || method_has_markup?(node)
      wrap_mail = mail && node.name == :render
      wrappers = []
      wrappers << render_scope_wrapper(node) if wrap_render
      wrappers << mail_scope_wrapper(node) if wrap_mail
      wrappers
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

    def default_scope_setup(wrappers)
      wrappers.map do |wrapper|
        state = wrapper[:state]
        if wrapper[:kind] == :mail
          "#{state} ||= []; if #{state}.empty?; #{state} << ::Fiber[:facet_mail_render]; " \
            '::Fiber[:facet_mail_render] = true; end'
        else
          # Leave a pending component invocation frame for the method body entry to consume.
          "#{state} ||= []; if #{state}.empty? && !::HTML::Scope.pending_invocation?; " \
            "#{state} << #{wrapper[:push]}; end"
        end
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
