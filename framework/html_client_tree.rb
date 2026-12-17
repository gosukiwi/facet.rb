# frozen_string_literal: true

# Serializes browser component mounts carried by markup fragments.
module HTML
  CLIENT_SYMBOL_KEY = '__facet_client_symbol'
  CLIENT_HASH_KEY = '__facet_client_hash'
  private_constant :CLIENT_SYMBOL_KEY, :CLIENT_HASH_KEY

  def self.prepare_client_mount(props)
    children = props['children']
    if children.is_a?(Fragment)
      props.delete('children')
    else
      props['children'] = [false, children] if props.key?('children')
      children = nil
    end
    ClientMount.new(JSON.generate(encode_client_props(props)), children, Scope.current_path)
  end

  def self.encode_client_props(value)
    case value
    when Symbol then { CLIENT_SYMBOL_KEY => value.to_s }
    when Array then value.map { |item| encode_client_props(item) }
    when Hash then encode_client_hash(value)
    else value
    end
  end

  def self.encode_client_hash(value)
    return encode_client_hash_pairs(value) if value.keys.any? { |key| key.is_a?(Symbol) }

    encoded = encode_client_hash_values(value)
    return { CLIENT_HASH_KEY => encoded.map { |key, item| [key, item] } } if sentinel_hash?(encoded)

    encoded
  end

  def self.encode_client_hash_pairs(value)
    pairs = value.map { |key, item| [encode_client_props(key), encode_client_props(item)] }
    { CLIENT_HASH_KEY => pairs }
  end

  def self.encode_client_hash_values(value)
    value.transform_values { |item| encode_client_props(item) }
  end

  def self.sentinel_hash?(value)
    client_symbol_hash?(value) || client_hash_wrapper?(value)
  end
  private_class_method :encode_client_props, :encode_client_hash, :encode_client_hash_pairs,
                       :encode_client_hash_values, :sentinel_hash?

  def self.revive_client_props(value)
    case value
    when Array then value.map { |item| revive_client_props(item) }
    when Hash then revive_client_hash(value)
    else value
    end
  end

  def self.revive_client_hash(value)
    return value[CLIENT_SYMBOL_KEY].to_sym if client_symbol_hash?(value)
    return revive_client_hash_pairs(value[CLIENT_HASH_KEY]) if client_hash_wrapper?(value)

    value.transform_values { |item| revive_client_props(item) }
  end

  def self.client_symbol_hash?(value)
    value.size == 1 && value.key?(CLIENT_SYMBOL_KEY) && value[CLIENT_SYMBOL_KEY].is_a?(String)
  end

  def self.client_hash_wrapper?(value)
    value.size == 1 && value.key?(CLIENT_HASH_KEY) && value[CLIENT_HASH_KEY].is_a?(Array)
  end

  def self.revive_client_hash_pairs(pairs)
    pairs.each_with_object({}) do |pair, result|
      result[revive_client_props(pair[0])] = revive_client_props(pair[1])
    end
  end
  private_class_method :revive_client_hash, :client_symbol_hash?, :client_hash_wrapper?, :revive_client_hash_pairs

  def self.client_fragment(mount, fragment)
    mount.parts = fragment.parts
    Fragment.new([mount], fragment.script_location, fragment.metadata)
  end

  # A rendered client root stays distinct from HTML strings during assembly.
  class ClientMount
    attr_accessor :parts, :scope
    attr_reader :props, :children

    def initialize(props, children, scope = nil, parts: [])
      @parts = parts
      @props = props
      @children = children
      @scope = scope
    end

    def copy(parts: @parts, props: @props, children: @children, scope: @scope)
      self.class.new(props, children, scope, parts: parts)
    end

    def markup
      ClientTree.new.markup(self)
    end
  end

  # Stores each nested mount once, using numeric references in shallow templates.
  class ClientTree
    def initialize
      @references = {}.compare_by_identity
      @records = []
    end

    def markup(root)
      children = child_template(root)
      scope = scope_attribute(root)
      props = HTML.attribute('data-ruby-props', props_json(root, children))
      tree = tree_attribute(children)
      root.parts.first + scope + props + tree + visible(root.parts.drop(1))
    end

    private

    def scope_attribute(root)
      root.scope ? HTML.attribute('data-ruby-scope', root.scope) : ''
    end

    def tree_attribute(children)
      children ? HTML.attribute('data-ruby-tree', JSON.generate([children, @records])) : ''
    end

    def props_json(mount, children)
      return mount.props if children || !mount.children

      # Props are a JSON object with a value field. Append the fragment without decoding the other fields.
      child_data = JSON.generate([true, mount.children.parts.join])
      "#{mount.props.delete_suffix('}')},\"children\":#{child_data}}"
    end

    def child_template(mount)
      return unless mount.children

      parts = mount.children.parts
      template(parts) if parts.any? { |part| part.is_a?(ClientMount) }
    end

    def template(parts)
      parts.each_with_object([]) do |part, output|
        if part.is_a?(ClientMount)
          output << reference(part)
        elsif output.last.is_a?(String)
          output.last << part
        else
          output << part.dup
        end
      end
    end

    def reference(mount)
      return @references.fetch(mount) if @references.key?(mount)

      index = @records.length
      @references[mount] = index
      @records << []
      children = child_template(mount)
      @records[index] = [mount.parts.first, template(mount.parts.drop(1)), props_json(mount, children), children,
                         mount.scope]
      index
    end

    def visible(parts)
      parts.map do |part|
        next part unless part.is_a?(ClientMount)

        index = @references[part]
        next part.markup if index.nil?

        part.parts.first + HTML.attribute('data-ruby-mount', index) + visible(part.parts.drop(1))
      end.join
    end
  end
end
