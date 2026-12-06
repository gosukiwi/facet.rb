require "prism"
require "find"

# Validates source calls while route patterns and source locations are available.
class BuildRoutePaths
  def initialize(patterns)
    @patterns = patterns
  end

  def validate_ruby_sources(root, excluded)
    Find.find(root) do |source|
      if source != root && (File.basename(source).start_with?(".") || excluded.include?(source))
        Find.prune
      end
      next unless File.file?(source) && !File.symlink?(source) && source.end_with?(".rb")

      parsed = Prism.parse_file(source)
      validate(parsed.value, source) if parsed.success?
    end
  end

  def validate(program, path)
    pending = [program]
    until pending.empty?
      node = pending.pop
      pending.concat(node.compact_child_nodes)
      next unless node.is_a?(Prism::CallNode) && node.name == :path && constant_receiver?(node.receiver, :Facet)

      check(node, path)
    end
  end

  private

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
    keywords = {}
    duplicate_keyword = false
    entries.each do |entry|
      unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)
        fail_at.call("Facet.path accepts only params: and query:")
      end
      name = entry.key.unescaped
      unless %w[params query].include?(name)
        fail_at.call("Facet.path accepts only params: and query:")
      end
      duplicate_keyword = true if keywords.key?(name)
      keywords[name] = entry
    end
    if duplicate_keyword
      fail_at.call("Facet.path accepts only params: and query:")
    end
    params = keywords["params"]&.value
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
