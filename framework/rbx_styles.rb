class RBX
  class Styles
    def initialize(path, resolve)
      @path = path
      @resolve = resolve
    end

    def edits(program)
      declarations = program.statements.body.select { |node| declaration?(node) }
      aliases = {}
      replacements = declarations.map do |node|
        name, requested = arguments(node)
        fail_at(node, "duplicate CSS alias #{name}") if aliases.key?(name)
        fail_at(node, 'import_css requires an app build') unless @resolve

        sheet = @resolve.call(requested, node.location.start_line)
        aliases[name] = [requested, sheet.classes]
        edit(node, 'nil')
      end
      pending = [program]
      until pending.empty?
        node = pending.pop
        if declaration?(node)
          fail_at(node, 'import_css must be a top-level declaration') unless declarations.include?(node)
          next
        end

        if node.is_a?(Prism::CallNode) && node.receiver.is_a?(Prism::ConstantReadNode) &&
           (import = aliases[node.receiver.name])
          requested, exports = import
          if !node.arguments.nil? || node.block || node.call_operator_loc&.slice != '.'
            fail_at(node, "CSS exports use #{node.receiver.name}.#{node.name} without arguments or a block")
          end
          value = exports.fetch(node.name.to_s) do
            kind = requested.end_with?('.mail.css') ? 'mail stylesheet' : 'CSS module'
            fail_at(node, "#{kind} #{requested.inspect} has no export #{node.name.to_s.inspect}")
          end
          replacements << edit(node, value.dump)
        else
          pending.concat(node.compact_child_nodes)
        end
      end
      replacements
    end

    private

    def declaration?(node)
      node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :import_css
    end

    def arguments(node)
      path, options = args = node.arguments&.arguments || []
      keyword = options.elements.first if options.is_a?(Prism::KeywordHashNode) && options.elements.size == 1
      unless args.size == 2 && path.is_a?(Prism::StringNode) && keyword.is_a?(Prism::AssocNode) &&
             keyword.key.is_a?(Prism::SymbolNode) && keyword.key.unescaped == 'as' &&
             keyword.value.is_a?(Prism::ConstantReadNode) && !node.block
        fail_at(node, 'use import_css "./name.module.css" or "./name.mail.css", as: NameStyles')
      end

      [keyword.value.name, path.unescaped]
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
