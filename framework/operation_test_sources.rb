# frozen_string_literal: true

require 'prism'

module Facet
  # Gives test-local helper classes and modules distinct names in Spinel's static class table.
  class OperationTestSources
    def initialize(workspace, test_directory)
      @workspace = workspace
      @test_prefix = test_directory + File::SEPARATOR
      @sources = {}
    end

    def prepare(files)
      return files.to_h { |file| [file, file] } if files.size < 2

      cases = files.to_h { |file| [file, test_sources(file)] }
      collisions = colliding_helpers(cases)
      cases.each_with_index.to_h do |(file, sources), index|
        [file, stage_sources(sources, index, collisions.fetch(file)).fetch(file, file)]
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

    def test_sources(file, sources = {})
      return sources if sources.key?(file)

      source = @sources[file] ||= Source.new(file)
      sources[file] = source
      source.imports.each_value do |target|
        test_sources(target, sources) if target.start_with?(@test_prefix) && File.file?(target)
      end
      sources
    end

    def helper_definitions(sources)
      namespaces = sources.values.flat_map(&:helper_names)
      definitions = Hash.new { |hash, name| hash[name] = [] }
      sources.sort.each do |file, source|
        names = source.helper_names | (source.qualified_names & namespaces)
        names.each { |name| definitions[name] << file }
      end
      definitions
    end

    def colliding_helpers(cases)
      declarations = cases.transform_values { |sources| helper_definitions(sources) }
      collisions = conflicting_names(declarations.values)
      declarations.transform_values { |definitions| definitions.keys & collisions }
    end

    def conflicting_names(declarations)
      declarations.flat_map(&:to_a).group_by(&:first).filter_map do |name, definitions|
        name if definitions.map(&:last).uniq.size > 1
      end
    end

    def stage_sources(sources, index, names)
      return {} if names.empty?

      renames = names.to_h { |name| [name, "FacetOperationTest#{index}#{name}"] }
      rewriters = sources.transform_values { |source| SourceRewriter.new(source, renames) }
      changed = rewriters.select { |_file, rewriter| rewriter.renamed? }.keys
      paths = staged_paths(sources, changed, index)
      paths.each { |file, path| File.binwrite(path, rewriters.fetch(file).rewrite(paths)) }
      paths
    end

    def staged_paths(sources, changed, index)
      # Move an importer whenever its target moves, including through cycles.
      loop do
        importers = sources.keys.select { |file| sources.fetch(file).imports.values.intersect?(changed) }
        break if (importers - changed).empty?

        changed |= importers
      end
      changed.each_with_index.to_h do |file, source_index|
        [file, File.join(@workspace, "operation-#{index}-#{source_index}-#{File.basename(file)}")]
      end
    end

    # A parsed file and its literal relative imports, resolved from the original directory.
    class Source < Prism::Visitor
      attr_reader :file, :program, :imports

      def initialize(file)
        super()
        @file = file
        @imports = {}
        result = Prism.parse_file(file)
        @program = result.value if result.success?
        visit(@program)
      end

      def helper_names
        helper_paths.filter_map do |path|
          path.name if path.is_a?(Prism::ConstantReadNode) || path.parent.nil?
        end.uniq
      end

      def qualified_names
        helper_paths.grep(Prism::ConstantPathNode).filter_map { |path| root_name(path.parent) }.uniq
      end

      def visit_call_node(node)
        remember_import(node.arguments) if node.receiver.nil? && node.name == :require_relative
        super
      end

      private

      def helper_paths
        @helper_paths ||= OperationTestSources.declarations(@program)
                                              .reject { |node| node.is_a?(Prism::ConstantWriteNode) }
                                              .map(&:constant_path)
      end

      def root_name(path)
        path = path.parent while path.is_a?(Prism::ConstantPathNode) && path.parent
        path.name if path.is_a?(Prism::ConstantReadNode) || path.is_a?(Prism::ConstantPathNode)
      end

      def remember_import(arguments)
        literal = arguments&.arguments&.first
        return unless literal.is_a?(Prism::StringNode)

        path = File.absolute_path(literal.unescaped, File.dirname(@file))
        path += '.rb' if !File.file?(path) && File.file?("#{path}.rb")
        @imports[literal.location] = File.file?(path) ? File.realpath(path) : path
      end
    end
    private_constant :Source

    # Edits the named class declarations and references while maintaining source locations.
    class SourceRewriter < Prism::Visitor
      def initialize(source, renames)
        super()
        @source = source
        @directory = File.dirname(source.file)
        @renames = renames
        @edits = []
        @scopes = []
        visit(source.program)
      end

      def renamed?
        @renamed
      end

      def rewrite(paths)
        @source.imports.each { |location, target| replace(location, paths.fetch(target, target).dump) }
        source = apply_edits
        insert_source_marker(source, @source.program.statements.body.first.location.start_line)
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
        replace(node.location, @source.file.dump)
      end

      def visit_source_line_node(node)
        replace(node.location, node.location.start_line.to_s)
      end

      def visit_call_node(node)
        replace(node.location, @directory.dump) if node.receiver.nil? && node.name == :__dir__ && !node.arguments
        super
      end

      private

      def apply_edits
        source = File.binread(@source.file)
        @edits.sort_by { |location, _| -location.start_offset }.each do |location, replacement|
          source[location.start_offset, location.length] = replacement.b
        end
        source
      end

      def insert_source_marker(source, line)
        offset = source.lines.take(line - 1).sum(&:bytesize)
        source.insert(offset, "#<SPINEL_SOURCE>#{@source.file}:#{line}\n".b)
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
        return unless replacement

        @renamed = true
        replace(location, replacement)
      end

      def replace(location, value)
        @edits << [location, value]
      end
    end
    private_constant :SourceRewriter
  end
end
