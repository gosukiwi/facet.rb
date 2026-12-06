# frozen_string_literal: true

require 'uri'
require_relative 'facet/base_path'

# The public runtime helper for expanding a Facet route pattern.
module Facet
  PARAMETER_SEGMENT = /\A\[([a-z_]\w*)\]\z/

  def self.path(pattern, params: {}, query: {})
    parts = pattern.split('/').map { |part| URI.encode_uri_component(path_segment(part, params)) }
    result = parts.join('/')
    result = '/' if result.empty?
    result = BasePath.prefix(result)
    encoded = URI.encode_www_form(query)
    result += "?#{encoded}" unless encoded.empty?
    result
  end

  def self.asset_path(path)
    BasePath.prefix("/assets/#{path}")
  end

  def self.path_segment(part, params)
    return part unless part.match?(PARAMETER_SEGMENT)

    name = part[1...-1]
    value = ''
    params.each { |key, item| value = item.to_s if key.to_s == name }
    raise ArgumentError, "invalid path segment #{name}" if ['', '.', '..'].include?(value)

    value
  end
  private_class_method :path_segment
end
