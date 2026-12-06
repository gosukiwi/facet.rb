require "prism"

# Validates source calls while route patterns and source locations are available.
class BuildRoutePaths
  def initialize(patterns, root: nil, generated: [])
    @patterns = patterns
    @root = root
    @generated = generated
    @scanned = {}
  end

  def scan(path)
    path = File.realpath(path)
    return if @scanned[path]
    return unless path.start_with?("#{@root}/")
    return if @generated.any? { |directory| path.start_with?("#{directory}/") }

    @scanned[path] = true
    parsed = Prism.parse_file(path)
    validate(parsed.value, path) if parsed.success?
  end

  def validate(program, path)
    pending = [program]
    until pending.empty?
      node = pending.pop
      pending.concat(node.compact_child_nodes)
      next unless node.is_a?(Prism::CallNode)
      if node.name == :path && constant_receiver?(node.receiver, :Facet)
        check(node, path)
      elsif @root && import_call?(node)
        scan_import(node, path)
      end
    end
  end

  private

  def import_call?(node)
    return false if node.block
    if node.name == :autoload
      node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode) ||
        node.receiver.is_a?(Prism::ConstantReadNode) || node.receiver.is_a?(Prism::ConstantPathNode)
    else
      [:require, :require_relative].include?(node.name) &&
        (node.receiver.nil? || (node.call_operator == "." && constant_receiver?(node.receiver, :Kernel)))
    end
  end

  def scan_import(node, path)
    args = node.arguments&.arguments || []
    if node.name == :autoload
      return unless args.size == 2 && args.first.is_a?(Prism::SymbolNode)
      literal = args[1]
    else
      return unless args.size == 1
      literal = args.first
    end
    return unless literal.is_a?(Prism::StringNode)

    requested = literal.unescaped
    bases = node.name == :require_relative ? [File.dirname(path)] : [@root, File.join(@root, "lib")]
    bases.each do |base|
      candidate = File.expand_path(requested, base)
      candidate += ".rb" unless candidate.end_with?(".rb")
      next unless File.file?(candidate)

      scan(candidate)
      break
    end
  end

  def constant_receiver?(receiver, name)
    (receiver.is_a?(Prism::ConstantReadNode) && receiver.name == name) ||
      (receiver.is_a?(Prism::ConstantPathNode) && receiver.parent.nil? && receiver.name == name)
  end

  def check(node, path)
    fail_at = ->(message) { raise "#{path}:#{node.location.start_line}: #{message}" }
    args = node.arguments&.arguments || []
    pattern = args.first
    fail_at.call("Facet.path requires a literal route pattern") unless pattern.is_a?(Prism::StringNode)
    names = @patterns[pattern.unescaped]
    fail_at.call("unknown route pattern #{pattern.unescaped.inspect}") unless names
    options = args[1]
    fail_at.call("invalid Facet.path arguments") unless args.size <= 2 && (!options || options.is_a?(Prism::KeywordHashNode)) && !node.block
    entries = options ? options.elements : []
    unless entries.all? { |entry| entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode) && %w[params query].include?(entry.key.unescaped) } && entries.map { |entry| entry.key.unescaped }.uniq.size == entries.size
      fail_at.call("Facet.path accepts only params: and query:")
    end
    params = entries.find { |entry| entry.key.unescaped == "params" }&.value
    fail_at.call("Facet.path params must be a literal hash") if params && !params.is_a?(Prism::HashNode)
    keys = (params&.elements || []).map do |entry|
      unless entry.is_a?(Prism::AssocNode) && (entry.key.is_a?(Prism::SymbolNode) || entry.key.is_a?(Prism::StringNode))
        fail_at.call("Facet.path params must have literal names")
      end
      entry.key.unescaped
    end
    unless keys.sort == names.sort
      fail_at.call("Facet.path params must match route segments #{names.inspect}; got #{keys.inspect}")
    end
  end
end
