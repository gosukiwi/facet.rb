# frozen_string_literal: true

# Serializes browser component mounts carried by markup fragments.
module HTML
  def self.prepare_client_mount(props)
    children = props['children']
    if children.is_a?(Fragment)
      props.delete('children')
    else
      props['children'] = [false, children] if props.key?('children')
      children = nil
    end
    ClientMount.new(JSON.generate(props), children)
  end

  def self.client_fragment(mount, fragment)
    mount.parts = fragment.parts
    Fragment.new([mount], fragment.script_location, fragment.metadata)
  end

  # A rendered client root stays distinct from HTML strings during assembly.
  class ClientMount
    attr_accessor :parts
    attr_reader :props, :children

    def initialize(props, children)
      @parts = []
      @props = props
      @children = children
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
      data = root.children ? JSON.generate(pack_props(root)) : root.props
      props = HTML.attribute('data-ruby-props', data)
      tree = @records.empty? ? '' : HTML.attribute('data-ruby-tree', JSON.generate(@records))
      root.parts.first + props + tree + visible(root.parts.drop(1))
    end

    private

    def pack_props(mount)
      props = JSON.parse(mount.props)
      return props unless mount.children

      parts = mount.children.parts
      props['children'] = parts.any? { |part| part.is_a?(ClientMount) } ? [2, template(parts)] : [true, parts.join]
      props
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
      props = pack_props(mount)
      @records[index] = [mount.parts.first, template(mount.parts.drop(1)), props]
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
