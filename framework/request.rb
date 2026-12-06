require "uri"
require_relative "form_data"
require_relative "session"
require_relative "flash"

class Request
  attr_reader :id, :operations, :params

  def self.path_segments(path)
    raw = path.delete_prefix("/")
    # Plain ASCII paths have no escapes to decode or UTF-8 to validate.
    return raw.force_encoding(Encoding::UTF_8).split("/", -1) if raw.ascii_only? && !raw.include?("%")

    segments = raw.split("/", -1).map { |segment| URI.decode_uri_component(segment) }
    return nil unless segments.all? { |segment| segment.valid_encoding? }

    segments
  rescue ArgumentError
    nil
  end

  def initialize(accept, cookies = "", session_config = nil, id = nil, operations: nil, params: {}, form: nil, method: nil, path: nil)
    @accept = accept
    @cookies = cookies
    @session_config = session_config
    @id = id
    @operations = operations
    @params = params
    @form = form
    @session = nil
    @flash_path = method == "GET" ? path : nil
    @flash = nil
  end

  def form
    @form ||= Facet::FormData.new([])
  end

  def cookie(name)
    value = ""
    found = false
    @cookies.split(";").each do |entry|
      key, candidate = entry.strip.split("=", 2)
      next unless key == name
      return "" if found
      found = true
      value = candidate.to_s
    end
    value
  end

  def session
    raise "sessions are not configured" unless @session_config
    @session ||= Facet::Session.new(@session_config, cookie(Facet::Session::COOKIE_NAME))
  end

  def flash
    @flash ||= Facet::Flash.new(@session_config ? session : nil, @flash_path)
  end

  def render
    presentation = flash
    return yield if presentation.rendering?

    begin
      presentation.begin_render
      response = yield
      return response unless response && presentation.accessed?
      return response if response.code >= 200 && response.code < 300 && presentation.claim

      presentation.suppress
      yield
    ensure
      presentation.end_render
    end
  end

  def commit_session(response)
    @flash.commit(response) if @flash
    @session ? @session.commit(response) : response
  end

  def not_found
    Routes.not_found(self)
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
