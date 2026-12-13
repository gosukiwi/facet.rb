# frozen_string_literal: true

class RBX
  # Lowers module and local function component tags to Ruby calls.
  module Components
    RUBY_KEYWORDS = %w[
      alias and begin break case class def do else elsif end ensure false for if in module
      next nil not or redo rescue retry return self super then true undef unless until when while yield
    ].freeze

    private

    def render_local_component
      name = expect(%r{[^\s/>]+})
      error("invalid local component name #{name}") unless name.match?(/\A[A-Z][A-Za-z0-9]*\z/)

      method = name.gsub(/([A-Z]+)([A-Z][a-z])/, '\\1_\\2').gsub(/([a-z0-9])([A-Z])/, '\\1_\\2').downcase
      error("invalid local component name #{name}") if RUBY_KEYWORDS.include?(method)

      render = component_call(read_tag(name), method)
      @mail ? "HTML.mail_child(#{render})" : render
    end

    def render_component(tag)
      render = component_call(tag, "#{tag.name}.render")
      @mail ? mail_component(tag, render) : render
    end

    def component_call(tag, target)
      error('components must be self-closing') unless tag.closed

      args = tag.attributes.map do |key, value|
        error("invalid component prop #{key}") unless key.match?(/\A[a-z_]\w*\z/)
        "#{key}: #{value}"
      end
      "#{target}(#{args.join(', ')})"
    end

    def mail_component(tag, render)
      diagnostic = "#{@path}:#{tag.line}: client component <#{tag.name}> is not allowed in mail views"
      "(if #{tag.name}.respond_to?(:facet_client_component?) && ::Fiber[:facet_mail_render] " \
        "then raise #{diagnostic.dump} else HTML.mail_child(#{render}) end)"
    end
  end
  private_constant :Components
end
