require "json"

class FacetClientRequest
  def initialize
    @command = ""
  end

  def get(url, as:, on_response:, query: {})
    raise ArgumentError, "request.get supports as: :json" unless as == :json
    @command = JSON.generate({"url" => url, "handler" => on_response.to_s, "query" => query})
  end

  def cancel
    @command = "null"
  end

  def take_command
    command = @command
    @command = ""
    command
  end
end
