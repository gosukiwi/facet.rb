# frozen_string_literal: false

# Exposes native browser event data to a Ruby component handler.
class FacetEvent
  attr_reader :type, :value, :checked, :key, :detail

  def initialize(payload)
    @type = payload.fetch('type').to_s
    @value = payload['value'].to_s
    @checked = payload['checked'] == true
    @key = payload['key'].to_s
    @detail = payload['detail']
    @default_prevented = false
  end

  def prevent_default
    @default_prevented = true
  end

  def default_prevented?
    @default_prevented
  end
end
