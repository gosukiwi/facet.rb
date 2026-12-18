# frozen_string_literal: true

class RBX
  # Compiles the reserved Portal tag into an HTML.portal invocation.
  module Portal
    private

    def named_element(name, preserve_whitespace, offset)
      return render_portal(preserve_whitespace, offset) if name == 'Portal'

      super
    end

    def render_portal(preserve_whitespace, offset)
      tag = read_tag('Portal', offset)
      validate_portal_tag(tag)
      contents = fragment(tag, children('Portal', preserve_whitespace))
      "HTML.portal(#{call_site(tag.offset).dump}, #{portal_target_expression(tag)}#{development_keyword}) " \
        "{ #{contents} }"
    end

    def validate_portal_tag(tag)
      portal_error(tag, 'Portal is only allowed in client components') unless @client && !@mail
      portal_error(tag, 'Portal must be paired with a closing tag') if tag.closed
      tag.attributes.each do |name,|
        next if name == 'to'

        portal_error(tag, "Portal does not accept #{name}")
      end
    end

    def portal_target_expression(tag)
      to = tag.attributes.find { |name,| name == 'to' }
      to ? to[1] : 'nil'
    end

    def development_keyword
      @development ? ', development: true' : ''
    end

    def portal_error(tag, message)
      raise "#{@path}:#{tag.line}: #{message}"
    end
  end
  private_constant :Portal
end
