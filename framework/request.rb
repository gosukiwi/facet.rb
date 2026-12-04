require "uri"

class Request
  def self.path_segments(path)
    segments = path.delete_prefix("/").split("/", -1).map { |segment| URI.decode_uri_component(segment) }
    return nil unless segments.all? { |segment| segment.valid_encoding? }

    segments
  rescue ArgumentError
    nil
  end

  def initialize(accept)
    @accept = accept
  end

  def accepts_json?
    @accept.split(",").any? do |entry|
      parts = entry.split(";").map { |part| part.strip.downcase }
      next false unless parts.first == "application/json"

      quality = parts.find { |part| part.start_with?("q=") }
      quality.nil? || quality.delete_prefix("q=").to_f > 0
    end
  end
end
