# frozen_string_literal: true

class RBX
  # Lowers module and local function component tags to Ruby calls.
  module Components
    RUBY_KEYWORDS = %w[
      alias and begin break case class def do else elsif end ensure false for if in module
      next nil not or redo rescue retry return self super then true undef unless until when while yield
    ].freeze

    private

    def render_local_component(preserve_whitespace, offset)
      name = expect(%r{[^\s/>]+})
      error("invalid local component name #{name}") unless name.match?(/\A[A-Z][A-Za-z0-9]*\z/)

      method = name.gsub(/([A-Z]+)([A-Z][a-z])/, '\\1_\\2').gsub(/([a-z0-9])([A-Z])/, '\\1_\\2').downcase
      error("invalid local component name #{name}") if RUBY_KEYWORDS.include?(method)
      @local_component_methods << method

      render = component_call(read_tag(name, offset), method, preserve_whitespace, closing_name: ".#{name}")
      @mail ? "HTML.mail_child(#{render})" : render
    end

    def render_component(tag, preserve_whitespace)
      render = component_call(tag, "#{tag.name}.render", preserve_whitespace)
      @mail ? mail_component(tag, render) : render
    end

    def component_call(tag, target, preserve_whitespace, closing_name: tag.name)
      key_expression, arguments = component_arguments(tag, preserve_whitespace, closing_name)
      component_invocation_call(tag, target, arguments, key_expression, closing_name)
    end

    def component_arguments(tag, preserve_whitespace, closing_name)
      arguments = []
      key_expression = collect_component_props(tag, arguments)
      add_component_children(tag, closing_name, preserve_whitespace, arguments) unless tag.closed
      [key_expression, arguments]
    end

    def collect_component_props(tag, arguments)
      key_expression = 'nil'
      tag.attributes.each do |name, value|
        if name.casecmp?('key')
          key_expression = value
        else
          add_component_prop(name, value, arguments)
        end
      end
      key_expression
    end

    def add_component_prop(name, value, arguments)
      error("invalid component prop #{name}") unless name.match?(/\A[a-z_]\w*\z/)
      arguments << [name, value]
    end

    def add_component_children(tag, closing_name, preserve_whitespace, arguments)
      error('paired components cannot specify children') if tag.attributes.any? { |name,| name == 'children' }
      arguments << ['children', fragment(tag, children(closing_name, preserve_whitespace))]
    end

    def component_invocation_call(tag, target, arguments, key_expression, closing_name)
      call_site = "#{@path}:t#{tag.offset}"
      tag_name = component_key_name(tag, closing_name)
      development = @development ? 'true' : 'false'
      header = "HTML.component_invocation(#{call_site.dump}, #{key_expression}, #{tag_name.dump}, " \
               "development: #{development}"
      return "#{header}) { #{target}() }" if arguments.empty?

      component_invocation_block(header, tag, target, arguments)
    end

    def component_invocation_block(header, tag, target, arguments)
      phase = "__facet_phase_#{tag.offset}"
      values = "__facet_values_#{tag.offset}"
      prepared = arguments.map { |_name, expression| expression }.join(', ')
      call_arguments = arguments.each_with_index.map do |(name, _expression), index|
        "#{name}: #{values}[#{index}]"
      end.join(', ')
      "#{header}, phased: true) do |#{phase}, #{values}| " \
        "if #{phase} == :prepare; [#{prepared}]; else; #{target}(#{call_arguments}); end; end"
    end

    def component_key_name(tag, closing_name)
      closing_name.start_with?('.') ? closing_name : tag.name
    end

    def mail_component(tag, render)
      diagnostic = "#{@path}:#{tag.line}: client component <#{tag.name}> is not allowed in mail views"
      "(if #{tag.name}.respond_to?(:facet_client_component?) && ::Fiber[:facet_mail_render] " \
        "then raise #{diagnostic.dump} else HTML.mail_child(#{render}) end)"
    end
  end
  private_constant :Components
end
