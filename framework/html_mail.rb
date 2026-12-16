# frozen_string_literal: true

# Mail render scopes exist only in the native runtime, not in browser builds.
module HTML
  def self.mail_child(value)
    check_mail_child(value, []) if ::Fiber[:facet_mail_render]
    value
  end

  def self.check_mail_child(value, visited)
    case value
    when Fragment
      value.check_mail!
    when Keyed
      check_mail_child(value.value, visited)
    when Array
      return if visited.any? { |array| array.equal?(value) }

      visited << value
      value.each { |child| check_mail_child(child, visited) }
    end
  end
  private_class_method :check_mail_child

  # Checks that rendered content can be included in a mail view.
  class Fragment
    def check_mail!
      raise @script_location if @script_location && ::Fiber[:facet_mail_render]
    end
  end
end
