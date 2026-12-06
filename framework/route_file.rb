# frozen_string_literal: true

require 'prism'

# Build-time route handler discovery and SETTINGS validation.
class RouteFile
  Info = Struct.new(:name, :methods, :settings, keyword_init: true)

  def self.read(path, name)
    new(path, name).read
  end

  def initialize(path, name)
    @path = path
    @name = name
    @declarations = []
  end

  def read
    parsed = Prism.parse_file(@path)
    raise "#{@path}: #{parsed.errors.first.message}" unless parsed.success?

    nodes = parsed.value.statements.body
    @route = nodes.grep(Prism::ModuleNode).find { |node| node.constant_path.slice == @name }
    body = @route&.body
    statements = body.is_a?(Prism::StatementsNode) ? body.body : []
    methods = statements.grep(Prism::DefNode).filter_map do |definition|
      definition if definition.receiver.is_a?(Prism::SelfNode) && %i[get post put patch
                                                                     delete].include?(definition.name)
    end
    nodes.each { |node| visit(node, :outside) }
    raise "#{@path}: duplicate SETTINGS declaration" if @declarations.length > 1

    settings = @declarations.empty? ? nil : parse_settings(@path, @declarations.first.value)
    if methods.empty? && settings.nil?
      raise "#{@path}: define self.get, self.post, self.put, self.patch, or self.delete in #{@name}"
    end

    Info.new(name: @name, methods: methods, settings: settings)
  end

  private

  def visit(node, scope, direct = false)
    case node
    when Prism::ModuleNode
      path = node.constant_path
      absolute = path.is_a?(Prism::ConstantPathNode) && path.parent.nil? && path.name.to_s == @name
      recognized = node.equal?(@route) || absolute || (scope == :outside && path.slice == @name)
      next_scope = recognized ? :route : :unrelated
      if node.body.is_a?(Prism::StatementsNode)
        node.body.body.each { |statement| visit(statement, next_scope, node.equal?(@route)) }
      elsif node.body
        visit(node.body, next_scope)
      end
      return
    when Prism::ClassNode, Prism::SingletonClassNode
      visit(node.body, :unrelated) if node.body
      return
    when Prism::DefNode, Prism::LambdaNode
      return
    end

    if settings_write?(node, scope)
      unless direct && node.is_a?(Prism::ConstantWriteNode) && node.name == :SETTINGS
        raise "#{@path}: invalid SETTINGS declaration"
      end

      @declarations << node

    end
    node.child_nodes.compact.each { |child| visit(child, scope) }
  end

  def settings_write?(node, scope)
    case node
    when Prism::ConstantWriteNode, Prism::ConstantOperatorWriteNode, Prism::ConstantOrWriteNode, Prism::ConstantAndWriteNode
      scope == :route && node.name == :SETTINGS
    when Prism::ConstantPathWriteNode, Prism::ConstantPathOperatorWriteNode, Prism::ConstantPathOrWriteNode, Prism::ConstantPathAndWriteNode
      settings_target?(node.target, scope)
    when Prism::MultiWriteNode
      (node.lefts + [node.rest] + node.rights).compact.any? { |target| settings_target?(target, scope) }
    else
      false
    end
  end

  def settings_target?(node, scope)
    case node
    when Prism::ConstantTargetNode
      scope == :route && node.name == :SETTINGS
    when Prism::ConstantPathNode, Prism::ConstantPathTargetNode
      parent = node.parent
      absolute = parent.is_a?(Prism::ConstantPathNode) && parent.parent.nil? && parent.name.to_s == @name
      relative = scope != :unrelated && parent.is_a?(Prism::ConstantReadNode) && parent.name.to_s == @name
      named = absolute || relative
      node.name == :SETTINGS && (named || (scope == :route && parent.is_a?(Prism::SelfNode)))
    when Prism::MultiTargetNode
      (node.lefts + [node.rest] + node.rights).compact.any? { |target| settings_target?(target, scope) }
    when Prism::SplatNode
      node.expression && settings_target?(node.expression, scope)
    else
      false
    end
  end

  def parse_settings(path, hash)
    invalid = -> { raise "#{path}: invalid SETTINGS declaration" }
    hash = hash.receiver if freeze_call?(hash)
    invalid.call unless hash.is_a?(Prism::HashNode) && hash.opening_loc
    settings = {}
    hash.elements.each do |entry|
      invalid.call unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)
      key = entry.key.unescaped
      invalid.call unless key == 'cache_control' && !settings.key?(key)
      value = entry.value
      if value.is_a?(Prism::NilNode)
        settings[key] = nil
      elsif value.is_a?(Prism::StringNode)
        string = value.unescaped
        invalid.call if !string.valid_encoding? || string.strip.empty? || string.b.match?(/[\x00-\x08\x0a-\x1f\x7f]/)
        settings[key] = string
      else
        invalid.call
      end
    end
    settings
  end
  def freeze_call?(node)
    node.is_a?(Prism::CallNode) && node.name == :freeze && node.call_operator_loc&.slice == '.' &&
      node.arguments.nil? && node.block.nil?
  end

end
