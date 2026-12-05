class FacetEvent
  attr_reader :type, :value, :checked, :key, :detail

  def initialize(payload)
    @type = payload.fetch("type").to_s
    @value = payload["value"].to_s
    @checked = payload["checked"] == true
    @key = payload["key"].to_s
    @detail = payload["detail"]
  end
end
