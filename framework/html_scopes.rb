# frozen_string_literal: true

require 'digest'

# Tracks the active render invocation scope and derives opaque scoped IDs.
module HTML
  # Runtime state for nested render scopes and their stable opaque path tokens.
  module Scope
    Frame = Data.define(:path, :counters)
    STORAGE_KEY = :facet_render_scope
    private_constant :Frame

    def self.segment(kind, call_site, value)
      Digest::SHA256.hexdigest("#{kind}\0#{call_site}\0#{value}")[0, 16]
    end

    def self.method_frame(previous, call_site)
      previous || Frame.new([segment(:method, call_site, nil)].freeze, {})
    end

    def self.with_root_scope(call_site)
      previous = Fiber[STORAGE_KEY]
      Fiber[STORAGE_KEY] = method_frame(nil, call_site) unless previous
      begin
        yield
      ensure
        Fiber[STORAGE_KEY] = previous
      end
    end

    def self.with_invocation(call_site, normalized_key)
      previous = Fiber[STORAGE_KEY]
      parent = previous || Frame.new([].freeze, {})
      scope_segment = invocation_segment(parent, call_site, normalized_key)
      Fiber[STORAGE_KEY] = Frame.new((parent.path + [scope_segment]).freeze, {})
      begin
        [yield, scope_segment]
      ensure
        Fiber[STORAGE_KEY] = previous
      end
    end

    def self.with_segment(own_segment)
      previous = Fiber[STORAGE_KEY]
      parent = previous || Frame.new([].freeze, {})
      Fiber[STORAGE_KEY] = Frame.new((parent.path + [own_segment]).freeze, {})
      begin
        yield
      ensure
        Fiber[STORAGE_KEY] = previous
      end
    end

    def self.invocation_segment(parent, call_site, normalized_key)
      if normalized_key.nil?
        occurrence = parent.counters.fetch(call_site, 0)
        parent.counters[call_site] = occurrence + 1
        segment(:u, call_site, occurrence)
      else
        segment(:k, call_site, normalized_key)
      end
    end
    private_class_method :invocation_segment

    def self.current_path
      frame = Fiber[STORAGE_KEY]
      return unless frame

      frame.path.map { |token| "_#{token}" }.join
    end

    def self.with_scope_path(path)
      previous = Fiber[STORAGE_KEY]
      Fiber[STORAGE_KEY] = Frame.new(tokens_to_path(path), {})
      begin
        yield
      ensure
        Fiber[STORAGE_KEY] = previous
      end
    end

    def self.uid(name)
      string = case name
               when String then name
               when Symbol then name.to_s
               else raise ArgumentError, "uid expects a String or Symbol, got #{name.class}"
               end
      frame = Fiber[STORAGE_KEY]
      raise 'uid requires an active render scope' unless frame

      "rbx#{frame.path.map { |token| "_#{token}" }.join}__#{string.unpack1('H*')}"
    end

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

  def self.component_invocation(call_site, key, tag_name, development: false, &block)
    normalized = normalize_rbx_key(tag_name, key)
    value, scope_segment = Scope.with_invocation(call_site, normalized, &block)
    return value if normalized.nil?

    Keyed.new(value, normalized, :component, development ? true : false,
              call_site: call_site, scope_segment: scope_segment)
  end

  # rubocop:disable Metrics/ParameterLists, Lint/UnusedMethodArgument
  def self.scoped_html_element(tag_name, normalized_key, call_site, development, script_location, opening, &children)
    if normalized_key.nil?
      parts = opening + children.call
      return fragment(parts, script_location, development: development)
    end

    own_segment = Scope.segment('k', call_site, normalized_key)
    parts = Scope.with_segment(own_segment) { opening + children.call }
    value = fragment(parts, script_location, development: development)
    Keyed.new(value, normalized_key, :element, development ? true : false,
              call_site: call_site, scope_segment: own_segment)
  end
  # rubocop:enable Metrics/ParameterLists, Lint/UnusedMethodArgument

  # Rewrites deterministic scope segment tokens inside rendered values.
  module ScopeRewrite
    def self.rewrite(value, old_segment, replacement_segment)
      Rewriter.new(old_segment, replacement_segment).rewrite(value)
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
        if value.frozen?
          value.map { |item| rewrite(item) }
        else
          value.map! { |item| rewrite(item) }
        end
      end

      def rewrite_fragment(value)
        rewritten = value.parts.map { |part| rewrite(part) }
        value.instance_variable_set(:@parts, rewritten) unless rewritten == value.parts
        value
      end

      def rewrite_keyed(value)
        value.value = rewrite(value.value)
        value.scope_segment = @new_segment if value.scope_segment == @old_segment
        value
      end

      def rewrite_mount(value)
        value.parts = value.parts.map { |part| rewrite(part) }
        value.instance_variable_set(:@props, rewrite_string(value.props)) if value.props.is_a?(String)
        rewrite_mount_children(value)
        rewrite_mount_scope(value)
        value
      end

      def rewrite_mount_children(value)
        children = value.children
        return unless children

        rewritten = rewrite(children)
        value.instance_variable_set(:@children, rewritten) unless rewritten.equal?(children)
      end

      def rewrite_mount_scope(value)
        return unless value.instance_variable_defined?(:@scope)

        scope = value.instance_variable_get(:@scope)
        rewritten = rewrite_scope(scope)
        value.instance_variable_set(:@scope, rewritten) unless rewritten.equal?(scope)
        value.scope = rewritten if value.respond_to?(:scope=)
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
        scope.filter_map { |entry| entry == @old_segment ? @new_segment : rewrite(entry) }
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
  end
end

# Exposes the private uid helper to views, components, and helpers during rendering.
module Kernel
  private

  def uid(name)
    ::HTML.uid(name)
  end
end
