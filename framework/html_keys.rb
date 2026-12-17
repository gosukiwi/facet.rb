# frozen_string_literal: true

# Adds RBX key normalization, sibling duplicate detection, and internal DOM marker helpers to HTML fragments.
module HTML
  KEY_ATTRIBUTE = 'data-ruby-key'
  WARNING_PREFIX = 'Facet warning: '
  VOID_ELEMENTS = %w[area base br col embed hr img input link meta param source track wbr].freeze
  RAW_TEXT_ELEMENTS = %w[script style].freeze

  # Carries a keyed sibling's rendered value until its parent resolves duplicate keys and markers.
  class Keyed < Fragment
    attr_accessor :value, :scope_path
    attr_reader :key, :kind, :development, :call_site

    def initialize(value, key, kind, development, call_site: nil, scope_path: nil) # rubocop:disable Metrics/ParameterLists
      super('')
      @value = value
      @key = key
      @kind = kind
      @development = development
      @call_site = call_site
      @scope_path = scope_path
    end

    def markup
      KeyedSupport.markup(self)
    end

    def parts
      KeyedSupport.resolve_siblings([self], @development)
    end

    def script_location
      KeyedSupport.keyed_script_location(@value)
    end

    def metadata
      KeyedSupport.keyed_metadata(@value)
    end

    def check_mail!
      KeyedSupport.check_keyed_mail(@value)
    end
  end

  # Resolves keyed direct siblings for each parent render.
  module KeyedSupport # rubocop:disable Metrics/ModuleLength
    def self.resolve_siblings(entries, development)
      duplicates = KeyedSupport.duplicate_keys(entries)
      KeyedSupport.warn_duplicate_keys(duplicates) if development && !duplicates.empty?
      ordinals = {}
      entries.each_with_object([]) do |entry, output|
        KeyedSupport.append_entry(output, entry, duplicates, ordinals, development)
      end
    end

    def self.append_entry(output, entry, duplicates, ordinals, development)
      return output << entry unless entry.is_a?(Keyed)

      duplicate = duplicates.include?(entry.key)
      ordinal = KeyedSupport.next_duplicate_ordinal(ordinals, entry) if duplicate
      KeyedSupport.append_keyed_entry(output, entry, duplicate, development, ordinal)
    end

    def self.duplicate_keys(entries)
      counts = Hash.new(0)
      entries.each { |entry| counts[entry.key] += 1 if entry.is_a?(Keyed) }
      counts.filter_map { |key, count| key if count > 1 }
    end

    def self.next_duplicate_ordinal(ordinals, entry)
      ordinal = ordinals.fetch(entry.key, 0)
      ordinals[entry.key] = ordinal + 1
      ordinal
    end

    def self.append_keyed_entry(output, entry, duplicate, development, ordinal = nil)
      replacement_path = KeyedSupport.duplicate_replacement(entry, ordinal) if duplicate
      parts = KeyedSupport.materialize(entry.value, development || entry.development)
      parts = Scope.remap_parts(parts, entry.scope_path, replacement_path) if replacement_path
      parts = KeyedSupport.mark_keyed(entry, parts) unless duplicate
      output.concat(parts)
    end

    def self.duplicate_replacement(entry, ordinal)
      entry.scope_path && Scope.duplicate_scope_path(entry.scope_path, entry.key, ordinal)
    end

    def self.mark_keyed(entry, parts)
      marker = HTML.attribute(KEY_ATTRIBUTE, entry.key)
      position = entry.kind == :element ? :before_close : :after_name
      KeyMarker.new(marker, position).mark(parts)
    end

    def self.materialize(value, development)
      case value
      when nil then []
      when Keyed then KeyedSupport.resolve_siblings([value], development)
      when Fragment then KeyedSupport.fragment_parts(value)
      when Array then KeyedSupport.materialize_array(value, development)
      else [HTML.escape(value.to_s)]
      end
    end

    def self.materialize_array(value, development)
      entries = []
      KeyedSupport.collect_entries(value, entries)
      KeyedSupport.resolve_siblings(entries, development)
    end

    def self.fragment_parts(value)
      value.check_mail!
      value.parts
    end

    def self.collect_entries(value, entries)
      case value
      when nil then nil
      when Keyed then entries << value
      when Fragment then entries.concat(KeyedSupport.fragment_parts(value))
      when Array then value.each { |item| KeyedSupport.collect_entries(item, entries) }
      else entries << HTML.escape(value.to_s)
      end
    end

    def self.warn_duplicate_keys(keys)
      labels = keys.map(&:inspect).join(', ')
      Kernel.warn("#{WARNING_PREFIX}duplicate sibling keys: #{labels}")
    end

    def self.markup(keyed)
      Fragment.new(KeyedSupport.resolve_siblings([keyed], keyed.development)).markup
    end

    def self.keyed_script_location(value)
      case value
      when Keyed then KeyedSupport.keyed_script_location(value.value)
      when Fragment then value.script_location
      when Array then KeyedSupport.array_script_location(value)
      end
    end

    def self.array_script_location(value)
      value.each do |item|
        location = KeyedSupport.keyed_script_location(item)
        return location if location
      end
      nil
    end

    def self.keyed_metadata(value)
      case value
      when Keyed then KeyedSupport.keyed_metadata(value.value)
      when Fragment then value.metadata
      when Array then KeyedSupport.array_metadata(value)
      end
    end

    def self.array_metadata(value)
      metadata = nil
      value.each { |item| metadata = HTML.merge_metadata(metadata, KeyedSupport.keyed_metadata(item)) }
      metadata
    end

    def self.check_keyed_mail(value)
      case value
      when Keyed then KeyedSupport.check_keyed_mail(value.value)
      when Fragment then value.check_mail!
      when Array then value.each { |item| KeyedSupport.check_keyed_mail(item) }
      end
    end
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

    def scan_until(string, index, output, terminator, next_mode)
      relative = string[index..].index(terminator)
      return append_rest(string[index..], output, string.length) unless relative

      found = index + relative
      output << string[index...(found + terminator.length)]
      @mode = next_mode
      found + terminator.length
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
      @insert_marker = false
      @held_slash = false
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
      output << @marker if @depth.zero? && @position == :after_name
      @insert_marker = @depth.zero? && @position == :before_close
      @held_slash = false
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

    def scan_tag(string, index, output)
      char = string[index]
      return scan_quoted_char(char, output, index) if @quote
      return scan_self_closing_tag(char, output, index) if @held_slash && char == '>'

      flush_held_slash(output) if @held_slash
      return hold_slash(index) if hold_slash?(char)

      append_tag_char(char, output)
      index + 1
    end

    def scan_quoted_char(char, output, index)
      output << char
      @quote = nil if char == @quote
      index + 1
    end

    def scan_self_closing_tag(char, output, index)
      @held_slash = false
      output << @marker if @insert_marker
      output << '/' << char
      @pending_slash = true
      finish_tag
      index + 1
    end

    def flush_held_slash(output)
      @held_slash = false
      output << '/'
      @pending_slash = true
    end

    def hold_slash(index)
      @held_slash = true
      index + 1
    end

    def hold_slash?(char)
      char == '/' && @insert_marker && @tag_kind == :opening
    end

    def append_tag_char(char, output)
      output << @marker if char == '>' && @insert_marker && @tag_kind == :opening
      output << char
      track_tag_char(char)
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
      @insert_marker = false
      @held_slash = false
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

    def initialize(marker, position = :after_name)
      @marker = marker
      @position = position
      @depth = 0
      @mode = :normal
      @tag_kind = @tag_name = @raw_tag = nil
      @quote = nil
      @pending_slash = @insert_marker = @held_slash = false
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
    def initialize(marker, position = :after_name)
      @marker = marker
      @position = position
      @scanner = KeyScanner.new(marker, position)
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
      part.parts = KeyMarker.new(@marker, @position).mark(part.parts)
      part
    end
  end

  private_constant :KeyNormalScan, :KeyTagScan, :KeyScanner, :KeyMarker, :KeyedSupport
end
