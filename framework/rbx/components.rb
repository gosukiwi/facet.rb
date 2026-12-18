# frozen_string_literal: true

class RBX
  # Lowers module and local function component tags to Ruby calls.
  module Components
    RUBY_KEYWORDS = %w[
      alias and begin break case class def do else elsif end ensure false for if in module
      next nil not or redo rescue retry return self super then true undef unless until when while yield
    ].freeze

    # Collects the key, keyword arguments, and pre-evaluated locals for one component call.
    class ComponentArguments
      attr_reader :key_expression, :arguments, :evaluations

      def initialize
        @key_expression = 'nil'
        @arguments = []
        @evaluations = []
      end

      def set_key(local) # rubocop:disable Naming/AccessorMethodName
        @key_expression = local
      end

      def append_evaluation(tag, expression)
        local = "__facet_tag_arg_#{tag.offset}_#{@evaluations.length}"
        @evaluations << [local, expression]
        local
      end

      def add_argument(name, local)
        @arguments << [name, local]
      end
    end

    private

    def render_local_component(preserve_whitespace, offset)
      name = expect(%r{[^\s/>]+})
      error("invalid local component name #{name}") unless name.match?(/\A[A-Z][A-Za-z0-9]*\z/)

      method = name.gsub(/([A-Z]+)([A-Z][a-z])/, '\\1_\\2').gsub(/([a-z0-9])([A-Z])/, '\\1_\\2').downcase
      error("invalid local component name #{name}") if RUBY_KEYWORDS.include?(method)

      render = component_call(read_tag(name, offset), method, preserve_whitespace, closing_name: ".#{name}")
      @mail ? "HTML.mail_child(#{render})" : render
    end

    def render_component(tag, preserve_whitespace)
      render = component_call(tag, "#{tag.name}.render", preserve_whitespace)
      @mail ? mail_component(tag, render) : render
    end

    def component_call(tag, target, preserve_whitespace, closing_name: tag.name)
      invocation = component_arguments(tag, preserve_whitespace, closing_name)
      component_invocation_call(tag, target, invocation, closing_name)
    end

    def component_arguments(tag, preserve_whitespace, closing_name)
      invocation = ComponentArguments.new
      collect_component_props(tag, invocation)
      add_component_children(tag, closing_name, preserve_whitespace, invocation) unless tag.closed
      invocation
    end

    def collect_component_props(tag, invocation)
      tag.attributes.each do |name, value|
        local = append_component_evaluation(tag, invocation, value)
        if name.casecmp?('key')
          invocation.set_key(local)
        else
          add_component_prop(name, local, invocation)
        end
      end
    end

    def append_component_evaluation(tag, invocation, expression)
      invocation.append_evaluation(tag, expression)
    end

    def add_component_prop(name, local, invocation)
      error("invalid component prop #{name}") unless name.match?(/\A[a-z_]\w*\z/)
      invocation.add_argument(name, local)
    end

    def add_component_children(tag, closing_name, preserve_whitespace, invocation)
      error('paired components cannot specify children') if tag.attributes.any? { |name,| name == 'children' }
      local = append_component_evaluation(tag, invocation, fragment(tag, children(closing_name, preserve_whitespace)))
      invocation.add_argument('children', local)
    end

    def component_invocation_call(tag, target, invocation, closing_name)
      source = component_invocation_source(tag, target, invocation, closing_name)
      evaluations = invocation.evaluations
      return source if evaluations.empty?

      assignments = evaluations.map { |local, expression| "#{local} = #{expression}" }.join('; ')
      "(#{assignments}; #{source})"
    end

    def component_invocation_source(tag, target, invocation, closing_name)
      site = call_site(tag.offset)
      tag_name = component_key_name(tag, closing_name)
      call_arguments = invocation.arguments.map { |name, local| "#{name}: #{local}" }.join(', ')
      "HTML.component_invocation(#{site.dump}, #{invocation.key_expression}, #{tag_name.dump}, " \
        "development: #{@development ? 'true' : 'false'}) { #{target}(#{call_arguments}) }"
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
