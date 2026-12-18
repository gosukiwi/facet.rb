# frozen_string_literal: true

# Stores render scope frames per Fiber for server-side concurrent rendering.
module HTML
  # Per-Fiber scope storage for server-side and mail rendering.
  module Scope
    # Stores the active render frame on the current Fiber.
    class FiberStorage
      def current
        ::Fiber[:facet_render_scope]
      end

      def store(frame)
        ::Fiber[:facet_render_scope] = frame
      end
    end

    self.storage = FiberStorage.new

    def self.mail_scope_current
      ::Fiber[:facet_mail_render]
    end

    def self.mail_scope_store(value)
      ::Fiber[:facet_mail_render] = value
    end
  end
end
