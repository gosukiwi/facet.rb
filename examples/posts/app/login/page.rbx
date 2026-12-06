require_relative "../../components/account_form.rbx"

module LoginPage
  def self.render(_request)
    AccountForm.render(action: Facet.path("/login"), label: "Sign in", autocomplete: "current-password", email: "", error: "")
  end
end
