# frozen_string_literal: true

class RBX
  # Generates the server and browser methods that share a component's render contract.
  module ClientEntry
    SERVER = <<~'RUBY'

      class %<owner>s
        def self.facet_client_component?
          true
        end

        def self.render(value: nil, **props)
          instance = value.nil? ? new : new(value)
          instance.facet_initial_render(value, **props)
        end

        def facet_initial_render(%<parameters>s)
          @facet_data = JSON.generate({%<values>s})
          render(%<props>s)
        end
      end
    RUBY

    BROWSER = <<~'RUBY'

      class %<owner>s
        def self.facet_mount(data)
          props = JSON.parse(data)
          value = props.fetch("value")
          instance = value.nil? ? new : new(value)
          instance.facet_attach(props, data)
          %<mounted>s
          instance
        end

        def facet_attach(props, data)
          @facet_request = FacetClientRequest.new
          @facet_focus = FacetClientFocus.new
          @facet_js = FacetClientJs.new
          @facet_props = props
          @facet_data = data
        end

        def request
          @facet_request
        end

        def js
          @facet_js
        end

        def ref(name)
          FacetClientRef.new(@facet_focus, @facet_js, name)
        end

        def facet_focus
          @facet_focus.take_command
        end

        def facet_js
          @facet_js.take_command
        end

        def facet_dispatch(handler, event)
          %<dispatch>s
        end

        def facet_html
          render(%<props>s).markup
        end

        def facet_unmount
          %<unmounted>s
        end
      end
    RUBY

    private

    def server_entry(owner, keywords, edits)
      initial_value = initial_value_name(keywords)
      parameters = [initial_value, *keywords.map { |prop| edited_source(prop.location, edits) }].join(', ')
      props = keywords.map { |prop| "#{prop.name}: #{prop.name}" }.join(', ')
      format(SERVER, owner: owner, parameters: parameters, values: server_values(keywords, initial_value), props: props)
    end

    def server_values(keywords, initial_value)
      values = ["\"value\" => #{initial_value}", *keywords.map { |prop| "#{prop.name.to_s.dump} => #{prop.name}" }]
      values.join(', ')
    end

    def initial_value_name(keywords)
      name = '__facet_initial_value'
      name += '_' while keywords.any? { |prop| prop.name.to_s == name }
      name
    end

    def browser_entry(owner, keywords, methods, handlers)
      props = keywords.map { |prop| "#{prop.name}: @facet_props.fetch(#{prop.name.to_s.dump})" }.join(', ')
      mounted = 'instance.mounted' if methods.key?(:mounted)
      unmounted = 'unmounted' if methods.key?(:unmounted)
      dispatch = browser_dispatch(methods, handlers)
      format(BROWSER, owner: owner, props: props, mounted: mounted, unmounted: unmounted, dispatch: dispatch)
    end

    def browser_dispatch(methods, handlers)
      calls = dispatch_handler_names(methods, handlers).map do |handler|
        parameters = methods.fetch(handler.to_sym).parameters&.compact_child_nodes || []
        argument = parameters.empty? ? '' : 'event'
        "    when #{handler.dump} then #{handler}(#{argument})"
      end
      "case handler\n#{calls.join("\n")}\n    end" unless calls.empty?
    end

    def dispatch_handler_names(methods, handlers)
      extra = methods.filter_map { |name, method| name.to_s if dispatchable_method?(name, method) }
      (handlers.map(&:to_s) + extra).uniq
    end

    def dispatchable_method?(name, method)
      return false if %i[render mounted unmounted].include?(name)

      parameters = method.parameters
      return true unless parameters
      return false if parameters.keywords.any? || parameters.keyword_rest || parameters.block || parameters.rest

      parameters.requireds.size + parameters.optionals.size + parameters.posts.size <= 1
    end
  end
  private_constant :ClientEntry
end
