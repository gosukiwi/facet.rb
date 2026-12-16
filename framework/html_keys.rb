# frozen_string_literal: true

# Adds RBX key normalization and internal DOM marker helpers to HTML fragments.
module HTML
  KEY_ATTRIBUTE = 'data-ruby-key'
  VOID_ELEMENTS = %w[area base br col embed hr img input link meta param source track wbr].freeze
  RAW_TEXT_ELEMENTS = %w[script style].freeze

  # Normalizes an RBX key and returns its HTML marker attribute, or an empty string when unkeyed.
  def self.rbx_key_attribute(tag_name, value)
    key = normalize_rbx_key(tag_name, value)
    return '' if key.nil?

    attribute(KEY_ATTRIBUTE, key)
  end

  # Applies a component call's key to every top-level element rendered by the component.
  def self.component_key(value, key, tag_name)
    normalized = normalize_rbx_key(tag_name, key)
    return value if normalized.nil?

    marker = attribute(KEY_ATTRIBUTE, normalized)
    mark_keyed_value(value, marker)
  end

  def self.normalize_rbx_key(tag_name, value)
    return nil if value.nil?

    case value
    when String, Symbol, Numeric, TrueClass, FalseClass
      value.to_s
    else
      raise "<#{tag_name}> key must be a String, Symbol, Numeric, or Boolean, got #{value.inspect}"
    end
  end

  def self.mark_keyed_value(value, marker)
    case value
    when Fragment
      Fragment.new(mark_keyed_parts(value.parts, marker), value.script_location, value.metadata)
    when Array
      value.map { |item| mark_keyed_value(item, marker) }
    else
      value
    end
  end

  def self.mark_keyed_parts(parts, marker)
    KeyMarker.new(marker).mark(parts)
  end
  private_class_method :mark_keyed_value, :mark_keyed_parts

  # Scans normal markup text and opening tags across fragment part boundaries.
  module KeyNormalScan
    private

    def advance(string, index, output)
      case @mode
      when :raw then scan_raw(string, index, output)
      when :comment then scan_until(string, index, output, '-->', :normal)
      when :declaration then scan_until(string, index, output, '>', :normal)
      when :tag then scan_tag(string, index, output)
      else scan_normal(string, index, output)
      end
    end

    def scan_normal(string, index, output)
      rest = string[index..]
      relative = rest.index('<')
      return append_rest(rest, output, string.length) unless relative

      opening = index + relative
      output << rest[...relative]
      scan_markup(string, opening, output)
    end

    def append_rest(rest, output, length)
      output << rest
      length
    end

    def scan_markup(string, opening, output)
      rest = string[opening..]
      return scan_comment_open(opening, output) if rest.start_with?('<!--')
      return scan_close_open(opening, output) if rest.start_with?('</')
      return scan_declaration_open(string, opening, output) if rest.start_with?('<!', '<?')

      match = /\A<([A-Za-z][A-Za-z0-9:-]*)/.match(rest)
      match ? scan_opening_tag(match[1], opening, output) : scan_less_than(opening, output)
    end

    def scan_comment_open(opening, output)
      output << '<!--'
      @mode = :comment
      opening + 4
    end

    def scan_close_open(opening, output)
      output << '</'
      @mode = :tag
      @tag_kind = :closing
      @quote = nil
      @pending_slash = false
      opening + 2
    end

    def scan_declaration_open(string, opening, output)
      output << string[opening, 2]
      @mode = :declaration
      opening + 2
    end

    def scan_less_than(opening, output)
      output << '<'
      opening + 1
    end

    def scan_opening_tag(name, opening, output)
      output << '<' << name
      output << @marker if @depth.zero?
      @mode = :tag
      @tag_kind = :opening
      @tag_name = name.downcase
      @quote = nil
      @pending_slash = false
      opening + 1 + name.length
    end
  end

  # Tracks tag syntax, quoted attributes, comments, declarations, and raw text elements.
  module KeyTagScan
    private

    def scan_until(string, index, output, terminator, next_mode)
      relative = string[index..].index(terminator)
      return append_rest(string[index..], output, string.length) unless relative

      found = index + relative
      output << string[index...(found + terminator.length)]
      @mode = next_mode
      found + terminator.length
    end

    def scan_tag(string, index, output)
      char = string[index]
      if @quote
        output << char
        @quote = nil if char == @quote
        return index + 1
      end
      output << char
      track_tag_char(char)
      index + 1
    end

    def track_tag_char(char)
      case char
      when '"', "'" then @quote = char
      when '>' then finish_tag
      when '/' then @pending_slash = true
      when ' ', "\t", "\n", "\r" then nil
      else @pending_slash = false
      end
    end

    def finish_tag
      if @tag_kind == :closing
        finish_closing_tag
      else
        finish_opening_tag
      end
      @tag_kind = nil
      @tag_name = nil
      @pending_slash = false
    end

    def finish_closing_tag
      @depth -= 1 if @depth.positive?
      @mode = :normal
    end

    def finish_opening_tag
      if @pending_slash || VOID_ELEMENTS.include?(@tag_name)
        @mode = :normal
        return
      end
      @depth += 1
      @mode = :normal
      start_raw_text(@tag_name)
    end

    def start_raw_text(name)
      return unless RAW_TEXT_ELEMENTS.include?(name)

      @raw_tag = name
      @mode = :raw
    end

    def scan_raw(string, index, output)
      rest = string[index..]
      match = raw_text_closing(rest)
      return append_rest(rest, output, string.length) unless match

      offset = match.begin(0)
      output << rest[...offset]
      close_raw_text
      index + offset
    end

    def raw_text_closing(rest)
      %r{</#{Regexp.escape(@raw_tag)}(?=[\s>/])}i.match(rest)
    end

    def close_raw_text
      @raw_tag = nil
      @mode = :normal
    end
  end

  # Tracks scan state across fragment parts and preserves client mount parts.
  class KeyScanner
    include KeyNormalScan
    include KeyTagScan

    def initialize(marker)
      @marker = marker
      @depth = 0
      @mode = :normal
      @tag_kind = nil
      @tag_name = nil
      @raw_tag = nil
      @quote = nil
      @pending_slash = false
    end

    def scan(string)
      output = +''
      index = 0
      index = advance(string, index, output) while index < string.length
      output
    end

    def top_level?
      @depth.zero? && @mode == :normal && @raw_tag.nil?
    end
  end

  # Inserts a marker into top-level rendered elements without flattening client mount parts.
  class KeyMarker
    def initialize(marker)
      @marker = marker
      @scanner = KeyScanner.new(marker)
    end

    def mark(parts)
      parts.map { |part| mark_part(part) }
    end

    private

    def mark_part(part)
      if mark_mount?(part)
        mark_mount(part)
      elsif part.is_a?(String)
        @scanner.scan(part)
      else
        part
      end
    end

    def mark_mount?(part)
      part.is_a?(ClientMount) && @scanner.top_level?
    end

    def mark_mount(part)
      part.parts = KeyMarker.new(@marker).mark(part.parts)
      part
    end
  end

  private_constant :KeyNormalScan, :KeyTagScan, :KeyScanner, :KeyMarker
end
