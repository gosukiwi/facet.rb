require "json"

class Response
  attr_reader :code, :type, :body, :location

  def initialize(code, type, body, location = "")
    @code = code
    @type = type
    @body = body
    @location = location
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
end
