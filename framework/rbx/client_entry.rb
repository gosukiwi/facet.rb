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
          HTML.with_root_scope(%<call_site>s) do
            instance.facet_initial_render(value, **props)
          end
        end

        def facet_initial_render(%<parameters>s)
          HTML.client_fragment(HTML.prepare_client_mount({%<values>s}), render(%<props>s))
        end
      end
    RUBY

    BROWSER = <<~'RUBY'

      class %<owner>s
        def self.facet_mount(data)
          payload = JSON.parse(data)
          envelope = payload.is_a?(Hash) && payload.key?("props") && payload.key?("scope")
          props = envelope ? payload.fetch("props") : payload
          scope = envelope ? payload.fetch("scope") : nil
          props["children"] = HTML.unpack_client_children(props.fetch("children")) if props.key?("children")
          value = props.fetch("value")
          instance = value.nil? ? new : new(value)
          instance.facet_attach(props, scope)
          %<mounted>s
          instance
        end

        def facet_attach(props, scope)
          @request = FacetClientRequest.new
          @facet_focus = FacetClientFocus.new
          @js = FacetClientJs.new
          @facet_props = props
          @facet_scope = scope
        end

        attr_reader :request, :js

        def ref(name)
          FacetClientRef.new(@facet_focus, @js, name)
        end

        def facet_focus
          @facet_focus.take_command
        end

        def facet_js
          @js.take_command
        end

        def facet_dispatch(handler, event)
          %<dispatch>s
        end

        def facet_html
          HTML.with_scope_path(@facet_scope) do
            render(%<props>s).markup
          end
        end

        def facet_unmount
          %<unmounted>s
        end
      end
    RUBY

    private

    def server_entry(owner, keywords, edits, call_site)
      initial_value = initial_value_name(keywords)
      parameters = [
        initial_value,
        *keywords.map { |prop| edited_source(prop.location, edits, insertions: false) }
      ].join(', ')
      props = keywords.map { |prop| "#{prop.name}: #{prop.name}" }.join(', ')
      format(SERVER, owner: owner, parameters: parameters, values: server_values(keywords, initial_value), props: props,
                     call_site: call_site.dump)
    end

    def server_values(keywords, value)
      keywords.map { |prop| "#{prop.name.to_s.dump} => #{prop.name}" }.prepend("\"value\" => #{value}").join(', ')
    end

    def initial_value_name(keywords)
      name = '__facet_initial_value'
      name += '_' while keywords.any? { |prop| prop.name.to_s == name }
      name
    end

    def browser_entry(owner, keywords, methods, handlers)
      props = keywords.map { |prop| "#{prop.name}: @facet_props.fetch(#{prop.name.to_s.dump})" }.join(', ')
      format(BROWSER, owner: owner, props: props, mounted: methods.key?(:mounted) ? 'instance.mounted' : nil,
                      unmounted: methods.key?(:unmounted) ? 'unmounted' : nil,
                      dispatch: browser_dispatch(methods, handlers))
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
      (handlers.map(&:to_s) + methods.filter_map { |n, m| n.to_s if dispatchable_method?(n, m) }).uniq
    end

    def dispatchable_method?(name, method)
      return false if %i[initialize render mounted unmounted].include?(name)

      ClientJsHandlers.dispatchable_parameters?(method)
    end
  end
  private_constant :ClientEntry
end
