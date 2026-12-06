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

  def validate(program, path, rbx: false)
    pending = [program]
    until pending.empty?
      node = pending.pop
      pending.concat(node.compact_child_nodes)
      next unless node.is_a?(Prism::CallNode)
      if node.name == :path && constant_receiver?(node.receiver, :Facet)
        check(node, path)
      elsif rbx && node.name == :link_open && node.receiver.is_a?(Prism::ConstantPathNode) && node.receiver.parent.nil? && node.receiver.name == :HTML
        check_link(node, path)
      end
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
    keyword_error = "Facet.path accepts only params: and query:"
    keywords = {}
    entries.each do |entry|
      unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)
        fail_at.call(keyword_error)
      end
      name = entry.key.unescaped
      unless %w[params query].include?(name) && !keywords.key?(name)
        fail_at.call(keyword_error)
      end
      keywords[name] = entry.value
    end
    check_params(keywords["params"], names, fail_at)
  end

  def check_link(node, path)
    fail_at = ->(message) { raise "#{path}:#{node.location.start_line}: #{message}" }
    hash = node.arguments&.arguments&.first
    entries = hash.is_a?(Prism::HashNode) ? hash.elements : []
    props = entries.filter_map do |entry|
      [entry.key.unescaped, entry.value] if entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::StringNode)
    end.to_h
    pattern = unwrap_expression(props["to"])
    fail_at.call("Link requires a literal route pattern") unless pattern.is_a?(Prism::StringNode)
    names = @patterns[pattern.unescaped]
    fail_at.call("unknown route pattern #{pattern.unescaped.inspect}") unless names
    check_params(unwrap_expression(props["params"]), names, fail_at)
  end

  def unwrap_expression(node)
    if node.is_a?(Prism::ParenthesesNode) && node.body.is_a?(Prism::StatementsNode) && node.body.body.size == 1
      node.body.body.first
    else
      node
    end
  end

  def check_params(params, names, fail_at)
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
