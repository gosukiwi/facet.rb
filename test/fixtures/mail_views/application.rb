require_relative "operations/send_welcome"

Application = Facet::Application.new(operations: ->(_services) { SendWelcome.new(Facet::Mail::MemoryDelivery.new) })
