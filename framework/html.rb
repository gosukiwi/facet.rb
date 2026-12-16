# frozen_string_literal: true

# Escapes and assembles HTML produced by RBX views.
module HTML
  BOOLEAN_ATTRIBUTES = %w[
    allowfullscreen async autofocus autoplay checked controls default defer disabled
    formnovalidate inert ismap itemscope loop multiple muted nomodule novalidate
    open playsinline readonly required reversed selected
  ].freeze

  # Rendered markup with optional metadata and script provenance.
  class Fragment
    attr_reader :parts, :script_location, :metadata

    def initialize(markup, script_location = nil, metadata = nil)
      @parts = markup.is_a?(Array) ? markup : [markup]
      @script_location = script_location
      @metadata = metadata
      check_mail!
    end

    def markup
      check_mail!
      @parts.map { |part| part.is_a?(ClientMount) ? part.markup : part }.join
    end

    def check_mail!; end
  end

  def self.mail_child(value)
    value
  end

  def self.unpack_client_children(packed)
    fragment, value = packed
    fragment ? Fragment.new(value) : value
  end

  # Capture rendered children and their data in evaluation order.
  class Child
    attr_reader :parts, :script_location, :metadata

    def initialize(value)
      @parts = []
      @script_location = nil
      @metadata = nil
      append(value)
    end

    private

    def append(value)
      case value
      when Fragment
        append_fragment(value)
      when Array
        value.each { |item| append(item) }
      when nil
        nil
      else
        @parts << HTML.escape(value.to_s)
      end
    end

    def append_fragment(value)
      value.check_mail!
      @parts.concat(value.parts)
      @script_location ||= value.script_location
      @metadata = HTML.merge_metadata(@metadata, value.metadata)
    end
  end

  # Accumulates explicit attributes and spreads in source order, merging names ASCII case-insensitively.
  class Attributes
    NAME = /\A[A-Za-z_][A-Za-z0-9_:-]*\z/
    RESERVED = %w[key ref js_adapter options].freeze

    def initialize(tag)
      @tag = tag
      @entries = {}
    end

    def set(name, value)
      @entries[ascii_downcase(name)] = [name, value]
      self
    end

    def spread(value)
      case value
      when nil
        self
      when Hash
        spread_hash(value)
      else
        raise "HTML attribute spread on <#{@tag}> expected a Hash or nil, got #{value.inspect}"
      end
    end

    def to_s
      output = +''
      @entries.each_value { |name, value| output << HTML.attribute(name, value) }
      output
    end

    private

    def spread_hash(entries)
      entries.each { |key, entry_value| set(spread_name(key), entry_value) }
      self
    end

    def spread_name(key)
      unless key.is_a?(String) || key.is_a?(Symbol)
        raise "HTML attribute spread on <#{@tag}> has invalid key #{key.inspect}"
      end

      name = key.to_s
      raise "HTML attribute spread on <#{@tag}> has invalid attribute name #{name.inspect}" unless name.match?(NAME)

      normalized = ascii_downcase(name)
      if normalized.start_with?('on') || RESERVED.include?(normalized) || normalized.start_with?('data-ruby-')
        raise "HTML attribute spread on <#{@tag}> has reserved attribute name #{name.inspect}"
      end

      name
    end

    def ascii_downcase(name)
      name.tr('A-Z', 'a-z')
    end
  end

  # Accumulates component props from explicit props and attribute spreads in source order.
  class ComponentProps
    NAME = /\A[a-z_][A-Za-z0-9_]*\z/
    RESERVED = %w[key].freeze

    def initialize(tag, paired: false)
      @tag = tag
      @paired = paired
      @entries = {}
    end

    def set(name, value)
      @entries[name.to_sym] = value
      self
    end

    def spread(value)
      case value
      when nil
        self
      when Hash
        spread_hash(value)
      else
        raise "component <#{@tag}> attribute spread expected a Hash or nil, got #{value.inspect}"
      end
    end

    def to_h
      @entries
    end

    private

    def spread_hash(entries)
      entries.each { |key, entry_value| set(spread_name(key), entry_value) }
      self
    end

    def spread_name(key)
      unless key.is_a?(String) || key.is_a?(Symbol)
        raise "component <#{@tag}> attribute spread has invalid key #{key.inspect}"
      end

      name = key.to_s
      validate_spread_name!(name)
      name
    end

    def validate_spread_name!(name)
      raise "component <#{@tag}> attribute spread has invalid prop name #{name.inspect}" unless name.match?(NAME)
      raise "component <#{@tag}> attribute spread has reserved prop name #{name.inspect}" if RESERVED.include?(name)
      return unless @paired && name == 'children'

      raise "paired component <#{@tag}> cannot receive children from an attribute spread"
    end
  end

  def self.fragment(parts, script_location = nil)
    metadata = nil
    markup = parts.each_with_object([]) do |part, output|
      next output << part unless part.is_a?(Child)

      output.concat(part.parts)
      script_location ||= part.script_location
      metadata = merge_metadata(metadata, part.metadata)
    end
    Fragment.new(markup, script_location, metadata)
  end

  def self.merge_metadata(current, incoming)
    return current unless incoming

    current ? current.merge(incoming) : incoming
  end

  def self.escape(text)
    text.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;')
        .gsub('"', '&quot;').gsub("'", '&#39;')
  end

  def self.attribute(name, value)
    if BOOLEAN_ATTRIBUTES.include?(name.downcase)
      return '' if value.nil? || value == false
      return " #{name}" if value == true
    end

    " #{name}=\"#{escape(value.to_s)}\""
  end

  def self.facet_runtime(diagnostic)
    markup = if defined?(Facet::BROWSER_RUNTIME_ENABLED) && Facet::BROWSER_RUNTIME_ENABLED
               "<script type=\"module\"#{attribute('src', Facet.asset_path('facet.js'))}></script>"
             else
               ''
             end
    Fragment.new(markup, diagnostic)
  end

  def self.link_open(props)
    path = Facet.path(props['to'], params: props.fetch('params', {}), query: props.fetch('query', {}))
    result = "<a#{attribute('href', path)}"
    props.each do |key, value|
      result += value unless %w[to params query].include?(key)
    end
    "#{result}>"
  end

  def self.child(value)
    case value
    when Fragment
      value.markup
    when Array
      value.map { |item| child(item) }.join
    when nil
      ''
    else
      escape(value.to_s)
    end
  end
end

require_relative 'html_client_tree'
