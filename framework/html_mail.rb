# frozen_string_literal: true

# Mail render scopes exist only in the native runtime, not in browser builds.
module HTML
  def self.mail_child(value)
    return value unless ::Fiber[:facet_mail_render]

    case value
    when Fragment then value.check_mail!
    when Array then value.each { |child| mail_child(child) }
    end
    value
  end

  # Checks that rendered content can be included in a mail view.
  class Fragment
    def check_mail!
      raise @script_location if @script_location && ::Fiber[:facet_mail_render]
    end
  end
end
