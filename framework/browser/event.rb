class RubyJSXEvent
  attr_reader :type, :value, :checked, :key

  def initialize(payload)
    @type = payload.fetch("type").to_s
    @value = payload.fetch("value").to_s
    @checked = payload.fetch("checked") == true
    @key = payload.fetch("key").to_s
  end
end
