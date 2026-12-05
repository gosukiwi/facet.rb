require "json"

class FacetClientRequest
  def initialize
    @get_command = nil
    @post_command = nil
  end

  def get(url, as:, on_response:, query: {})
    raise ArgumentError, "request.get supports as: :json" unless as == :json
    @get_command = JSON.generate({"type" => "get", "url" => url, "handler" => on_response.to_s, "query" => query})
  end

  def post(url, fields:, on_response:)
    @post_command ||= JSON.generate({"type" => "post", "url" => url, "handler" => on_response.to_s, "fields" => fields})
  end

  def cancel
    @get_command = JSON.generate({"type" => "cancel"})
  end

  def take_command
    commands = []
    commands << @get_command if @get_command
    commands << @post_command if @post_command
    @get_command = nil
    @post_command = nil
    commands.empty? ? "" : "[" + commands.join(",") + "]"
  end
end
