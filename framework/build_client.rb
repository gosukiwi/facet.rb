require "pathname"

module Facet
  module BuildClient
    def self.write(component, output)
      name = component.owner
      directory = Pathname.new(output).dirname.realpath
      import = Pathname.new(component.source).realpath.relative_path_from(directory).to_s
      File.write(output, <<~RUBY)
        require "facet/browser"
        require_relative #{import.dump}

        module FacetClient
          INSTANCES = {}
          NEXT_HANDLE = [0]

          #: (String) -> Integer
          def self.mount(text)
            handle = NEXT_HANDLE[0]
            NEXT_HANDLE[0] = handle + 1
            INSTANCES[handle] = #{name}.facet_mount(text)
            handle
          end

          #: (Integer) -> String
          def self.value(handle)
            INSTANCES.fetch(handle).facet_html
          end

          #: (Integer) -> String
          def self.request(handle)
            INSTANCES.fetch(handle).request.take_command
          end

          #: (Integer) -> String
          def self.focus(handle)
            INSTANCES.fetch(handle).facet_focus
          end

          #: (Integer, String) -> String
          def self.update(handle, text)
            instance = INSTANCES.fetch(handle)
            payload = JSON.parse(text)
            handler = payload.fetch("handler").to_s
            if payload["kind"] == "response"
              response = FacetFormResponse.new(payload.fetch("status").to_i, payload.fetch("body"))
              instance.facet_dispatch(handler, response)
              return JSON.generate({"markup" => instance.facet_html, "location" => response.location})
            end
            event = FacetEvent.new(payload)
            instance.facet_dispatch(handler, event)
            markup = instance.facet_html
            if payload["kind"] == "native_event"
              return JSON.generate({"markup" => markup, "prevent_default" => event.default_prevented?})
            end
            markup
          end

          #: (Integer) -> void
          def self.unmount(handle)
            instance = INSTANCES.fetch(handle)
            instance.facet_unmount
            INSTANCES.delete(handle)
            nil
          end
        end
      RUBY
    end
  end
end
