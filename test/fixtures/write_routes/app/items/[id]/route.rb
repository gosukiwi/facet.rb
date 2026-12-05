module ItemRoute
  def self.put(operations, params, form, request)
    Response.json([operations, params["id"], form.get_all("id"), request.cookie("token"), request.accepts_json?], 201)
  end

  def self.patch(_operations, params, form)
    Response.json([params["id"], form["id"]], 202)
  end

  def self.delete(_operations, params, form)
    Response.json([params["id"], form.get_all("id")], 200)
  end
end
