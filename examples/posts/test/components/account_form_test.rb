# frozen_string_literal: false

require_component 'components/account_form.rbx'

test 'AccountForm accepts required props as Ruby keywords' do
  form = AccountForm.render(
    action: '/login', label: 'Sign in', autocomplete: 'current-password',
    email: 'author@example.com', error: 'Try again'
  ).markup

  assert_includes form, 'action="/login"'
  assert_includes form, 'autocomplete="current-password"'
  assert_includes form, 'Sign in'
  assert_includes form, 'value="author@example.com"'
  assert_includes form, 'Try again'
end
