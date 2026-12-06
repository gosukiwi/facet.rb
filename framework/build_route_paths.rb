# frozen_string_literal: true

require 'prism'
require 'find'

# Validates source calls while route patterns and source locations are available.
class BuildRoutePaths
  def initialize(patterns)
    @patterns = patterns
  end

  def validate_ruby_sources(root, excluded)
    Find.find(root) do |source|
      Find.prune if source != root && (File.basename(source).start_with?('.') || excluded.include?(source))
      next unless File.file?(source) && !File.symlink?(source) && source.end_with?('.rb')

      parsed = Prism.parse_file(source)
      validate(parsed.value, source) if parsed.success?
    end
  end

  def validate(program, path, links: {})
    pending = [program]
    until pending.empty?
      node = pending.pop
      pending.concat(node.compact_child_nodes)
      next unless node.is_a?(Prism::CallNode)

      if (link = links[node.location.start_offset])
        hash = node.arguments.arguments.first
        props = hash.elements.to_h { |entry| [entry.key.unescaped, entry.value] }
        validate_link(props['to'], props['params'], path, link)
      elsif node.name == :path && constant_receiver?(node.receiver, :Facet)
        check(node, path)
      end
    end
  end

  def validate_link(to, params, path, line)
    fail_at = ->(message) { raise "#{path}:#{line}: #{message}" }
    names = check_pattern(unwrap_expression(to), 'Link', fail_at)
    check_params(unwrap_expression(params), names, fail_at)
  end

  private

  def constant_receiver?(receiver, name)
    (receiver.is_a?(Prism::ConstantReadNode) && receiver.name == name) ||
      (receiver.is_a?(Prism::ConstantPathNode) && receiver.parent.nil? && receiver.name == name)
  end

  def check(node, path)
    fail_at = ->(message) { raise "#{path}:#{node.location.start_line}: #{message}" }
    args = node.arguments&.arguments || []
    names = check_pattern(args.first, 'Facet.path', fail_at)
    options = args[1]
    unless args.size <= 2 && (!options || options.is_a?(Prism::KeywordHashNode)) && !node.block
      fail_at.call('invalid Facet.path arguments')
    end
    entries = options ? options.elements : []
    keyword_error = 'Facet.path accepts only params: and query:'
    keywords = {}
    entries.each do |entry|
      fail_at.call(keyword_error) unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)
      name = entry.key.unescaped
      fail_at.call(keyword_error) unless %w[params query].include?(name) && !keywords.key?(name)
      keywords[name] = entry.value
    end
    check_params(keywords['params'], names, fail_at)
  end

  def check_pattern(pattern, caller_name, fail_at)
    fail_at.call("#{caller_name} requires a literal route pattern") unless pattern.is_a?(Prism::StringNode)
    names = @patterns[pattern.unescaped]
    fail_at.call("unknown route pattern #{pattern.unescaped.inspect}") unless names
    names
  end

  def unwrap_expression(node)
    if node.is_a?(Prism::ParenthesesNode) && node.body.is_a?(Prism::StatementsNode) && node.body.body.size == 1
      node.body.body.first
    else
      node
    end
  end

  def check_params(params, names, fail_at)
    fail_at.call('Facet.path params must be a literal hash') if params && !params.is_a?(Prism::HashNode)
    keys = (params&.elements || []).map do |entry|
      unless entry.is_a?(Prism::AssocNode) && (entry.key.is_a?(Prism::SymbolNode) || entry.key.is_a?(Prism::StringNode))
        fail_at.call('Facet.path params must have literal names')
      end
      entry.key.unescaped
    end
    return if keys.sort == names.sort

    fail_at.call("Facet.path params must match route segments #{names.inspect}; got #{keys.inspect}")
  end
end
