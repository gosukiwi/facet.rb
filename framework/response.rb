require "json"

class Response
  attr_reader :code, :type, :body, :location, :set_cookie, :cache_control, :session_cookie, :vary_accept

  EMPTY_HEADER = "".freeze

  def initialize(code, type, body, location = "", set_cookie = "", cache_control = "", session_cookie = "", vary_accept = false)
    @vary_accept = vary_accept
    @code = code
    @type = header_value("Content-Type", type)
    @body = body
    @set_cookie = header_value("Set-Cookie", set_cookie)
    @session_cookie = header_value("Set-Cookie", session_cookie)
    @cache_control = header_value("Cache-Control", cache_control)
    @location = header_value("Location", location)
  end

  def with_cookie(cookie)
    Response.new(@code, @type, @body, @location, cookie, @cache_control, @session_cookie, @vary_accept)
  end

  def with_session_cookie(cookie)
    Response.new(@code, @type, @body, @location, @set_cookie, @cache_control, cookie, @vary_accept)
  end

  def no_store
    Response.new(@code, @type, @body, @location, @set_cookie, "no-store", @session_cookie, @vary_accept)
  end

  def with_vary_accept
    Response.new(@code, @type, @body, @location, @set_cookie, @cache_control, @session_cookie, true)
  end

  def self.html(fragment, code = 200)
    Response.new(code, "text/html; charset=utf-8", "<!doctype html>\n" + fragment.markup)
  end

  def self.text(text, code = 200)
    Response.new(code, "text/plain; charset=utf-8", text)
  end

  def self.json(value, code = 200)
    Response.new(code, "application/json", JSON.generate(value))
  end

  def self.redirect(location)
    Response.new(303, "text/plain; charset=utf-8", "", location)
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
