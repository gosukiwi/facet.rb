# frozen_string_literal: true

class RBX
  # Lowers compile-time stylesheet imports and class references in RBX.
  class Styles
    def initialize(path, resolve)
      @path = path
      @resolve = resolve
    end

    def edits(program)
      aliases = {}
      declarations = program.statements.body.select { |node| declaration?(node) }
      imports = declarations.map { |node| import(node, aliases) }
      uses = references(program, declarations, aliases)
      imports + uses
    end

    private

    def import(node, aliases)
      name, requested = arguments(node)
      fail_at(node, "duplicate CSS alias #{name}") if aliases.key?(name)
      fail_at(node, 'import_css requires an app build') unless @resolve

      sheet = @resolve.call(requested, node.location.start_line)
      aliases[name] = [requested, sheet.classes]
      edit(node, 'nil')
    end

    def references(program, declarations, aliases)
      pending = [program]
      results = []
      while (node = pending.pop)
        replacement = reference_edit(node, declarations, aliases, pending)
        results << replacement if replacement
      end
      results
    end

    def reference_edit(node, declarations, aliases, pending)
      if declaration?(node)
        fail_at(node, 'import_css must be a top-level declaration') unless declarations.include?(node)
      elsif (binding = style_binding(node, aliases))
        return export(node, binding)
      else
        pending.concat(node.compact_child_nodes)
      end
      nil
    end

    def style_binding(node, aliases)
      aliases[node.receiver.name] if node.is_a?(Prism::CallNode) && node.receiver.is_a?(Prism::ConstantReadNode)
    end

    def export(node, binding)
      requested, exports = binding
      validate_reference(node)
      value = exports.fetch(node.name.to_s) do
        kind = requested.end_with?('.mail.css') ? 'mail stylesheet' : 'CSS module'
        fail_at(node, "#{kind} #{requested.inspect} has no export #{node.name.to_s.inspect}")
      end
      edit(node, value.dump)
    end

    def validate_reference(node)
      return if node.arguments.nil? && !node.block && node.call_operator_loc&.slice == '.'

      fail_at(node, "CSS exports use #{node.receiver.name}.#{node.name} without arguments or a block")
    end

    def declaration?(node)
      node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :import_css
    end

    def arguments(node)
      path, options = args = node.arguments&.arguments || []
      keyword = alias_keyword(options)
      unless args.size == 2 && path.is_a?(Prism::StringNode) && keyword && !node.block
        fail_at(node, 'use import_css "./name.module.css" or "./name.mail.css", as: NameStyles')
      end

      [keyword.value.name, path.unescaped]
    end

    def alias_keyword(options)
      return unless options.is_a?(Prism::KeywordHashNode) && options.elements.size == 1

      keyword = options.elements.first
      return unless keyword.is_a?(Prism::AssocNode) && keyword.key.is_a?(Prism::SymbolNode)
      return unless keyword.key.unescaped == 'as' && keyword.value.is_a?(Prism::ConstantReadNode)

      keyword
    end

    def edit(node, replacement)
      location = node.location
      lines = location.slice.count("\n")
      replacement = "(#{replacement}#{"\n" * lines})" if lines.positive?
      [location.start_offset, location.length, replacement]
    end

    def fail_at(node, message)
      raise "#{@path}:#{node.location.start_line}: #{message}"
    end
  end
  private_constant :Styles
end
