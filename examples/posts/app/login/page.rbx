require_relative "../../components/account_form.rbx"

module LoginPage
  def self.render(_request)
    AccountForm.render("/login", "Sign in", "current-password", "", "")
  end
end
