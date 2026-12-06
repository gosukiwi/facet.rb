require 'json'

class Response
  attr_reader :code, :type, :body, :location, :set_cookie, :cache_control, :session_cookie, :vary_accept,
              :navigation_location, :flash_render_id

  EMPTY_HEADER = ''.freeze

  def initialize(code, type, body, location = '', set_cookie = '', cache_control = '', session_cookie = '',
                 vary_accept = false, navigation_location = '', flash_render_id = '')
    @vary_accept = vary_accept
    @navigation_location = navigation_location.dup.freeze
    @flash_render_id = flash_render_id
    @code = code
    @type = header_value('Content-Type', type)
    @body = body
    @set_cookie = header_value('Set-Cookie', set_cookie)
    @session_cookie = header_value('Set-Cookie', session_cookie)
    @cache_control = header_value('Cache-Control', cache_control)
    @location = header_value('Location', location)
  end

  def self.vary_accept?(response)
    response.respond_to?(:vary_accept) && response.vary_accept
  end

  def self.navigation_location(response)
    response.respond_to?(:navigation_location) ? response.navigation_location : ''
  end

  def self.flash_render_id(response)
    response.respond_to?(:flash_render_id) ? response.flash_render_id : ''
  end

  def self.body_allowed?(response)
    response.code >= 200 && response.code != 204 && response.code != 304
  end

  def self.body_present?(response)
    body_allowed?(response) && !response.body.empty?
  end

  def self.successful_with_body?(response)
    response.code < 300 && body_present?(response)
  end

  def self.copy(response, body: response.body, set_cookie: response.set_cookie,
                session_cookie: response.session_cookie, cache_control: response.cache_control, vary_accept: vary_accept?(response), navigation_location: navigation_location(response), flash_render_id: flash_render_id(response))
    Response.new(response.code, response.type, body, response.location, set_cookie, cache_control, session_cookie,
                 vary_accept, navigation_location, flash_render_id)
  end

  def with_cookie(cookie)
    Response.copy(self, set_cookie: cookie)
  end

  def with_session_cookie(cookie)
    Response.copy(self, session_cookie: cookie)
  end

  def no_store
    Response.copy(self, cache_control: 'no-store')
  end

  def with_vary_accept
    Response.copy(self, vary_accept: true)
  end

  def self.html(fragment, code = 200)
    Response.new(code, 'text/html; charset=utf-8', "<!doctype html>\n" + fragment.markup)
  end

  def self.text(text, code = 200)
    Response.new(code, 'text/plain; charset=utf-8', text)
  end

  def self.json(value, code = 200)
    Response.new(code, 'application/json', JSON.generate(value))
  end

  def self.redirect(location)
    Response.new(303, 'text/plain; charset=utf-8', '', location)
  end

  private

  def header_value(name, value)
    return EMPTY_HEADER if value.empty?

    snapshot = value.dup.freeze
    if snapshot.b.match?(/[\x00-\x08\x0a-\x1f\x7f]/)
      raise ArgumentError, "#{name} response header contains a control character"
    end

    snapshot
  end
end
