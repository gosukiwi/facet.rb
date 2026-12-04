class RubyJSXFormResponse
  attr_reader :status, :body, :location

  def initialize(status, body)
    @status = status
    @body = body
    @location = ""
  end

  def navigate(path)
    @location = path
  end
end
