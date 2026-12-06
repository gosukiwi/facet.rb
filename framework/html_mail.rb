# frozen_string_literal: true

# Mail render scopes exist only in the native runtime, not in browser builds.
module HTML
  # Checks that rendered content can be included in a mail view.
  class Fragment
    def check_mail!
      raise @script_location if @script_location && ::Fiber[:facet_mail_render]
    end
  end
end
