# frozen_string_literal: true

require_relative 'facet/base_path'

module Facet
  # Resolves a redirect destination to the path the browser will request.
  module FlashDestination
    def self.path(location)
      path = location.split(/[?#]/, 2).first
      return nil unless local_path?(path)

      # Browsers remove literal and percent-encoded dot segments before sending the GET.
      segments = path.delete_prefix('/').split('/', -1)
      BasePath.strip("/#{remove_dot_segments(segments).join('/')}")
    end

    def self.local_path?(path)
      path&.start_with?('/') && !path.start_with?('//') && !path.match?(/[\\\x00-\x20\x7f]/)
    end
    private_class_method :local_path?

    def self.remove_dot_segments(segments)
      segments.each_with_index.each_with_object([]) do |(segment, index), normalized|
        dots = segment.downcase.gsub('%2e', '.')
        unless %w[. ..].include?(dots)
          normalized << segment
          next
        end
        normalized.pop if dots == '..'
        normalized << '' if index == segments.length - 1
      end
    end
    private_class_method :remove_dot_segments
  end
end
