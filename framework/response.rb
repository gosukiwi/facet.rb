require "json"

class Response
  attr_reader :code, :type, :body, :location, :set_cookie, :cache_control

  def initialize(code, type, body, location = "", set_cookie = "", cache_control = "")
    @code = code
    @type = header_value("Content-Type", type)
    @body = body
    @set_cookie = header_value("Set-Cookie", set_cookie)
    @cache_control = header_value("Cache-Control", cache_control)
    @location = header_value("Location", location)
  end

  def with_cookie(cookie)
    Response.new(@code, @type, @body, @location, cookie, @cache_control)
  end

  def no_store
    Response.new(@code, @type, @body, @location, @set_cookie, "no-store")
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
    snapshot = value.dup.freeze
    snapshot.each_byte do |byte|
      if (byte < 32 && byte != 9) || byte == 127
        raise ArgumentError, "#{name} response header contains a control character"
      end
    end
    snapshot
  end
end
