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
  end
end
