module WritesRoute
  def self.post(insert, _params, form)
    insert.execute(form.fetch("body", ""))
    Response.text("saved\n", 201)
  end
end
