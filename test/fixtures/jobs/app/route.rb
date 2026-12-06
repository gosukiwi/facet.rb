module DeliveryRoute
  def self.post(request)
    id = request.operations.enqueue(request.form)
    Response.json({"id" => id}, id > 0 ? 201 : 422)
  end
end
