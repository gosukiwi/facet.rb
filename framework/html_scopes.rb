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
end

# Exposes the private uid helper to views, components, and helpers during rendering.
module Kernel
  private

  def uid(name)
    ::HTML.uid(name)
  end
end
