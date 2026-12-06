module WelcomeRoute
  def self.post(request)
    Response.text(request.operations.call(request.form.fetch("name")).html)
  end
end
