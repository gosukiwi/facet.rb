module HTML
  BOOLEAN_ATTRIBUTES = %w[
    allowfullscreen async autofocus autoplay checked controls default defer disabled
    formnovalidate inert ismap itemscope loop multiple muted nomodule novalidate
    open playsinline readonly required reversed selected
  ].freeze

  class Fragment
    attr_reader :script_location

    def initialize(markup, script_location = nil)
      @markup = markup
      @script_location = script_location
      check_mail!
    end

    def markup
      check_mail!
      @markup
    end

    def check_mail!
      raise @script_location if @script_location && ::Fiber[:facet_mail_render]
    end
  end

  def self.mail_child(value)
    value.check_mail! if value.is_a?(Fragment)
    value
  end

  # RBX child values retain script provenance even when composed before mail rendering.
  class Child
    attr_reader :markup, :script_location

    def initialize(value)
      @markup = +""
      @script_location = HTML.append_child(@markup, value)
    end
  end

  def self.fragment(parts, script_location = nil)
    markup = +""
    parts.each do |part|
      if part.is_a?(Child)
        markup << part.markup
        script_location ||= part.script_location
      else
        markup << part
      end
    end
    Fragment.new(markup, script_location)
  end

  def self.append_child(markup, value)
    case value
    when Fragment
      markup << value.markup
      value.script_location
    when Array
      location = nil
      value.each do |item|
        child_location = append_child(markup, item)
        location ||= child_location
      end
      location
    when nil
      nil
    else
      markup << escape(value.to_s)
      nil
    end
  end

  def self.escape(text)
    text.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
        .gsub('"', "&quot;").gsub("'", "&#39;")
  end

  def self.attribute(name, value)
    if BOOLEAN_ATTRIBUTES.include?(name.downcase)
      return "" if value.nil? || value == false
      return " " + name if value == true
    end

    " " + name + '="' + escape(value.to_s) + '"'
  end

  def self.child(value)
    case value
    when Fragment
      value.markup
    when Array
      value.map { |item| child(item) }.join
    when nil
      ""
    else
      escape(value.to_s)
    end
  end
end
