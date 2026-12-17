# frozen_string_literal: true

# Escapes and assembles HTML produced by RBX views.
module HTML
  BOOLEAN_ATTRIBUTES = %w[
    allowfullscreen async autofocus autoplay checked controls default defer disabled
    formnovalidate inert ismap itemscope loop multiple muted nomodule novalidate
    open playsinline readonly required reversed selected
  ].freeze
  SCOPED_REFERENCE_ATTRIBUTES = %w[
    id for form list headers popovertarget commandfor
    aria-labelledby aria-describedby aria-controls aria-owns
    aria-flowto aria-details aria-errormessage aria-activedescendant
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
      Scope.resolve_ids(@parts.map { |part| part.is_a?(ClientMount) ? part.markup : part }.join)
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
    attr_reader :entries, :script_location, :metadata

    def initialize(value)
      @entries = []
      @script_location = nil
      @metadata = nil
      append(value)
    end

    private

    def append(value)
      case value
      when Keyed then append_keyed(value)
      when Fragment then append_fragment(value)
      when Array then value.each { |item| append(item) }
      when nil then nil
      else @entries << HTML.escape(value.to_s)
      end
    end

    def append_keyed(value)
      @entries << value
      capture_keyed(value.value)
    end

    def append_fragment(value)
      value.check_mail!
      @entries.concat(value.parts)
      @script_location ||= value.script_location
      @metadata = HTML.merge_metadata(@metadata, value.metadata)
    end

    def capture_keyed(value)
      case value
      when Keyed then capture_keyed(value.value)
      when Fragment then capture_fragment(value)
      when Array then value.each { |item| capture_keyed(item) }
      end
    end

    def capture_fragment(value)
      value.check_mail!
      @script_location ||= value.script_location
      @metadata = HTML.merge_metadata(@metadata, value.metadata)
    end
  end

  # Collects direct fragment entries while preserving keyed sibling boundaries and metadata.
  class FragmentBuilder
    attr_reader :entries, :script_location, :metadata

    def initialize(parts)
      @entries = []
      @script_location = nil
      @metadata = nil
      parts.each { |part| append(part) }
    end

    private

    def append(part)
      if part.is_a?(Child)
        append_child(part)
      elsif part.is_a?(Keyed)
        append_keyed(part)
      else
        @entries << part
      end
    end

    def append_child(part)
      @entries.concat(part.entries)
      @script_location ||= part.script_location
      @metadata = HTML.merge_metadata(@metadata, part.metadata)
    end

    def append_keyed(part)
      @entries << part
      @script_location ||= KeyedSupport.keyed_script_location(part.value)
      @metadata = HTML.merge_metadata(@metadata, KeyedSupport.keyed_metadata(part.value))
    end
  end

  def self.fragment(parts, script_location = nil, development: false)
    builder = FragmentBuilder.new(parts)
    parts = KeyedSupport.resolve_siblings(builder.entries, development)
    Fragment.new(parts, script_location || builder.script_location, builder.metadata)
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
    value = ::HTML.uid(value) if value.is_a?(Symbol) && SCOPED_REFERENCE_ATTRIBUTES.include?(name.downcase)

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
    result = case value
             when Keyed then KeyedSupport.markup(value)
             when Fragment then value.markup
             when Array then value.map { |item| child(item) }.join
             when nil then ''
             else escape(value.to_s)
             end
    Scope.resolve_ids(result)
  end
end

require_relative 'html_client_tree'
require_relative 'html_keys'
require_relative 'html_scopes'
