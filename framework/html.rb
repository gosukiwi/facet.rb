module HTML
  BOOLEAN_ATTRIBUTES = %w[
    allowfullscreen async autofocus autoplay checked controls default defer disabled
    formnovalidate inert ismap itemscope loop multiple muted nomodule novalidate
    open playsinline readonly required reversed selected
  ].freeze

  class Fragment
    attr_reader :markup

    def initialize(markup)
      @markup = markup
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
