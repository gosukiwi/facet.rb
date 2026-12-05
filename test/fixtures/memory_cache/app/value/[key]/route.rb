module ValueRoute
  def self.get(operations, params)
    Response.json(operations.value(params["key"]))
  end

  def self.delete(operations, params, _form)
    Response.json(operations.invalidate(params["key"]))
  end
end
