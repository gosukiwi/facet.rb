# frozen_string_literal: true

require 'prism'
require_relative 'route_paths'

# Build-time route handler discovery and SETTINGS validation.
class RouteFile
  Info = Data.define(:name, :handlers, :settings)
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
    handlers = route_handlers
    settings = read_settings(nodes)
    if handlers.empty? && settings.nil?
      raise "#{@path}: define self.get, self.post, self.put, self.patch, or self.delete in #{@name}"
    end

    Info.new(name: @name, handlers: handlers, settings: settings)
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

  # Interprets only the static hash supported by route declarations.
  class Settings
    def initialize(path)
      @path = path
    end

    def parse(hash)
      hash = literal_hash(hash, allow_freeze: true)

      hash.elements.each_with_object({}) do |entry, settings|
        key = settings_key(entry)
        invalid_settings if settings.key?(key)
        settings[key] = key == 'constraints' ? constraints_value(entry.value) : header_value(entry.value)
      end
    end

    private

    def settings_key(entry)
      invalid_settings unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)

      key = entry.key.unescaped
      invalid_settings unless %w[cache_control constraints].include?(key)

      key
    end

    def constraints_value(node)
      return if node.is_a?(Prism::NilNode)

      literal_hash(node).elements.each_with_object({}) do |entry, constraints|
        key = constraint_key(entry)
        invalid_settings if constraints.key?(key)
        constraints[key] = constraint_pattern(entry.value)
      end
    end

    def literal_hash(node, allow_freeze: false)
      node = node.receiver if allow_freeze && freeze_call?(node)
      invalid_settings unless node.is_a?(Prism::HashNode) && node.opening_loc

      node
    end

    def constraint_key(entry)
      invalid_settings unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)

      key = entry.key.unescaped
      invalid_settings unless Facet::PARAMETER_SEGMENT.match?("[#{key}]")
      key
    end

    def constraint_pattern(value)
      return if value.is_a?(Prism::NilNode)

      invalid_settings unless value.is_a?(Prism::RegularExpressionNode)
      suffix = value.closing[1..]
      raise "#{@path}: constraint encoding modifiers /e, /s, and /n are unsupported" if suffix.match?(/[esn]/)
      if value.unescaped.match?(/(?:\A|[^\\])(?:\\\\)*\\g(?:<0>|'0')/)
        raise "#{@path}: constraint full-pattern recursion is unsupported"
      end

      compile_constraint(value, suffix)
    end

    def compile_constraint(value, suffix)
      original = Regexp.new(value.unescaped, value.options)
      source = anchored_source(original)
      return hash_delimited_pattern(value, original, source) if value.opening == '%r#'

      escaped = source.gsub(%r{\\.|/}m) { |part| part == '/' ? '\\/' : part }
      "/#{escaped}/#{suffix}"
    rescue RegexpError, ArgumentError
      invalid_settings
    end

    def hash_delimited_pattern(value, original, source)
      newline = source == "\\A(?:#{original.source})\\z" ? '' : "\n"
      "#{value.opening}\\A(?:#{value.content}#{newline})\\z#{value.closing}"
    end

    def anchored_source(original)
      source = "\\A(?:#{original.source})\\z"
      Regexp.new(source, original.options)
      source
    rescue RegexpError
      source = "\\A(?:#{original.source}\n)\\z"
      Regexp.new(source, original.options)
      source
    end

    def header_value(node)
      return if node.is_a?(Prism::NilNode)

      invalid_settings unless node.is_a?(Prism::StringNode)
      text = node.unescaped
      invalid_settings if !text.valid_encoding? || text.strip.empty? || text.b.match?(/[\x00-\x08\x0a-\x1f\x7f]/)

      text
    end

    def invalid_settings
      raise "#{@path}: invalid SETTINGS declaration"
    end

    def freeze_call?(node)
      node.is_a?(Prism::CallNode) && node.name == :freeze && node.call_operator_loc&.slice == '.' &&
        node.arguments.nil? && node.block.nil?
    end
  end
  private_constant :Settings
end
