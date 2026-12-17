# frozen_string_literal: true

# Tracks the active render invocation scope and derives opaque scoped IDs.
module HTML
  # Runtime state for nested render scopes and their stable opaque path tokens.
  module Scope # rubocop:disable Metrics/ModuleLength
    # One active render scope path and its per-call-site occurrence counters.
    class Frame
      attr_reader :path, :counters, :keyed_counters, :duplicate_counters

      def initialize(path, counters, keyed_counters = {}, duplicate_counters = {}, pending: false)
        @path = path
        @counters = counters
        @keyed_counters = keyed_counters
        @duplicate_counters = duplicate_counters
        @pending = pending
      end

      def pending_invocation?
        @pending
      end

      def consume_invocation
        @pending = false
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
    private_constant :Frame, :LocalStorage, :HASH_LANES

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

    def self.method_frame(call_site, pending: false)
      Frame.new([segment(:method, call_site, nil)].freeze, {}, pending: pending)
    end

    def self.push_method_scope(call_site)
      previous = current
      if previous.nil?
        self.current = method_frame(call_site)
      elsif previous.pending_invocation?
        previous.consume_invocation
      else
        scope_segment = invocation_segment(previous, call_site, nil)
        self.current = Frame.new((previous.path + [scope_segment]).freeze, {})
      end
      previous
    end

    def self.restore_scope(previous)
      self.current = previous
    end

    def self.pending_invocation?
      frame = current
      frame ? frame.pending_invocation? : false
    end

    def self.with_root_scope(call_site)
      previous = current
      self.current = method_frame(call_site, pending: true) unless previous
      begin
        yield
      ensure
        restore_scope(previous)
      end
    end

    def self.with_client_scope(call_site)
      previous = current
      enter_client_scope(previous, call_site)
      begin
        yield
      ensure
        restore_scope(previous)
      end
    end

    def self.enter_client_scope(previous, call_site)
      if previous.nil?
        self.current = method_frame(call_site, pending: true)
      elsif !previous.pending_invocation?
        scope_segment = invocation_segment(previous, call_site, nil)
        self.current = Frame.new((previous.path + [scope_segment]).freeze, {}, pending: true)
      end
    end
    private_class_method :enter_client_scope

    def self.with_invocation(call_site, normalized_key)
      previous, scope_segment = push_invocation(call_site, normalized_key)
      begin
        [yield, scope_segment]
      ensure
        restore_scope(previous)
      end
    end

    def self.with_helper_invocation(call_site, &block)
      previous = current
      parent = previous || Frame.new([].freeze, {})
      occurrence = parent.counters.fetch(call_site, 0)
      scope_segment = unkeyed_segment(call_site, occurrence)
      self.current = Frame.new((parent.path + [scope_segment]).freeze, {}, parent.keyed_counters, pending: true)
      value = with_restored_scope(previous, &block)
      [value, scope_segment, parent, occurrence]
    end

    def self.with_restored_scope(previous)
      yield
    ensure
      restore_scope(previous)
    end
    private_class_method :with_restored_scope

    def self.push_unkeyed_invocation(call_site)
      previous, = push_invocation(call_site, nil)
      previous
    end

    def self.push_invocation(call_site, normalized_key)
      previous = current
      parent = previous || Frame.new([].freeze, {})
      scope_segment = invocation_segment(parent, call_site, normalized_key)
      self.current = Frame.new((parent.path + [scope_segment]).freeze, {}, pending: true)
      [previous, scope_segment]
    end
    private_class_method :push_invocation

    def self.with_segment(own_segment)
      previous = current
      parent = previous || Frame.new([].freeze, {})
      self.current = Frame.new((parent.path + [own_segment]).freeze, {})
      begin
        yield
      ensure
        restore_scope(previous)
      end
    end

    def self.invocation_segment(parent, call_site, normalized_key)
      if normalized_key.nil?
        occurrence = parent.counters.fetch(call_site, 0)
        parent.counters[call_site] = occurrence + 1
        unkeyed_segment(call_site, occurrence)
      else
        occurrence = keyed_occurrence(parent, call_site, normalized_key)
        keyed_segment_token(call_site, normalized_key, occurrence)
      end
    end
    private_class_method :invocation_segment

    def self.keyed_segment(call_site, normalized_key)
      parent = current || Frame.new([].freeze, {})
      keyed_segment_token(call_site, normalized_key, keyed_occurrence(parent, call_site, normalized_key))
    end

    def self.duplicate_segment(key, ordinal)
      parent = current || Frame.new([].freeze, {})
      position = [key, ordinal]
      occurrence = parent.duplicate_counters.fetch(position, 0)
      parent.duplicate_counters[position] = occurrence + 1
      segment(:u, nil, "duplicate:#{key}:#{ordinal}:#{occurrence}")
    end

    def self.keyed_occurrence(parent, call_site, normalized_key)
      position = [call_site, normalized_key]
      occurrence = parent.keyed_counters.fetch(position, 0)
      parent.keyed_counters[position] = occurrence + 1
      occurrence
    end
    private_class_method :keyed_occurrence

    def self.helper_keyed_segment(parent, call_site, key)
      normalized = key.nil? ? '' : key.to_s
      occurrence = keyed_occurrence(parent, call_site, normalized)
      keyed_segment_token(call_site, normalized, occurrence)
    end

    def self.current_path
      frame = current
      return unless frame

      frame.path.map { |token| "_#{token}" }.join
    end

    def self.with_scope_path(path)
      previous = current
      self.current = Frame.new(tokens_to_path(path), {}, pending: true)
      begin
        yield
      ensure
        restore_scope(previous)
      end
    end

    def self.uid(name)
      string = case name
               when String then name
               when Symbol then name.to_s
               else raise ArgumentError, "uid expects a String or Symbol, got #{name.class}"
               end
      frame = current
      raise 'uid requires an active render scope' unless frame

      "rbx#{frame.path.map { |token| "_#{token}" }.join}__#{hex_encode(string)}"
    end

    def self.hex_encode(string)
      encoded = +''
      string.each_byte { |byte| encoded << byte.to_s(16).rjust(2, '0') }
      encoded
    end
    private_class_method :hex_encode

    def self.tokens_to_path(path)
      path.to_s.split('_').reject(&:empty?).freeze
    end
    private_class_method :tokens_to_path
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

  def self.with_client_scope(call_site, &block)
    Scope.with_client_scope(call_site, &block)
  end

  def self.component_invocation(call_site, key, tag_name, development: false, phased: false, &block)
    normalized = normalize_rbx_key(tag_name, key)
    unless block
      raise ArgumentError, 'component_invocation requires a block for keyed invocations' unless normalized.nil?

      return Scope.push_unkeyed_invocation(call_site)
    end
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

  def self.invoke_keyed_component(call_site, normalized_key, development, phased, &block)
    parent = Scope.current
    parent_path = parent ? parent.path : []
    value, scope_segment = Scope.with_invocation(call_site, normalized_key) do
      prepared = block.call(:prepare, nil) if phased
      phased ? block.call(:render, prepared) : block.call
    end
    value = ScopeRewrite.rebase_scope(value, base_path: parent_path, segment: scope_segment)
    Keyed.new(value, normalized_key, :component, development ? true : false,
              call_site: call_site, scope_segment: scope_segment)
  end
  private_class_method :invoke_unkeyed_component, :invoke_keyed_component

  def self.finish_component_invocation(previous)
    Scope.restore_scope(previous)
  end

  def self.helper_invocation(call_site, &block)
    value, scope_segment, parent, occurrence = Scope.with_helper_invocation(call_site, &block)
    unless ScopeRewrite.keyed_only?(value)
      parent.counters[call_site] = occurrence + 1
      return value unless ScopeRewrite.contains_keyed?(value)
    end

    ScopeRewrite.rebase_keyed(value, call_site: call_site, segment: scope_segment, parent: parent)
  end

  # rubocop:disable Lint/UnusedMethodArgument
  def self.scoped_html_element(tag_name, normalized_key, call_site, development, script_location, &parts)
    return fragment(parts.call, script_location, development: development) if normalized_key.nil?

    parent = Scope.current
    parent_path = parent ? parent.path : []
    own_segment = Scope.keyed_segment(call_site, normalized_key)
    value = Scope.with_segment(own_segment) do
      fragment(parts.call, script_location, development: development)
    end
    value = ScopeRewrite.rebase_scope(value, base_path: parent_path, segment: own_segment)
    Keyed.new(value, normalized_key, :element, development ? true : false,
              call_site: call_site, scope_segment: own_segment)
  end
  # rubocop:enable Lint/UnusedMethodArgument

  # Rewrites deterministic scope segment tokens inside rendered values.
  module ScopeRewrite
    def self.rewrite(value, old_segment, replacement_segment)
      Rewriter.new(old_segment, replacement_segment).rewrite(value)
    end

    def self.rebase_keyed(value, call_site:, segment:, parent:)
      KeyedRebaser.new(call_site, segment, parent).rebase(value)
    end

    def self.rebase_scope(value, base_path:, segment:)
      ScopePrefixRewriter.new(base_path, segment).rewrite(value)
    end

    def self.keyed_only?(value)
      case value
      when Keyed then true
      when Array then value.all? { |item| keyed_only?(item) }
      else false
      end
    end

    def self.contains_keyed?(value)
      case value
      when Keyed then true
      when Array then value.any? { |item| contains_keyed?(item) }
      else false
      end
    end

    # Recursively replaces a scope segment token in render values.
    class Rewriter
      def initialize(old_segment, replacement_segment)
        @old_segment = old_segment
        @new_segment = replacement_segment
        @token = "_#{old_segment}"
        @replacement = replacement_segment ? "_#{replacement_segment}" : ''
      end

      def rewrite(value)
        case value
        when Keyed then rewrite_keyed(value)
        when Fragment then rewrite_fragment(value)
        when ClientMount then rewrite_mount(value)
        when Array then rewrite_array(value)
        when String then rewrite_string(value)
        else value
        end
      end

      private

      def rewrite_string(value)
        value.include?(@token) ? value.gsub(@token, @replacement) : value
      end

      def rewrite_array(value)
        rewritten = value.map { |item| rewrite(item) }
        return value if same_parts?(rewritten, value)

        value.frozen? ? rewritten.freeze : rewritten
      end

      def same_parts?(new_parts, old_parts)
        return false unless new_parts.length == old_parts.length

        index = 0
        while index < new_parts.length
          return false unless new_parts[index].equal?(old_parts[index])

          index += 1
        end
        true
      end

      def rewrite_fragment(value)
        rewritten = value.parts.map { |part| rewrite(part) }
        return value if same_parts?(rewritten, value.parts)

        Fragment.new(rewritten, value.script_location, value.metadata)
      end

      def rewrite_keyed(value)
        new_value = rewrite(value.value)
        new_segment = value.scope_segment == @old_segment ? @new_segment : value.scope_segment
        return value if new_value.equal?(value.value) && new_segment == value.scope_segment

        Keyed.new(new_value, value.key, value.kind, value.development,
                  call_site: value.call_site, scope_segment: new_segment)
      end

      def rewrite_mount(value)
        parts = value.parts.map { |part| rewrite(part) }
        props = rewrite_mount_props(value.props)
        children = value.children ? rewrite(value.children) : value.children
        scope = rewrite_scope(mount_scope(value))
        return value if unchanged_mount?(value, parts, props, children, scope)

        value.copy(parts: parts, props: props, children: children, scope: scope)
      end

      def rewrite_mount_props(props)
        props.is_a?(String) ? rewrite_string(props) : props
      end

      def mount_scope(value)
        value.instance_variable_defined?(:@scope) ? value.instance_variable_get(:@scope) : nil
      end

      def unchanged_mount?(value, parts, props, children, scope)
        same_parts?(parts, value.parts) && props.equal?(value.props) &&
          children.equal?(value.children) && scope.equal?(mount_scope(value))
      end

      def rewrite_scope(scope)
        case scope
        when Array then rewrite_scope_array(scope)
        when String then rewrite_scope_string(scope)
        when Symbol then rewrite_scope_symbol(scope)
        else rewrite(scope)
        end
      end

      def rewrite_scope_array(scope)
        rewritten = scope.filter_map { |entry| entry == @old_segment ? @new_segment : rewrite(entry) }
        return scope if same_parts?(rewritten, scope)

        rewritten
      end

      def rewrite_scope_string(scope)
        scope == @old_segment ? @new_segment : rewrite_string(scope)
      end

      def rewrite_scope_symbol(scope)
        rewritten = scope.to_s
        return @new_segment&.to_sym if rewritten == @old_segment

        rewrite_string(rewritten).to_sym
      end
    end

    # Rewrites helper-scoped and caller-scope paths onto a keyed helper root's segment.
    class PathRewriter < Rewriter
      PATH_PATTERN = /rbx((?:_[^_]+)*?)__/
      SEGMENT_PATTERN = /\A([uk])([0-9a-f]{16})v[0-9a-z]+\z/

      def initialize(base_path, old_segment, new_segment, root_segment)
        super(old_segment, new_segment)
        @base_path = base_path
        @root_segment = root_segment
        @normalized_segments = {}
        @segment_ordinals = Hash.new(0)
      end

      private

      def rewrite_keyed(value)
        new_value = rewrite(value.value)
        new_segment = value.scope_segment ? rewrite_keyed_scope_segment(value.scope_segment) : nil
        return value if new_value.equal?(value.value) && new_segment == value.scope_segment

        Keyed.new(new_value, value.key, value.kind, value.development,
                  call_site: value.call_site, scope_segment: new_segment)
      end

      def rewrite_keyed_scope_segment(segment)
        return @new_segment if segment == @old_segment

        @normalized_segments.fetch(segment, segment)
      end

      def rewrite_string(value)
        return value unless value.include?('rbx')

        changed = false
        rewritten = value.gsub(PATH_PATTERN) do |match|
          tokens = match[3...-2].split('_').reject(&:empty?)
          transformed = transform_path(tokens)
          next match if transformed == tokens

          changed = true
          "rbx#{transformed.map { |token| "_#{token}" }.join}__"
        end
        changed ? rewritten : value
      end

      def rewrite_scope_string(scope)
        leading = scope.start_with?('_')
        tokens = scope.split('_').reject(&:empty?)
        rewritten = transform_path(tokens)
        return scope if rewritten == tokens
        return rewritten.first if !leading && tokens.length == 1 && rewritten.length == 1

        rewritten.map { |token| "_#{token}" }.join
      end

      def rewrite_scope_symbol(scope)
        rewritten = rewrite_scope_string(scope.to_s)
        rewritten == scope.to_s ? scope : rewritten.to_sym
      end

      def rewrite_scope_array(scope)
        rewritten = transform_path(scope)
        rewritten == scope ? scope : rewritten
      end

      def transform_path(tokens)
        return tokens unless tokens.length >= @base_path.length
        return tokens unless tokens[0, @base_path.length] == @base_path

        rest = transform_rest(tokens[@base_path.length..] || [])
        @base_path + [@new_segment] + rest
      end

      def transform_rest(rest)
        return rest if rest.empty?

        if rest.first == @old_segment
          remaining = rest.drop(1)
          remaining = remaining.drop(1) if remaining.first == @root_segment
          return normalize_segments(remaining)
        end

        normalize_segments(rest)
      end

      def normalize_segments(tokens)
        tokens.map { |token| normalize_segment(token) }
      end

      def normalize_segment(token)
        match = SEGMENT_PATTERN.match(token)
        return token unless match

        @normalized_segments[token] ||= begin
          kind = match[1]
          base = match[2]
          position = "#{kind}#{base}"
          ordinal = @segment_ordinals[position]
          @segment_ordinals[position] = ordinal + 1
          "#{kind}#{base}v#{ordinal.to_s(36)}"
        end
      end
    end

    # Rebases caller-scope rendered paths under a keyed element or component segment.
    class ScopePrefixRewriter < PathRewriter
      def initialize(base_path, segment)
        super(base_path, nil, segment, nil)
      end

      private

      def transform_path(tokens)
        return tokens unless tokens.length >= @base_path.length
        return tokens unless tokens[0, @base_path.length] == @base_path

        rest = tokens[@base_path.length..] || []
        return tokens if rest.first == @new_segment

        @base_path + [@new_segment] + normalize_segments(rest)
      end

      def rewrite_keyed_scope_segment(segment)
        return segment if segment == @new_segment

        @normalized_segments.fetch(segment, segment)
      end
    end

    # Moves keyed helper roots and their caller-scope values onto helper keyed scopes.
    class KeyedRebaser
      def initialize(call_site, segment, parent)
        @call_site = call_site
        @segment = segment
        @parent = parent
      end

      def rebase(value)
        case value
        when Keyed then rebase_keyed(value)
        when Array then rebase_array(value)
        else value
        end
      end

      private

      def rebase_keyed(value)
        root_segment = value.scope_segment
        helper_segment = Scope.helper_keyed_segment(@parent, @call_site, value.key)
        new_value = PathRewriter.new(@parent.path, @segment, helper_segment, root_segment).rewrite(value.value)
        return value if helper_segment == value.scope_segment && new_value.equal?(value.value)

        Keyed.new(new_value, value.key, value.kind, value.development,
                  call_site: value.call_site, scope_segment: helper_segment)
      end

      def rebase_array(value)
        rewritten = value.map { |item| rebase(item) }
        unchanged = true
        rewritten.each_with_index do |item, index|
          unchanged = false unless item.equal?(value[index])
        end
        return value if unchanged

        value.frozen? ? rewritten.freeze : rewritten
      end
    end
  end
end

# Exposes the private uid helper to views, components, and helpers during rendering.
module Kernel
  private

  def uid(name)
    ::HTML.uid(name)
  end
end
