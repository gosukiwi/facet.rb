# frozen_string_literal: true

require 'json'

# Carries an HTTP status, body, and validated response headers.
class Response
  attr_reader :code, :type, :body, :location, :set_cookie, :cache_control, :session_cookie, :vary_accept,
              :navigation_location, :flash_render_id, :retry_after

  EMPTY_HEADER = ''

  def initialize(code, type, body, location = '', attributes = {}) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
    @code = code
    @type = header_value('Content-Type', type)
    @body = body
    @location = header_value('Location', location)
    @set_cookie = header_value('Set-Cookie', attributes.fetch(:set_cookie, ''))
    @session_cookie = header_value('Set-Cookie', attributes.fetch(:session_cookie, ''))
    @cache_control = header_value('Cache-Control', attributes.fetch(:cache_control, ''))
    @retry_after = header_value('Retry-After', attributes.fetch(:retry_after, ''))
    @vary_accept = attributes.fetch(:vary_accept, false)
    @navigation_location = attributes.fetch(:navigation_location, '').dup.freeze
    @flash_render_id = attributes.fetch(:flash_render_id, '')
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

  def self.retry_after(response)
    response.respond_to?(:retry_after) ? response.retry_after : ''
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

  def self.copy(response, changes = {})
    body = changes.fetch(:body, response.body)
    Response.new(response.code, response.type, body, response.location, copy_attributes(response, changes))
  end

  def self.copy_attributes(response, changes)
    {
      set_cookie: changes.fetch(:set_cookie, response.set_cookie),
      session_cookie: changes.fetch(:session_cookie, response.session_cookie),
      cache_control: changes.fetch(:cache_control, response.cache_control),
      retry_after: changes.fetch(:retry_after) { retry_after(response) },
      vary_accept: changes.fetch(:vary_accept) { vary_accept?(response) },
      navigation_location: changes.fetch(:navigation_location) { navigation_location(response) },
      flash_render_id: changes.fetch(:flash_render_id) { flash_render_id(response) }
    }
  end
  private_class_method :copy_attributes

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
    Response.new(code, 'text/html; charset=utf-8', "<!doctype html>\n#{fragment.markup}")
  end

  def self.text(text, code = 200)
    Response.new(code, 'text/plain; charset=utf-8', text)
  end

  def self.json(value, code = 200)
    Response.new(code, 'application/json', JSON.generate(value))
  end

  def self.redirect(location)
    Response.new(303, 'text/plain; charset=utf-8', +'', location)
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
