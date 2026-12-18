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
    ClientMount.new(JSON.generate(props), children, Scope.current_path)
  end

  def self.client_fragment(mount, fragment)
    mount.parts = fragment.parts
    Fragment.new([mount], fragment.script_location, fragment.metadata)
  end

  # A rendered client root stays distinct from HTML strings during assembly.
  class ClientMount
    attr_accessor :parts
    attr_reader :props, :children, :scope

    def initialize(props, children, scope = nil, parts: [])
      @parts = parts
      @props = props
      @children = children
      @scope = scope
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
      children ? HTML.attribute('data-ruby-tree', JSON.generate({ 'children' => children, 'records' => @records })) : ''
    end

    def props_json(mount, children)
      return mount.props if children || !mount.children

      # Props are a JSON object with a value field. Append the fragment without decoding the other fields.
      child_data = JSON.generate([true, parts_markup(mount.children.parts)])
      "#{mount.props.delete_suffix('}')},\"children\":#{child_data}}"
    end

    def parts_markup(parts)
      parts.map do |part|
        case part
        when ClientMount, PortalMount then part.markup
        else part
        end
      end.join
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
        else
          append_template_part(output, part.is_a?(PortalMount) ? part.markup : part)
        end
      end
    end

    def append_template_part(output, string)
      if output.last.is_a?(String)
        output.last << string
      else
        output << string.dup
      end
    end

    def reference(mount)
      return @references.fetch(mount) if @references.key?(mount)

      index = @records.length
      @references[mount] = index
      @records << []
      children = child_template(mount)
      @records[index] = record(mount, children)
      index
    end

    def record(mount, children)
      {
        'opening' => mount.parts.first,
        'body' => template(mount.parts.drop(1)),
        'props' => props_json(mount, children),
        'children' => children,
        'scope' => mount.scope
      }
    end

    def visible(parts)
      parts.map { |part| visible_part(part) }.join
    end

    def visible_part(part)
      case part
      when PortalMount then part.markup
      when ClientMount then visible_mount(part)
      else part
      end
    end

    def visible_mount(part)
      index = @references[part]
      return part.markup if index.nil?

      part.parts.first + HTML.attribute('data-ruby-mount', index) + visible(part.parts.drop(1))
    end
  end
end
