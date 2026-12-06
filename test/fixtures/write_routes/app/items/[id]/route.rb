module ItemRoute
  def self.put(request)
    Response.json([request.operations, request.params["id"], request.form.get_all("id"), request.cookie("token"), request.accepts_json?], 201)
  end

  def self.patch(request)
    Response.json([request.params["id"], request.form["id"]], 202)
  end

  def self.delete(request)
    Response.json([request.params["id"], request.form.get_all("id")], 200)
  end
end
