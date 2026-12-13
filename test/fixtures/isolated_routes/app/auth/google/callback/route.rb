module CallbackRoute
  def self.get(_request)
    Response.text("callback")
  end
end
