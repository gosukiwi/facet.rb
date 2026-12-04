require "pathname"

module Facet
  module BuildClient
    def self.write(component, output)
      name = component.owner
      directory = Pathname.new(output).dirname.realpath
      import = Pathname.new(component.source).realpath.relative_path_from(directory).to_s
      imports = %w[html browser/event browser/form_response browser/client_request].map { |path| Pathname.new(File.join(__dir__, path)).relative_path_from(directory).to_s }
      imports << import

      File.write(output, <<~RUBY)
        #{imports.map { |path| "require_relative #{path.dump}" }.join("\n")}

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

          #: (Integer, String) -> String
          def self.update(handle, text)
            instance = INSTANCES.fetch(handle)
            payload = JSON.parse(text)
            handler = payload.fetch("handler").to_s
            if payload.fetch("type").to_s == "response"
              response = FacetFormResponse.new(payload.fetch("status").to_i, payload.fetch("body"))
              instance.facet_dispatch(handler, response)
              return JSON.generate({"markup" => instance.facet_html, "location" => response.location})
            end
            instance.facet_dispatch(handler, FacetEvent.new(payload))
            instance.facet_html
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
