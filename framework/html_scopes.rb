# frozen_string_literal: true

# Tracks the active render invocation scope and derives opaque scoped IDs.
module HTML
  # Storage frames and pure-Ruby token derivation for render scopes.
  module ScopeSupport
    # One active render scope path and its per-frame occurrence counters.
    class Frame
      attr_reader :path, :counters, :keyed_counters, :component_root

      def initialize(path, component_root: nil, counters: nil, keyed_counters: nil)
        @path = path
        @component_root = component_root
        @counters = counters || {}
        @keyed_counters = keyed_counters || {}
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

    def self.path_string(path)
      path.map { |entry| "_#{entry}" }.join
    end

    def self.hex_encode(string)
      encoded = +''
      string.each_byte { |byte| encoded << byte.to_s(16).rjust(2, '0') }
      encoded
    end

    def self.uid_name(name)
      return name if name.is_a?(String)
      return name.to_s if name.is_a?(Symbol)

      raise ArgumentError, "uid expects a String or Symbol, got #{name.class}"
    end

    def self.path_tokens(path)
      path.to_s.split('_').reject(&:empty?).freeze
    end

    def self.method_frame(call_site)
      path = [segment(:method, call_site, nil)].freeze
      Frame.new(path, component_root: path_string(path))
    end

    def self.root_frame(previous, call_site)
      return method_frame(call_site) if previous.nil?

      root = previous.path && path_string(previous.path)
      Frame.new(previous.path,
                component_root: root,
                counters: previous.counters,
                keyed_counters: previous.keyed_counters)
    end
  end
  private_constant :ScopeSupport

  # Runtime state for nested render scopes and their stable opaque path tokens.
  module Scope
    Frame = ScopeSupport::Frame
    LocalStorage = ScopeSupport::LocalStorage
    private_constant :Frame, :LocalStorage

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

    # Owns the render and mail scope lifecycle for one generated method invocation.
    class MethodState
      def initialize(call_site, mail: false)
        @call_site = call_site
        @mail = mail
        @entered = false
        @previous_frame = nil
        @previous_mail = nil
      end

      def enter
        return self if @entered

        @previous_frame = Scope.push_method_scope(@call_site)
        if @mail
          @previous_mail = Scope.mail_scope_current
          Scope.mail_scope_store(true)
        end
        @entered = true
        self
      end

      def leave
        return unless @entered

        Scope.mail_scope_store(@previous_mail) if @mail
        Scope.restore_scope(@previous_frame)
        @entered = false
        nil
      end

      def evaluate_default
        enter unless @entered
        completed = false
        value = yield
        completed = true
        value
      ensure
        leave unless completed
      end
    end

    def self.mail_scope_current
      false
    end

    def self.mail_scope_store(_value); end

    def self.push_method_scope(call_site)
      previous = current
      self.current = ScopeSupport.method_frame(call_site) if previous.nil?
      previous
    end

    def self.restore_scope(previous)
      self.current = previous
    end

    def self.with_root_scope(call_site)
      previous = current
      self.current = ScopeSupport.root_frame(previous, call_site)
      begin
        yield
      ensure
        restore_scope(previous)
      end
    end

    def self.with_invocation(call_site, normalized_key, &block)
      previous = current
      parent = previous || Frame.new([].freeze)
      segment = spawn_segment(parent, call_site, normalized_key)
      with_segment(segment, &block)
    end

    def self.with_segment(segment)
      previous = current
      parent = previous || Frame.new([].freeze)
      self.current = Frame.new(((parent.path || []) + [segment]).freeze,
                               component_root: parent.component_root)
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
        ScopeSupport.unkeyed_segment(call_site, occurrence)
      else
        ScopeSupport.keyed_segment_token(call_site, normalized_key,
                                         keyed_occurrence(parent, call_site, normalized_key))
      end
    end
    private_class_method :spawn_segment

    def self.keyed_occurrence(parent, call_site, normalized_key)
      position = [call_site, normalized_key]
      occurrence = parent.keyed_counters.fetch(position, 0)
      parent.keyed_counters[position] = occurrence + 1
      occurrence
    end
    private_class_method :keyed_occurrence

    def self.current_path
      frame = current
      return unless frame&.path

      ScopeSupport.path_string(frame.path)
    end

    def self.component_root_path
      current&.component_root
    end

    def self.with_scope_path(path)
      previous = current
      tokens = path.nil? ? nil : ScopeSupport.path_tokens(path)
      root = tokens.nil? ? nil : ScopeSupport.path_string(tokens)
      self.current = Frame.new(tokens, component_root: root)
      begin
        yield
      ensure
        restore_scope(previous)
      end
    end

    def self.uid(name)
      string = ScopeSupport.uid_name(name)
      frame = current
      raise 'uid requires an active render scope' unless frame&.path

      "rbx#{ScopeSupport.path_string(frame.path)}__#{ScopeSupport.hex_encode(string)}"
    end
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

  def self.component_invocation(call_site, key, tag_name, development: false, &block)
    normalized = normalize_rbx_key(tag_name, key)
    raise ArgumentError, 'component_invocation requires a block' unless block
    return Scope.with_invocation(call_site, nil, &block) if normalized.nil?

    value = Scope.with_invocation(call_site, normalized, &block)
    Keyed.new(value, normalized, :component, development ? true : false)
  end

  def self.scoped_html_element(tag_name, key, call_site, development, diagnostic, &parts)
    normalized = normalize_rbx_key(tag_name, key)
    raise ArgumentError, 'scoped_html_element requires a block' unless parts
    return fragment(parts.call, diagnostic, development: development) if normalized.nil?

    value = Scope.with_invocation(call_site, normalized) do
      fragment(parts.call, diagnostic, development: development)
    end
    Keyed.new(value, normalized, :element, development ? true : false)
  end
end

# Exposes the private uid helper to views, components, and helpers during rendering.
module Kernel
  private

  def uid(name)
    ::HTML.uid(name)
  end
end
