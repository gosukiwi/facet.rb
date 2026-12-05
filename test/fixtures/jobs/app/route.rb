module DeliveryRoute
  def self.post(operations, _params, form)
    id = operations.enqueue(form)
    Response.json({"id" => id}, id > 0 ? 201 : 422)
  end
end
