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

      cases = files.to_h { |file| [file, TestCase.new(test_sources(file))] }
      collisions = colliding_helpers(cases)
      cases.each_with_index.to_h do |(file, test_case), index|
        [file, stage_sources(test_case, index, collisions.fetch(file)).fetch(file, file)]
      end
    end

    # Resolves static class and constant paths in their lexical scopes.
    module ConstantPaths
      def self.declarations(node)
        case node
        when Prism::ClassNode, Prism::ModuleNode, Prism::ConstantWriteNode then [node]
        when nil, Prism::SingletonClassNode then []
        else node.compact_child_nodes.flat_map { |child| declarations(child) }
        end
      end

      def self.constant_path(node)
        case node
        when Prism::ConstantReadNode then [node.name]
        when Prism::ConstantPathNode
          return [node.name] unless node.parent

          parent = constant_path(node.parent)
          parent << node.name if parent
        end
      end

      def self.declaration_path(node, scopes, declared_paths)
        return (scopes.last || []) + [node.name] if node.is_a?(Prism::ConstantReadNode)

        reference_path(node, scopes, declared_paths)
      end

      def self.reference_path(node, scopes, declared_paths)
        path = constant_path(node)
        return path unless path && relative_path?(node)

        scope = scopes.reverse_each.find { |namespace| declared_paths.include?(namespace + [path.first]) }
        scope ? scope + path : path
      end

      def self.relative_path?(node)
        node = node.parent while node.is_a?(Prism::ConstantPathNode) && node.parent
        node.is_a?(Prism::ConstantReadNode)
      end

      def self.scoped_declarations(body, scopes = [], declared_paths = [])
        nodes = declarations(body)
        names = nodes.filter_map { |node| direct_name(node) }
        local_paths = names.map { |name| (scopes.last || []) + [name] }
        visible_paths = declared_paths + local_paths
        nodes.flat_map { |node| scoped_declaration(node, scopes, visible_paths) }
      end

      def self.direct_name(node)
        return node.name if node.is_a?(Prism::ConstantWriteNode)

        path = node.constant_path
        path.name if path.is_a?(Prism::ConstantReadNode)
      end

      def self.scoped_declaration(node, scopes, declared_paths)
        return [[(scopes.last || []) + [node.name], node]] if node.is_a?(Prism::ConstantWriteNode)

        path = declaration_path(node.constant_path, scopes, declared_paths)
        path ? [[path, node], *scoped_declarations(node.body, scopes + [path], declared_paths)] : []
      end
    end
    private_constant :ConstantPaths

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

    def colliding_helpers(cases)
      declarations = cases.transform_values(&:helper_definitions)
      collisions = conflicting_names(declarations.values)
      declarations.transform_values { |definitions| outermost_helpers(definitions.keys & collisions) }
    end

    def outermost_helpers(paths)
      # Moving an enclosing class isolates its nested constants and preserves inherited lookup.
      paths.reject do |path|
        (1...path.length).any? { |depth| paths.include?(path.take(depth)) }
      end
    end

    def conflicting_names(declarations)
      declarations.flat_map(&:to_a).group_by(&:first).filter_map do |name, definitions|
        name if definitions.map(&:last).uniq.size > 1
      end
    end

    def stage_sources(test_case, index, names)
      return {} if names.empty?

      rewriters = source_rewriters(test_case, index, names)
      changed = rewriters.select { |_file, rewriter| rewriter.renamed? }.keys
      paths = staged_paths(test_case.sources, changed, index)
      paths.each { |file, path| File.binwrite(path, rewriters.fetch(file).rewrite(paths)) }
      paths
    end

    def source_rewriters(test_case, index, names)
      renames = names.to_h { |name| [name, "FacetOperationTest#{index}#{name.last}"] }
      test_case.sources.transform_values { |source| SourceRewriter.new(source, renames, test_case.declared_paths) }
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

    # Declaration paths shared by a selected test file and its support files.
    class TestCase
      attr_reader :sources, :declared_paths

      def initialize(sources)
        @sources = sources
        local_paths = sources.values.flat_map(&:local_paths)
        @definitions = sources.transform_values { |source| source.definitions(local_paths) }
        @declared_paths = @definitions.values.flat_map { |definitions| definitions.map(&:first) }
      end

      def helper_definitions
        helpers = Hash.new { |hash, name| hash[name] = [] }
        @sources.sort.each do |file, source|
          source.helper_names(@definitions.fetch(file)).each { |name| helpers[name] << file }
        end
        helpers
      end
    end
    private_constant :TestCase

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

      def helper_names(definitions)
        definitions.filter_map do |path, node|
          path unless node.is_a?(Prism::ConstantWriteNode) || namespace?(node)
        end.uniq
      end

      def definitions(declared_paths)
        ConstantPaths.scoped_declarations(@program, [], declared_paths)
      end

      def local_paths
        @local_paths ||= definitions([]).map(&:first)
      end

      def visit_call_node(node)
        remember_import(node.arguments) if node.receiver.nil? && node.name == :require_relative
        super
      end

      private

      def namespace?(node)
        node.is_a?(Prism::ModuleNode) &&
          ConstantPaths.declarations(node.body).any? { |child| !child.is_a?(Prism::ConstantWriteNode) }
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
      def initialize(source, renames, declared_paths)
        super()
        @source = source
        @directory = File.dirname(source.file)
        @renames = renames
        @declared_paths = declared_paths
        @edits = []
        @scopes = []
        @superclasses = {}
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

      def visit_constant_read_node(node)
        path = reference_path(node)
        inherited = inherited_path(path) if path == [node.name]
        inherited ? replace(node.location, inherited) : rename(path, node.location)
      end

      def visit_constant_path_node(node)
        rename(reference_path(node), node.name_loc)
        visit(node.parent)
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

      def reference_path(node)
        ConstantPaths.reference_path(node, @scopes, @declared_paths)
      end

      def inherited_path(path)
        superclass = @superclasses[@scopes.last]
        return unless superclass

        owner = superclass + path
        return unless @declared_paths.include?(owner)

        # Conditional imports can prevent Spinel from resolving a constant through a renamed base.
        renamed = owner.each_index.map { |index| @renames.fetch(owner.take(index + 1), owner[index]) }
        "::#{renamed.join('::')}" unless renamed == owner
      end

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
        target = node.constant_path
        path = ConstantPaths.declaration_path(target, @scopes, @declared_paths)
        @superclasses[path] = reference_path(superclass) if superclass
        rename_declaration(target, path)
        visit(superclass)
        visit_nested(node.body, path)
      end

      def rename_declaration(target, path)
        if target.is_a?(Prism::ConstantPathNode)
          rename(path, target.name_loc)
          visit(target.parent)
        else
          rename(path, target.location)
        end
      end

      def visit_nested(body, path)
        @scopes.push(path || [])
        visit(body)
      ensure
        @scopes.pop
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
