# frozen_string_literal: true

require 'prism'

module Facet
  # Gives colliding top-level test classes distinct names in Spinel's static class table.
  class OperationTestSources
    def initialize(workspace)
      @workspace = workspace
    end

    def prepare(files)
      return files.to_h { |file| [file, file] } if files.size < 2

      programs = files.to_h { |file| [file, parse(file)] }
      collisions = class_collisions(programs)
      programs.each_with_index.to_h do |(file, program), index|
        [file, operation_source(file, program, index, collisions.fetch(file))]
      end
    end

    def self.declarations(node)
      case node
      when Prism::ClassNode, Prism::ModuleNode, Prism::ConstantWriteNode then [node]
      when nil, Prism::SingletonClassNode then []
      else node.compact_child_nodes.flat_map { |child| declarations(child) }
      end
    end

    private

    def parse(file)
      result = Prism.parse_file(file)
      result.value if result.success?
    end

    def class_collisions(programs)
      classes = programs.transform_values { |program| class_names(program) }
      counts = classes.values.flatten.tally
      classes.transform_values { |names| names.select { |name| counts.fetch(name) > 1 } }
    end

    def class_names(program)
      self.class.declarations(program).grep(Prism::ClassNode).filter_map do |node|
        path = node.constant_path
        path.name if path.is_a?(Prism::ConstantReadNode) || path.parent.nil?
      end.uniq
    end

    def operation_source(file, program, index, collisions)
      return file if collisions.empty?

      renames = collisions.to_h { |name| [name, "FacetOperationTest#{index}#{name}"] }
      source = SourceRewriter.new(file, renames).rewrite(program)
      generated = File.join(@workspace, "operation-#{index}-#{File.basename(file)}")
      File.binwrite(generated, source)
      generated
    end

    # Edits the named class declarations and references while maintaining source locations.
    class SourceRewriter < Prism::Visitor
      def initialize(file, renames)
        super()
        @file = file
        @directory = File.dirname(file)
        @renames = renames
        @edits = []
        @scopes = []
      end

      def rewrite(program)
        visit(program)
        source = File.binread(@file)
        @edits.sort_by { |location, _| -location.start_offset }.each do |location, replacement|
          source[location.start_offset, location.length] = replacement.b
        end
        insert_source_marker(source, program.statements.body.first.location.start_line)
      end

      def visit_class_node(node)
        visit_owner(node, node.superclass)
      end

      def visit_module_node(node)
        visit_owner(node)
      end

      def visit_singleton_class_node(node)
        visit(node.expression)
        visit_nested(node.body)
      end

      def visit_constant_read_node(node)
        rename(node.name, node.location) unless @scopes.any? { |scope| scope.include?(node.name) }
      end

      def visit_constant_path_node(node)
        node.parent ? visit(node.parent) : rename(node.name, node.name_loc)
      end

      def visit_source_file_node(node)
        replace(node.location, @file.dump)
      end

      def visit_source_line_node(node)
        replace(node.location, node.location.start_line.to_s)
      end

      def visit_call_node(node)
        if node.receiver.nil?
          replace(node.location, @directory.dump) if node.name == :__dir__ && !node.arguments
          rewrite_relative_import(node.arguments) if node.name == :require_relative
        end
        super
      end

      private

      def insert_source_marker(source, line)
        offset = source.lines.take(line - 1).sum(&:bytesize)
        source.insert(offset, "#<SPINEL_SOURCE>#{@file}:#{line}\n".b)
      end

      def visit_owner(node, superclass = nil)
        path = node.constant_path
        visit(path) if @scopes.empty? || !path.is_a?(Prism::ConstantReadNode)
        visit(superclass)
        visit_nested(node.body)
      end

      def visit_nested(body)
        @scopes.push(OperationTestSources.declarations(body).filter_map { |node| local_name(node) })
        visit(body)
      ensure
        @scopes.pop
      end

      def local_name(node)
        return node.name if node.is_a?(Prism::ConstantWriteNode)

        path = node.constant_path
        path.name if path.is_a?(Prism::ConstantReadNode)
      end

      def rename(name, location)
        replacement = @renames[name]
        replace(location, replacement) if replacement
      end

      def rewrite_relative_import(arguments)
        literal = arguments&.arguments&.first
        return unless literal.is_a?(Prism::StringNode)

        replace(literal.location, File.absolute_path(literal.unescaped, @directory).dump)
      end

      def replace(location, value)
        @edits << [location, value]
      end
    end
    private_constant :SourceRewriter
  end
end
