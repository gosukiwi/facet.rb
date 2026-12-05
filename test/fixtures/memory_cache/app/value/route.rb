module ValueRoute
  def self.get(operations, _params)
    Response.json(operations.value)
  end

  def self.delete(operations, _params, _form)
    Response.json(operations.invalidate)
  end
end
