# frozen_string_literal: false

require 'json'

# Queues and cancels browser requests owned by a mounted component.
class FacetClientRequest
  def initialize
    @commands = []
  end

  def get(url, as:, on_response:, query: {}, slot: nil)
    raise ArgumentError, 'request.get supports as: :json' unless as == :json

    append({ 'type' => 'get', 'url' => url, 'handler' => on_response.to_s, 'query' => query }, slot)
  end

  def post(url, fields:, on_response:, slot: nil)
    append({ 'type' => 'post', 'url' => url, 'handler' => on_response.to_s, 'fields' => fields }, slot)
  end

  def cancel(method:, slot: nil)
    raise ArgumentError, 'request.cancel method must be :get or :post' unless %i[get post].include?(method)

    append({ 'type' => 'cancel', 'method' => method.to_s }, slot)
  end

  def take_command
    commands = @commands
    @commands = []
    commands.empty? ? '' : "[#{commands.join(',')}]"
  end

  private

  def append(command, slot)
    raise ArgumentError, 'request slot must be a Symbol or nil' unless slot.nil? || slot.is_a?(Symbol)

    command['slot'] = slot.to_s unless slot.nil?
    @commands << JSON.generate(command)
  end
end
