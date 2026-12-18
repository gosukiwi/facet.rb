# frozen_string_literal: true

require 'pathname'

module Facet
  # Writes the Spinel entry point for one browser component.
  module BuildClient
    ENTRY = <<~RUBY
      require "facet/browser"
      require_relative %<import>s

      module FacetClient
        INSTANCES = {}
        NEXT_HANDLE = [0]

        #: (String) -> Integer
        def self.mount(text)
          handle = NEXT_HANDLE.fetch(0)
          NEXT_HANDLE[0] = handle + 1
          INSTANCES[handle] = %<owner>s.facet_mount(text)
          handle
        end

        # CRuby test helper; not an exported WASM entry. Keeps props JSON text unchanged.
        #: (String, ?String) -> Integer
        def self.mount_scoped(text, scope = nil)
          mount('{"props":' + text + ',"scope":' + JSON.generate(scope) + '}')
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

        #: (Integer) -> String
        def self.js(handle)
          INSTANCES.fetch(handle).facet_js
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
          if payload["kind"] == "js"
            value = payload["value"]
            if value.is_a?(Hash) && value.key?("__facet_js_ref") && value.size == 1
              value = FacetClientJsObject.new(instance.js, value.fetch("__facet_js_ref"))
            end
            instance.facet_dispatch(handler, value)
            return JSON.generate({"markup" => instance.facet_html})
          end
          event = FacetEvent.new(payload)
          instance.facet_dispatch(handler, event)
          JSON.generate({"markup" => instance.facet_html, "prevent_default" => event.default_prevented?})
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

    def self.write(component, output)
      directory = Pathname.new(output).dirname.realpath
      import = Pathname.new(component.source).realpath.relative_path_from(directory).to_s
      File.write(output, format(ENTRY, import: import.dump, owner: component.owner))
    end
  end
end
