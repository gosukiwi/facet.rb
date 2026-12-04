require "pathname"

module Facet
  module BuildClient
    def self.write(component, output)
      name = component.owner
      if component.adapter == :module_update
        adapter = <<~RUBY
          class FacetLegacyComponent
            attr_reader :value

            def initialize(text)
              @value = #{name}.update(text)
            end

            def update(text)
              @value = #{name}.update(text)
            end
          end
        RUBY
        name = "FacetLegacyComponent"
      end

      directory = Pathname.new(output).dirname.realpath
      import = Pathname.new(component.source).realpath.relative_path_from(directory).to_s
      imports = [import]
      if component.adapter == :events
        imports.unshift(*%w[html browser/event browser/form_response].map { |path| Pathname.new(File.join(__dir__, path)).relative_path_from(directory).to_s })
        initialize_component = "#{name}.facet_mount(text)"
        display = "facet_html"
        update = <<~RUBY
          payload = JSON.parse(text)
          handler = payload.fetch("handler").to_s
          if payload.fetch("type").to_s == "response"
            response = FacetFormResponse.new(payload.fetch("status").to_i, payload.fetch("body"))
            instance.facet_dispatch(handler, response)
            return JSON.generate({"markup" => instance.facet_html, "location" => response.location})
          end
          instance.facet_dispatch(handler, FacetEvent.new(payload))
        RUBY
        unmount = "instance.facet_unmount"
      else
        initialize_component = "#{name}.new(text)"
        display = component.adapter == :label ? "label.to_s" : "value.to_s"
        update = "instance.update(text)"
      end

      File.write(output, <<~RUBY)
        #{imports.map { |path| "require_relative #{path.dump}" }.join("\n")}

        #{adapter}
        module FacetClient
          INSTANCES = {}
          NEXT_HANDLE = [0]

          #: (String) -> Integer
          def self.mount(text)
            handle = NEXT_HANDLE[0]
            NEXT_HANDLE[0] = handle + 1
            INSTANCES[handle] = #{initialize_component}
            handle
          end

          #: (Integer) -> String
          def self.value(handle)
            INSTANCES.fetch(handle).#{display}
          end

          #: (Integer, String) -> String
          def self.update(handle, text)
            instance = INSTANCES.fetch(handle)
        #{update.lines.map { |line| "    #{line}" }.join.rstrip}
            instance.#{display}
          end

          #: (Integer) -> void
          def self.unmount(handle)
            instance = INSTANCES.fetch(handle)
            #{unmount}
            INSTANCES.delete(handle)
            nil
          end
        end
      RUBY
    end
  end
end
