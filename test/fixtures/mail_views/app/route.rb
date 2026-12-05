module WelcomeRoute
  def self.post(operation, _params, form)
    Response.text(operation.call(form.fetch("name")).html)
  end
end
