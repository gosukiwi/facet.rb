# frozen_string_literal: true

# Tracks the active render invocation scope and derives opaque scoped IDs.
module HTML
  # Runtime state for nested render scopes and their stable opaque path tokens.
  module Scope # rubocop:disable Metrics/ModuleLength
    # One active render scope path and its per-frame occurrence counters.
    class Frame
      attr_reader :path, :counters, :keyed_counters, :duplicate_counters
      attr_accessor :path_placeholder

      def initialize(path)
        @path = path
        @counters = {}
        @keyed_counters = {}
        @duplicate_counters = {}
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
    SCOPED_PREFIX = '__facet_scoped_'
    ID_PLACEHOLDER_PATTERN = /__facet_scoped_id_v2_([a-z0-9.]*)__([0-9a-f]*)__([0-9a-f]{8})__/
    PATH_PLACEHOLDER_PATTERN = /\A__facet_scoped_path_v2_([a-z0-9.]*)__([0-9a-f]{8})__\z/
    PATH_PLACEHOLDER_SCAN = /__facet_scoped_path_v2_([a-z0-9.]*)__([0-9a-f]{8})__/
    private_constant :Frame, :LocalStorage, :HASH_LANES, :SCOPED_PREFIX, :ID_PLACEHOLDER_PATTERN,
                     :PATH_PLACEHOLDER_PATTERN, :PATH_PLACEHOLDER_SCAN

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
      path = (parent.path + [invocation_segment]).freeze
      self.current = Frame.new(path)
      begin
        [yield, path]
      ensure
        restore_scope(previous)
      end
    end

    def self.with_segment(segment)
      previous = current
      parent = previous || Frame.new([].freeze)
      path = (parent.path + [segment]).freeze
      self.current = Frame.new(path)
      begin
        [yield, path]
      ensure
        restore_scope(previous)
      end
    end

    def self.spawn_segment(parent, call_site, normalized_key)
      if normalized_key.nil?
        occurrence = parent.counters.fetch(call_site, 0)
        parent.counters[call_site] = occurrence + 1
        unkeyed_segment(call_site, occurrence)
      else
        occurrence = keyed_occurrence(parent, call_site, normalized_key)
        keyed_segment_token(call_site, normalized_key, occurrence)
      end
    end
    private_class_method :spawn_segment

    def self.keyed_segment(call_site, normalized_key)
      parent = current || Frame.new([].freeze)
      keyed_segment_token(call_site, normalized_key, keyed_occurrence(parent, call_site, normalized_key))
    end

    def self.keyed_occurrence(parent, call_site, normalized_key)
      position = [call_site, normalized_key]
      occurrence = parent.keyed_counters.fetch(position, 0)
      parent.keyed_counters[position] = occurrence + 1
      occurrence
    end
    private_class_method :keyed_occurrence

    def self.duplicate_scope_path(original_path, key, ordinal)
      frame = current || Frame.new([].freeze)
      parent_path = original_path[0...-1]
      replacement = duplicate_token(frame, key, ordinal, parent_path)
      (parent_path + [replacement]).freeze
    end

    def self.duplicate_token(frame, key, ordinal, parent_path)
      position = [key, ordinal]
      occurrence = frame.duplicate_counters.fetch(position, 0)
      frame.duplicate_counters[position] = occurrence + 1
      basis = "duplicate:#{key}:#{ordinal}:#{occurrence}"
      basis = "#{basis}:parent:#{frame.path.join('.')}" unless frame.path == parent_path
      segment(:u, nil, basis)
    end
    private_class_method :duplicate_token

    def self.current_path
      frame = current
      return unless frame

      frame.path_placeholder ||= path_placeholder(frame.path)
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
      tokens = decode_path_placeholder(PATH_PLACEHOLDER_PATTERN.match(string))
      return tokens.freeze if tokens

      string.split('_').reject(&:empty?).freeze
    end
    private_class_method :path_tokens

    def self.decode_path_placeholder(match)
      return unless match
      return unless match[2] == placeholder_signature('path', match[1], '')

      decode_path(match[1])
    end
    private_class_method :decode_path_placeholder

    def self.uid(name)
      string = uid_name(name)
      frame = current
      raise 'uid requires an active render scope' unless frame

      id_placeholder(frame.path, string)
    end

    def self.uid_name(name)
      return name if name.is_a?(String)
      return name.to_s if name.is_a?(Symbol)

      raise ArgumentError, "uid expects a String or Symbol, got #{name.class}"
    end
    private_class_method :uid_name

    def self.id_placeholder(path, name)
      id_placeholder_hex(path, hex_encode(name))
    end

    def self.id_placeholder_hex(path, name_hex)
      encoded = path.join('.')
      signature = placeholder_signature('id', encoded, name_hex)
      "#{SCOPED_PREFIX}id_v2_#{encoded}__#{name_hex}__#{signature}__"
    end

    def self.path_placeholder(path)
      encoded = path.join('.')
      signature = placeholder_signature('path', encoded, '')
      "#{SCOPED_PREFIX}path_v2_#{encoded}__#{signature}__"
    end

    def self.placeholder_signature(kind, encoded, name_hex)
      segment(:sig, "#{kind}:#{encoded}", name_hex)[0, 8]
    end
    private_class_method :placeholder_signature

    def self.decode_path(encoded)
      encoded.empty? ? [] : encoded.split('.')
    end
    private_class_method :decode_path

    def self.resolve_ids(text)
      return text unless text.is_a?(String)
      return text unless text.include?(SCOPED_PREFIX)

      text = text.gsub(ID_PLACEHOLDER_PATTERN) do |placeholder|
        resolve_id_placeholder(Regexp.last_match, placeholder)
      end
      text.gsub(PATH_PLACEHOLDER_SCAN) do |placeholder|
        resolve_path_placeholder(Regexp.last_match, placeholder)
      end
    end

    def self.resolve_id_placeholder(match, placeholder)
      encoded = match[1]
      name_hex = match[2]
      return placeholder unless match[3] == placeholder_signature('id', encoded, name_hex)

      resolved_id(decode_path(encoded), name_hex)
    end
    private_class_method :resolve_id_placeholder

    def self.resolve_path_placeholder(match, placeholder)
      encoded = match[1]
      return placeholder unless match[2] == placeholder_signature('path', encoded, '')

      path_string(decode_path(encoded))
    end
    private_class_method :resolve_path_placeholder

    def self.remap_parts(parts, from_path, to_path)
      parts.map do |part|
        case part
        when ClientMount
          remap_mount(part, from_path, to_path)
        when String
          remap_path(part, from_path, to_path)
        else
          part
        end
      end
    end

    def self.remap_mount(mount, from_path, to_path)
      props = remap_path(mount.props, from_path, to_path)
      scope = remap_path(mount.scope, from_path, to_path)
      children = remap_mount_children(mount.children, from_path, to_path)
      parts = remap_parts(mount.parts, from_path, to_path)
      ClientMount.new(props, children, scope, parts: parts)
    end
    private_class_method :remap_mount

    def self.remap_mount_children(children, from_path, to_path)
      return children unless children.is_a?(Fragment)

      Fragment.new(remap_parts(children.parts, from_path, to_path),
                   children.script_location, children.metadata)
    end
    private_class_method :remap_mount_children

    def self.remap_path(text, from_path, to_path)
      return text unless text.is_a?(String)
      return text unless text.include?(SCOPED_PREFIX)

      text = text.gsub(ID_PLACEHOLDER_PATTERN) do |original|
        remap_id_placeholder(Regexp.last_match, original, from_path, to_path)
      end
      text.gsub(PATH_PLACEHOLDER_SCAN) do |original|
        remap_path_placeholder(Regexp.last_match, original, from_path, to_path)
      end
    end

    def self.remap_id_placeholder(match, original, from_path, to_path)
      encoded = match[1]
      name_hex = match[2]
      return original unless match[3] == placeholder_signature('id', encoded, name_hex)

      replacement = remap_placeholder_path(decode_path(encoded), from_path, to_path)
      replacement ? id_placeholder_hex(replacement, name_hex) : original
    end
    private_class_method :remap_id_placeholder

    def self.remap_path_placeholder(match, original, from_path, to_path)
      encoded = match[1]
      return original unless match[2] == placeholder_signature('path', encoded, '')

      replacement = remap_placeholder_path(decode_path(encoded), from_path, to_path)
      replacement ? path_placeholder(replacement) : original
    end
    private_class_method :remap_path_placeholder

    def self.remap_placeholder_path(path, from_path, to_path)
      return unless path[0, from_path.length] == from_path

      to_path + path[from_path.length..]
    end
    private_class_method :remap_placeholder_path

    def self.resolved_id(path, name_hex)
      "rbx#{path_string(path)}__#{name_hex}"
    end
    private_class_method :resolved_id

    def self.path_string(path)
      path.map { |entry| "_#{entry}" }.join
    end
    private_class_method :path_string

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
    value, scope_path = Scope.with_invocation(call_site, normalized_key) do
      prepared = block.call(:prepare, nil) if phased
      phased ? block.call(:render, prepared) : block.call
    end
    Keyed.new(value, normalized_key, :component, development ? true : false,
              call_site: call_site, scope_path: scope_path)
  end
  private_class_method :invoke_keyed_component

  def self.scoped_html_element(_tag_name, normalized_key, call_site, development, script_location, &parts)
    return fragment(parts.call, script_location, development: development) if normalized_key.nil?

    own_segment = Scope.keyed_segment(call_site, normalized_key)
    value, scope_path = Scope.with_segment(own_segment) do
      fragment(parts.call, script_location, development: development)
    end
    Keyed.new(value, normalized_key, :element, development ? true : false,
              call_site: call_site, scope_path: scope_path)
  end
end

# Exposes the private uid helper to views, components, and helpers during rendering.
module Kernel
  private

  def uid(name)
    ::HTML.uid(name)
  end
end
