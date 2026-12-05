module HelloRoute
  def self.get(_insert, _params)
    Response.text("hello\n")
  end
end
