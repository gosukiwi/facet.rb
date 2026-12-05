require_relative "operations/send_welcome"

module Application
  def self.operations(_build, _args)
    SendWelcome.new(Facet::Mail::MemoryDelivery.new)
  end
end
