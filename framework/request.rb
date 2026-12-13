# frozen_string_literal: true

require 'uri'
require_relative 'form_data'
require_relative 'session'
require_relative 'flash'

# Exposes the incoming request data and per-request rendering state.
class Request
  attr_reader :id, :operations, :params, :query_params

  def self.path_segments(path)
    raw = path.delete_prefix('/')
    # Plain ASCII paths have no escapes to decode or UTF-8 to validate.
    return raw.force_encoding(Encoding::UTF_8).split('/', -1) if raw.ascii_only? && !raw.include?('%')

    segments = raw.split('/', -1).map { |segment| URI.decode_uri_component(segment) }
    return nil unless segments.all?(&:valid_encoding?)

    segments
  rescue ArgumentError
    nil
  end

  def initialize(accept, cookies = '', session_config = nil, id = nil, **details) # rubocop:disable Metrics/MethodLength
    @accept = accept
    @cookies = cookies
    @session_config = session_config
    @id = id
    @operations = details[:operations]
    @rate_limit_store = details[:rate_limit_store]
    @params = details.fetch(:params, {})
    @query_params = details.fetch(:query_params, {})
    @form = details[:form]
    @flash_path = details[:path] if details[:method] == 'GET'
    @session = nil
    @flash = nil
  end

  def form
    @form ||= Facet::FormData.new([])
  end

  def cookie(name)
    value = +''
    found = false
    @cookies.split(';').each do |entry|
      key, candidate = entry.strip.split('=', 2)
      next unless key == name
      return +'' if found

      found = true
      value = candidate.to_s
    end
    value
  end

  def rate_limit_store
    raise 'rate limit store is not configured; set rate_limit_store: on Facet::Application' unless @rate_limit_store

    @rate_limit_store
  end

  def session
    raise 'sessions are not configured' unless @session_config

    @session ||= Facet::Session.new(@session_config, cookie(Facet::Session::COOKIE_NAME))
  end

  def flash
    @flash ||= Facet::Flash.new(@session_config ? session : nil, @flash_path)
  end

  def render(&view)
    presentation = flash
    return yield if presentation.rendering?

    render_with_flash(presentation, view)
  end

  def commit_session(response)
    @flash&.commit(response)
    response = @session.commit(response) if @session
    @flash ? finalize_render(response) : response
  end

  def not_found
    Routes.not_found(self)
  end

  def accepts_json?
    @accept.split(',').any? do |entry|
      parts = entry.split(';').map { |part| part.strip.downcase }
      next false unless parts.first == 'application/json'

      quality = parts.find { |part| part.start_with?('q=') }
      quality.nil? || quality.delete_prefix('q=').to_f.positive?
    end
  end

  private

  def render_with_flash(presentation, view)
    presentation.begin_render
    response = view.call
    return response unless response && presentation.accessed? && Response.body_present?(response)
    return presentation.stage(response, view) if Response.successful_with_body?(response)

    presentation.suppress
    view.call
  ensure
    presentation.end_render
  end

  def finalize_render(response)
    rendered = @flash.finish_render(response)
    return response if rendered.equal?(response)

    rendered ||= not_found
    vary_accept = Response.vary_accept?(response) || Response.vary_accept?(rendered)
    Response.copy(rendered, set_cookie: response.set_cookie, session_cookie: response.session_cookie,
                            cache_control: response.cache_control, vary_accept: vary_accept)
  end
end
