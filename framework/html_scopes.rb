# frozen_string_literal: true

# Tracks the active render invocation scope and derives opaque scoped IDs.
module HTML
  # Runtime state for nested render scopes and their stable opaque path tokens.
  module Scope # rubocop:disable Metrics/ModuleLength
    # A mutable path segment whose token can change before final markup resolution.
    class Segment
      attr_accessor :token

      def initialize(token)
        @token = token
      end
    end

    # One active render scope path and its per-frame occurrence counters.
    class Frame
      attr_reader :path, :counters, :keyed_counters, :duplicate_counters, :ids
      attr_accessor :path_placeholder

      def initialize(path)
        @path = path
        @counters = {}
        @keyed_counters = {}
        @duplicate_counters = {}
        @ids = {}
        @path_placeholder = nil
      end
    end

    # Browser-safe in-memory scope frame storage.
    class LocalStorage
      def initialize
        @frame = nil
      end

      def current
        @frame
      end

      def store(frame)
        @frame = frame
      end
    end

    HASH_LANES = [
      [0x1f3d, 32_749],
      [0x9e37, 32_719],
      [0x4a5b, 32_693],
      [0xc2d1, 32_687]
    ].freeze
    PLACEHOLDER_PATTERN = /__facet_scoped_(id|path)_(\d+)__/
    private_constant :Frame, :LocalStorage, :HASH_LANES, :PLACEHOLDER_PATTERN

    @id_entries = []
    @path_entries = []

    def self.storage
      @storage ||= LocalStorage.new
    end

    def self.storage=(storage)
      @storage = storage
    end

    def self.current
      storage.current
    end

    def self.current=(frame)
      storage.store(frame)
    end

    def self.segment(kind, call_site, value)
      data = "#{kind}\0#{call_site}\0#{value}"
      hashes = []
      HASH_LANES.each do |seed, prime|
        hash = seed
        data.each_byte do |byte|
          hash = ((hash ^ byte) * prime) & 0xffff
        end
        hashes << hash.to_s(16).rjust(4, '0')
      end
      hashes.join
    end

    def self.unkeyed_segment(call_site, occurrence)
      "u#{segment(:u, call_site, nil)}v#{occurrence.to_s(36)}"
    end

    def self.keyed_segment_token(call_site, normalized_key, occurrence)
      "k#{segment(:k, call_site, normalized_key)}v#{occurrence.to_s(36)}"
    end

    def self.method_frame(call_site)
      Frame.new([segment(:method, call_site, nil)].freeze)
    end

    def self.push_method_scope(call_site)
      previous = current
      self.current = method_frame(call_site) if previous.nil?
      previous
    end

    def self.restore_scope(previous)
      self.current = previous
    end

    def self.with_root_scope(call_site)
      previous = current
      self.current = method_frame(call_site) if previous.nil?
      begin
        yield
      ensure
        restore_scope(previous)
      end
    end

    def self.with_invocation(call_site, normalized_key)
      previous = current
      parent = previous || Frame.new([].freeze)
      invocation_segment = spawn_segment(parent, call_site, normalized_key)
      self.current = Frame.new(parent.path + [invocation_segment])
      begin
        [yield, invocation_segment]
      ensure
        restore_scope(previous)
      end
    end

    def self.with_segment(segment)
      previous = current
      parent = previous || Frame.new([].freeze)
      self.current = Frame.new(parent.path + [segment])
      begin
        yield
      ensure
        restore_scope(previous)
      end
    end

    def self.spawn_segment(parent, call_site, normalized_key)
      if normalized_key.nil?
        occurrence = parent.counters.fetch(call_site, 0)
        parent.counters[call_site] = occurrence + 1
        Segment.new(unkeyed_segment(call_site, occurrence))
      else
        occurrence = keyed_occurrence(parent, call_site, normalized_key)
        Segment.new(keyed_segment_token(call_site, normalized_key, occurrence))
      end
    end
    private_class_method :spawn_segment

    def self.keyed_segment(call_site, normalized_key)
      parent = current || Frame.new([].freeze)
      Segment.new(keyed_segment_token(call_site, normalized_key, keyed_occurrence(parent, call_site, normalized_key)))
    end

    def self.keyed_occurrence(parent, call_site, normalized_key)
      position = [call_site, normalized_key]
      occurrence = parent.keyed_counters.fetch(position, 0)
      parent.keyed_counters[position] = occurrence + 1
      occurrence
    end
    private_class_method :keyed_occurrence

    def self.duplicate_token(key, ordinal)
      parent = current || Frame.new([].freeze)
      position = [key, ordinal]
      occurrence = parent.duplicate_counters.fetch(position, 0)
      parent.duplicate_counters[position] = occurrence + 1
      segment(:u, nil, "duplicate:#{key}:#{ordinal}:#{occurrence}")
    end

    def self.replace_segment(segment, replacement_token)
      segment.token = replacement_token
      segment
    end

    def self.current_path
      frame = current
      return unless frame

      frame.path_placeholder ||= begin
        index = @path_entries.length
        placeholder = "__facet_scoped_path_#{index}__"
        @path_entries << frame.path
        placeholder
      end
    end

    def self.with_scope_path(path)
      previous = current
      self.current = Frame.new(path_tokens(path))
      begin
        yield
      ensure
        restore_scope(previous)
      end
    end

    def self.path_tokens(path)
      string = path.to_s
      match = /\A__facet_scoped_path_(\d+)__\z/.match(string)
      entries = @path_entries[match[1].to_i] if match
      return entries.map { |entry| token(entry) }.freeze if entries

      string.split('_').reject(&:empty?).freeze
    end
    private_class_method :path_tokens

    def self.uid(name)
      string = uid_name(name)
      frame = current
      raise 'uid requires an active render scope' unless frame

      frame.ids[string] ||= register_id_placeholder(frame, string)
    end

    def self.uid_name(name)
      return name if name.is_a?(String)
      return name.to_s if name.is_a?(Symbol)

      raise ArgumentError, "uid expects a String or Symbol, got #{name.class}"
    end
    private_class_method :uid_name

    def self.register_id_placeholder(frame, string)
      index = @id_entries.length
      placeholder = "__facet_scoped_id_#{index}__"
      @id_entries << [frame, string]
      placeholder
    end
    private_class_method :register_id_placeholder

    def self.resolve_ids(text)
      return text unless text.is_a?(String)
      return text unless text.include?('__facet_scoped_')

      text.gsub(PLACEHOLDER_PATTERN) do |placeholder|
        match = Regexp.last_match
        resolve_placeholder(match[1], match[2].to_i, placeholder)
      end
    end

    def self.resolve_placeholder(kind, index, placeholder)
      if kind == 'id'
        entry = @id_entries[index]
        entry ? resolved_id(entry[0], entry[1]) : placeholder
      else
        path = @path_entries[index]
        path ? path_string(path) : placeholder
      end
    end
    private_class_method :resolve_placeholder

    def self.resolved_id(frame, name)
      "rbx#{path_string(frame.path)}__#{hex_encode(name)}"
    end
    private_class_method :resolved_id

    def self.path_string(path)
      path.map { |entry| "_#{token(entry)}" }.join
    end
    private_class_method :path_string

    def self.token(entry)
      entry.is_a?(Segment) ? entry.token : entry
    end
    private_class_method :token

    def self.hex_encode(string)
      encoded = +''
      string.each_byte { |byte| encoded << byte.to_s(16).rjust(2, '0') }
      encoded
    end
    private_class_method :hex_encode
  end

  def self.uid(name)
    Scope.uid(name)
  end

  def self.with_scope_path(path, &block)
    Scope.with_scope_path(path, &block)
  end

  def self.with_root_scope(call_site, &block)
    Scope.with_root_scope(call_site, &block)
  end

  def self.component_invocation(call_site, key, tag_name, development: false, phased: false, &block)
    normalized = normalize_rbx_key(tag_name, key)
    raise ArgumentError, 'component_invocation requires a block' unless block
    return invoke_unkeyed_component(call_site, phased, &block) if normalized.nil?

    invoke_keyed_component(call_site, normalized, development, phased, &block)
  end

  def self.invoke_unkeyed_component(call_site, phased, &block)
    prepared = block.call(:prepare, nil) if phased
    value, = Scope.with_invocation(call_site, nil) do
      phased ? block.call(:render, prepared) : block.call
    end
    value
  end
  private_class_method :invoke_unkeyed_component

  def self.invoke_keyed_component(call_site, normalized_key, development, phased, &block)
    value, scope_segment = Scope.with_invocation(call_site, normalized_key) do
      prepared = block.call(:prepare, nil) if phased
      phased ? block.call(:render, prepared) : block.call
    end
    Keyed.new(value, normalized_key, :component, development ? true : false,
              call_site: call_site, scope_segment: scope_segment)
  end
  private_class_method :invoke_keyed_component

  def self.scoped_html_element(_tag_name, normalized_key, call_site, development, script_location, &parts)
    return fragment(parts.call, script_location, development: development) if normalized_key.nil?

    own_segment = Scope.keyed_segment(call_site, normalized_key)
    value = Scope.with_segment(own_segment) do
      fragment(parts.call, script_location, development: development)
    end
    Keyed.new(value, normalized_key, :element, development ? true : false,
              call_site: call_site, scope_segment: own_segment)
  end
end

# Exposes the private uid helper to views, components, and helpers during rendering.
module Kernel
  private

  def uid(name)
    ::HTML.uid(name)
  end
end
