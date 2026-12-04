require_relative "../../components/account_form.rbx"

module LoginPage
  def self.render(_operations, _params)
    AccountForm.render("/login", "Sign in", "current-password", "", "")
  end
end
