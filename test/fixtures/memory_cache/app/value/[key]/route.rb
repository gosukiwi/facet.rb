module ValueRoute
  def self.get(request)
    Response.json(request.operations.value(request.params["key"]))
  end

  def self.delete(request)
    Response.json(request.operations.invalidate(request.params["key"]))
  end
end
