# frozen_string_literal: true

class RBX
  # Lowers module and local function component tags to Ruby calls.
  module Components
    RUBY_KEYWORDS = %w[
      alias and begin break case class def do else elsif end ensure false for if in module
      next nil not or redo rescue retry return self super then true undef unless until when while yield
    ].freeze
    PROP_NAME = /\A[a-z_][A-Za-z0-9_]*\z/

    private

    def render_local_component(preserve_whitespace)
      name = expect(%r{[^\s/>]+})
      error("invalid local component name #{name}") unless name.match?(/\A[A-Z][A-Za-z0-9]*\z/)

      method = name.gsub(/([A-Z]+)([A-Z][a-z])/, '\\1_\\2').gsub(/([a-z0-9])([A-Z])/, '\\1_\\2').downcase
      error("invalid local component name #{name}") if RUBY_KEYWORDS.include?(method)

      render = component_call(read_tag(name), method, preserve_whitespace, closing_name: ".#{name}")
      @mail ? "HTML.mail_child(#{render})" : render
    end

    def render_component(tag, preserve_whitespace)
      render = component_call(tag, "#{tag.name}.render", preserve_whitespace)
      @mail ? mail_component(tag, render) : render
    end

    def component_call(tag, target, preserve_whitespace, closing_name: tag.name)
      validate_component_props!(tag)
      if spread_attributes?(tag)
        component_call_with_spreads(tag, target, preserve_whitespace, closing_name)
      else
        args = component_explicit_args(tag)
        args << component_children(tag, closing_name, preserve_whitespace) unless tag.closed
        "#{target}(#{args.join(', ')})"
      end
    end

    def validate_component_props!(tag)
      explicit_attributes(tag).each do |key,|
        error("invalid component prop #{key}") unless key.match?(PROP_NAME)
      end
    end

    def component_explicit_args(tag)
      explicit_attributes(tag).map do |key, value|
        "#{key}: #{value}"
      end
    end

    def component_call_with_spreads(tag, target, preserve_whitespace, closing_name)
      args = ["**#{component_props_builder(tag, closing_name)}.to_h"]
      args << component_children(tag, closing_name, preserve_whitespace) unless tag.closed
      "#{target}(#{args.join(', ')})"
    end

    def component_props_builder(tag, closing_name)
      paired = tag.closed ? '' : ', paired: true'
      tag.attributes.reduce("HTML::ComponentProps.new(#{closing_name.dump}#{paired})") do |builder, entry|
        component_props_step(builder, entry)
      end
    end

    def component_props_step(builder, entry)
      return "#{builder}.spread(#{entry.expression})" if spread_entry?(entry)

      key, value, = entry
      "#{builder}.set(#{key.dump}, #{value})"
    end

    def component_children(tag, closing_name, preserve_whitespace)
      error('paired components cannot specify children') if explicit_attributes(tag).any? { |key,| key == 'children' }
      pieces = children(closing_name, preserve_whitespace)
      "children: #{fragment(tag, pieces)}"
    end

    def mail_component(tag, render)
      diagnostic = "#{@path}:#{tag.line}: client component <#{tag.name}> is not allowed in mail views"
      "(if #{tag.name}.respond_to?(:facet_client_component?) && ::Fiber[:facet_mail_render] " \
        "then raise #{diagnostic.dump} else HTML.mail_child(#{render}) end)"
    end
  end
  private_constant :Components
end
