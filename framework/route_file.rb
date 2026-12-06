# frozen_string_literal: true

require 'prism'
require_relative 'route_file_settings'
require_relative 'route_middleware_validation'

# Build-time route handler discovery and SETTINGS validation.
class RouteFile
  Info = Data.define(:name, :handlers, :settings, :path)
  VERBS = %i[get post put patch delete].freeze

  def self.read(path, name) = new(path, name).read

  def initialize(path, name)
    @path = path
    @name = name
    @declarations = []
  end

  def read
    nodes = parse
    @route = nodes.grep(Prism::ModuleNode).find { |node| node.constant_path.slice == @name }
    settings = read_settings(nodes)
    validate_middleware(settings) if settings&.key?('middleware')
    handlers = route_handlers
    if handlers.empty? && settings.nil?
      raise "#{@path}: define self.get, self.post, self.put, self.patch, or self.delete in #{@name}"
    end

    Info.new(name: @name, handlers: handlers, settings: settings, path: @path)
  end

  private

  def parse
    parsed = Prism.parse_file(@path)
    raise "#{@path}: #{parsed.errors.first.message}" unless parsed.success?

    parsed.value.statements.body
  end

  def route_handlers
    body = @route&.body
    return [] unless body.is_a?(Prism::StatementsNode)

    body.body.grep(Prism::DefNode).select do |definition|
      definition.receiver.is_a?(Prism::SelfNode) && VERBS.include?(definition.name)
    end
  end

  def validate_middleware(settings) = MiddlewareValidation.new(@path, @route).validate(settings)

  def read_settings(nodes)
    nodes.each { |node| visit(node, :outside) }
    raise "#{@path}: duplicate SETTINGS declaration" if @declarations.size > 1

    Settings.new(@path).parse(@declarations.first.value) unless @declarations.empty?
  end

  def visit(node, scope, direct: false)
    case node
    when Prism::ModuleNode then visit_module(node, scope)
    when Prism::ClassNode, Prism::SingletonClassNode then visit(node.body, :unrelated) if node.body
    when Prism::DefNode, Prism::LambdaNode then nil
    else
      record_declaration(node, direct) if settings_write?(node, scope)
      node.compact_child_nodes.each { |child| visit(child, scope) }
    end
  end

  def visit_module(node, scope)
    direct = node.equal?(@route)
    next_scope = module_scope(node.constant_path, scope, direct)
    body = node.body
    if body.is_a?(Prism::StatementsNode)
      body.body.each { |statement| visit(statement, next_scope, direct: direct) }
    elsif body
      visit(body, next_scope)
    end
  end

  def module_scope(path, scope, direct)
    recognized = direct || absolute_route?(path) || (scope == :outside && path.slice == @name)
    recognized ? :route : :unrelated
  end

  def record_declaration(node, direct)
    unless direct && node.is_a?(Prism::ConstantWriteNode) && node.name == :SETTINGS
      raise "#{@path}: invalid SETTINGS declaration"
    end

    @declarations << node
  end

  def absolute_route?(path)
    path.is_a?(Prism::ConstantPathNode) && path.parent.nil? && path.name.to_s == @name
  end

  def settings_write?(node, scope)
    case node
    when Prism::ConstantWriteNode, Prism::ConstantOperatorWriteNode, Prism::ConstantOrWriteNode, Prism::ConstantAndWriteNode
      scope == :route && node.name == :SETTINGS
    when Prism::ConstantPathWriteNode, Prism::ConstantPathOperatorWriteNode, Prism::ConstantPathOrWriteNode, Prism::ConstantPathAndWriteNode
      settings_target?(node.target, scope)
    when Prism::MultiWriteNode
      multi_target_settings?(node, scope)
    else
      false
    end
  end

  def settings_target?(node, scope)
    case node
    when Prism::ConstantTargetNode then scope == :route && node.name == :SETTINGS
    when Prism::ConstantPathNode, Prism::ConstantPathTargetNode
      node.name == :SETTINGS && route_reference?(node.parent, scope)
    when Prism::MultiTargetNode then multi_target_settings?(node, scope)
    when Prism::SplatNode then settings_target?(node.expression, scope)
    else false
    end
  end

  def multi_target_settings?(node, scope)
    (node.lefts + [node.rest] + node.rights).compact.any? { |target| settings_target?(target, scope) }
  end

  def route_reference?(parent, scope)
    return true if absolute_route?(parent) || (scope == :route && parent.is_a?(Prism::SelfNode))

    scope != :unrelated && parent.is_a?(Prism::ConstantReadNode) && parent.name.to_s == @name
  end
end
