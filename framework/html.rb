module HTML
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
