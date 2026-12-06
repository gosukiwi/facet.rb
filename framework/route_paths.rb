require 'uri'

module Facet
  PARAMETER_SEGMENT = /\A\[([a-z_]\w*)\]\z/

  def self.path(pattern, params: {}, query: {})
    parts = pattern.split('/').map do |part|
      if part.match?(PARAMETER_SEGMENT)
        name = part[1...-1]
        value = ''
        params.each { |key, item| value = item.to_s if key.to_s == name }
        raise ArgumentError, "invalid path segment #{name}" if value.empty? || value == '.' || value == '..'

        URI.encode_uri_component(value)
      else
        URI.encode_uri_component(part)
      end
    end
    result = parts.join('/')
    result = '/' if result.empty?
    encoded = URI.encode_www_form(query)
    result += '?' + encoded unless encoded.empty?
    result
  end
end
