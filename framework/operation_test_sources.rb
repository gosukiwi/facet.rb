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

      def self.renamed_path(path, renames)
        path.each_index.map { |index| renames.fetch(path.take(index + 1), path[index]) }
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

      def self.inherited_reference?(node, path)
        path && relative_path?(node) && path == constant_path(node)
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
        return [[(scopes.last || []) + [node.name], node, scopes]] if node.is_a?(Prism::ConstantWriteNode)

        path = declaration_path(node.constant_path, scopes, declared_paths)
        path ? [[path, node, scopes], *scoped_declarations(node.body, scopes + [path], declared_paths)] : []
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
      shared = shared_names(declarations.values)
      cases.to_h do |file, test_case|
        names = declarations.fetch(file).keys & collisions
        [file, outermost_helpers(test_case.propagate_renames(names, shared))]
      end
    end

    def shared_names(declarations)
      declarations.flat_map(&:keys).tally.filter_map { |name, count| name if count > 1 }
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
      activation = IncludeActivation.new(renames)
      rewriters = test_case.sources.transform_values do |source|
        SourceRewriter.new(source, renames, test_case, activation)
      end
      activation.markers.each { |file, markers| rewriters.fetch(file).mark_includes(markers) }
      rewriters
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
        @ancestors = Ancestors.new(@definitions, @declared_paths)
      end

      def helper_definitions
        helpers = Hash.new { |hash, name| hash[name] = [] }
        @sources.sort.each do |file, source|
          source.helper_names(@definitions.fetch(file)).each { |name| helpers[name] << file }
        end
        helpers
      end

      def inherited_constants(owner, name, before:)
        @ancestors.constants(owner, name, before: before)
      end

      def propagate_renames(names, shared)
        # A shared subclass also needs its own name when its superclass changes between cases.
        superclasses = @ancestors.superclasses
        loop do
          subclasses = superclasses.filter_map do |child, parent|
            child if shared.include?(child) && names.any? { |name| parent.take(name.length) == name }
          end
          return names if (subclasses - names).empty?

          names |= subclasses
        end
      end
    end
    private_constant :TestCase

    # Resolves constants through statically named superclass and include declarations.
    class Ancestors
      def initialize(definitions, declared_paths)
        @declared_paths = declared_paths
        @superclass_references = {}
        @includes = Hash.new { |hash, path| hash[path] = [] }
        definitions.each do |file, entries|
          entries.each { |path, node, scopes| index_definition(file, path, node, scopes) }
        end
      end

      def superclasses
        @superclass_references.keys.filter_map do |owner|
          parent = superclass(owner, {})
          [owner, parent] if parent
        end.to_h
      end

      def constants(owner, name, visited = {}, resolving = {}, before: nil)
        return [] if visited[owner]

        chain = visited.merge(owner => true)
        ancestors(owner, resolving, before).flat_map do |ancestor, sites|
          path = ancestor + [name]
          next [[path, sites]] if @declared_paths.include?(path)

          constants(ancestor, name, chain, resolving, before: before).map do |inherited, inherited_sites|
            [inherited, sites + inherited_sites]
          end
        end
      end

      private

      def index_definition(file, path, node, scopes)
        return unless node.is_a?(Prism::ClassNode) || node.is_a?(Prism::ModuleNode)

        if node.is_a?(Prism::ClassNode) && node.superclass
          @superclass_references[path] = [node.superclass, scopes, file]
        end
        @includes[path].unshift(*included_modules(node.body, scopes + [path], file))
      end

      def superclass(owner, resolving)
        reference = @superclass_references[owner]
        return if !reference || resolving[owner]

        node, scopes, file = reference
        path = ConstantPaths.reference_path(node, scopes, @declared_paths)
        return path unless ConstantPaths.inherited_reference?(node, path)

        inherited = constants(scopes.last, path.first, {}, resolving.merge(owner => true),
                              before: [file, node.location.start_offset]).first&.first
        inherited ? inherited + path.drop(1) : path
      end

      def ancestors(owner, resolving, before)
        included = @includes.fetch(owner, []).filter_map do |path, file, location|
          next if before && file == before.first && location.end_offset > before.last

          [path, [[owner, file, location]]]
        end
        parent = superclass(owner, resolving)
        included << [parent, []] if parent
        included
      end

      def included_modules(body, scopes, file)
        return [] unless body.is_a?(Prism::StatementsNode)

        body.body.reverse_each.flat_map do |statement|
          include_arguments(statement).filter_map do |argument|
            path = ConstantPaths.reference_path(argument, scopes, @declared_paths)
            [path, file, statement.location] if path
          end
        end
      end

      def include_arguments(statement)
        return [] unless statement.is_a?(Prism::CallNode) && statement.receiver.nil? && statement.name == :include

        Array(statement.arguments&.arguments)
      end
    end
    private_constant :Ancestors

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

      def rewrite(edits)
        source = File.binread(@file)
        edits.sort_by { |location, _| -location.start_offset }.each do |location, replacement|
          source[location.start_offset, location.length] = replacement.b
        end
        insert_source_marker(source, @program.statements.body.first.location.start_line)
      end

      private

      def insert_source_marker(source, line)
        offset = source.lines.take(line - 1).sum(&:bytesize)
        source.insert(offset, "#<SPINEL_SOURCE>#{@file}:#{line}\n".b)
      end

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

    # Records activated includes on their owners so deferred reads can run on either side of an include.
    class IncludeActivation
      def initialize(renames)
        @renames = renames
        @flags = {}
      end

      def reference(path, choices, defined: false)
        choices = reachable_choices(choices)
        return unless ([path] + choices.map(&:first)).any? { |name| renamed_path(name) != name }

        operand = defined ? ->(name) { "defined?(#{absolute_path(name)})" } : method(:absolute_path)
        choices.reverse_each.reduce(operand.call(path)) do |fallback, (name, sites)|
          branch(operand.call(name), sites, fallback)
        end
      end

      def static_reference(path)
        absolute_path(path) if renamed_path(path) != path
      end

      def markers
        @flags.each_with_object({}) do |((_, file, location), flag), markers|
          insertion = location.copy(start_offset: location.end_offset, length: 0)
          (markers[file] ||= []) << [insertion, "; #{flag} = true"]
        end
      end

      private

      def reachable_choices(choices)
        unconditional = choices.index { |_, sites| sites.empty? }
        unconditional ? choices.take(unconditional + 1) : choices
      end

      def branch(reference, sites, fallback)
        return reference if sites.empty?

        condition = sites.map { |site| guard(site) }.join(' && ')
        "(#{condition} ? #{reference} : #{fallback})"
      end

      def guard(site)
        owner, = site
        flag = @flags[site] ||= :"@__facet_test_include_#{@flags.size}"
        "#{absolute_path(owner)}.instance_variable_get(#{flag.inspect})"
      end

      def renamed_path(path)
        ConstantPaths.renamed_path(path, @renames)
      end

      def absolute_path(path)
        "::#{renamed_path(path).join('::')}"
      end
    end
    private_constant :IncludeActivation

    # Edits the named class declarations and references while maintaining source locations.
    class SourceRewriter < Prism::Visitor
      def initialize(source, renames, test_case, activation)
        super()
        @source = source
        @directory = File.dirname(source.file)
        @renames = renames
        @test_case = test_case
        @activation = activation
        @edits = []
        @scopes = []
        visit(source.program)
      end

      def renamed?
        @renamed
      end

      def mark_includes(markers)
        @renamed = true
        @edits.concat(markers)
      end

      def rewrite(paths)
        @source.imports.each { |location, target| replace(location, paths.fetch(target, target).dump) }
        @source.rewrite(@edits)
      end

      def visit_class_node(node)
        visit_owner(node, node.superclass)
      end

      def visit_module_node(node)
        visit_owner(node)
      end

      def visit_constant_read_node(node, defined_location = nil)
        path = ConstantPaths.reference_path(node, @scopes, @test_case.declared_paths)
        choices = inherited_paths(node) if path == [node.name]
        return rename(path, node.location) unless choices&.any?

        expression = if @static_superclass
                       @activation.static_reference(choices.first.first)
                     else
                       @activation.reference(path, choices, defined: !defined_location.nil?)
                     end
        rename(path, defined_location || node.location, expression)
      end

      def visit_defined_node(node)
        return super unless node.value.is_a?(Prism::ConstantReadNode)

        visit_constant_read_node(node.value, node.location)
      end

      def visit_constant_path_node(node)
        path = ConstantPaths.reference_path(node, @scopes, @test_case.declared_paths)
        rename(path, node.name_loc)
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

      def inherited_paths(node)
        before = [@source.file, node.location.start_offset] if @static_superclass
        @test_case.inherited_constants(@scopes.last, node.name, before: before)
      end

      def visit_owner(node, superclass = nil)
        target = node.constant_path
        path = ConstantPaths.declaration_path(target, @scopes, @test_case.declared_paths)
        rename_declaration(target, path)
        visit_superclass(superclass)
        visit_nested(node.body, path)
      end

      def visit_superclass(superclass)
        previous = @static_superclass
        @static_superclass = true
        visit(superclass)
      ensure
        @static_superclass = previous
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

      def rename(name, location, replacement = @renames[name])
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
