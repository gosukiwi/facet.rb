# frozen_string_literal: false

require 'facet/sqlite'
require_relative '../../repositories/accounts'
require_relative '../../operations/accounts'
require 'facet/mail'
require 'facet/application'

test "welcome mail uses the current author email and the job's message id" do
  database = Facet::SQLite.open(':memory:')
  database.execute_batch(File.read(File.expand_path('../../migrations/002_accounts.sql', __dir__)))
  repository = AccountsRepository.new(database)
  services = Facet::Application::Services.new(database: database, jobs: nil, cache: nil, mailer: nil)
  signup = AccountOperations.new(repository, services).signup('old@example.org', 'correct horse')
  assert_equal '', signup.error
  database.execute('UPDATE authors SET email = $1 WHERE id = $2', ['current@example.org', signup.author_id])
  delivery = Facet::Mail::MemoryDelivery.new
  mailer = Facet::Mail::Mailer.new(from: 'posts@example.org', delivery: delivery)
  services = Facet::Application::Services.new(database: database, jobs: nil, cache: nil, mailer: mailer)
  operation = AccountOperations.new(repository, services)

  operation.send_welcome_mail(signup.author_id, '<welcome.42@example.org>')

  assert_equal 1, delivery.messages.length
  mail = delivery.messages.first
  assert_equal 'posts@example.org', mail.from
  assert_equal ['current@example.org'], mail.to
  assert_equal '<welcome.42@example.org>', mail.message_id
  assert_equal 'Welcome to Posts', mail.subject
  assert_equal 'Welcome to Posts! Your author account is ready.', mail.text
  assert_includes mail.html, '<h1 style="color: #1e293b; font-family: sans-serif;">Welcome to Posts!</h1>'
  assert_includes mail.html, '<p style="color: #475569; font-family: sans-serif;">Your author account is ready.</p>'
ensure
  database&.close
end

test 'welcome mail for a missing author fails without delivering mail' do
  database = Facet::SQLite.open(':memory:')
  database.execute_batch(File.read(File.expand_path('../../migrations/002_accounts.sql', __dir__)))
  delivery = Facet::Mail::MemoryDelivery.new
  mailer = Facet::Mail::Mailer.new(from: 'posts@example.org', delivery: delivery)
  services = Facet::Application::Services.new(database: database, jobs: nil, cache: nil, mailer: mailer)
  operation = AccountOperations.new(AccountsRepository.new(database), services)

  error = nil
  begin
    operation.send_welcome_mail(42, '<welcome.42@example.org>')
  rescue KeyError => e
    error = e.message
  end
  assert_equal 'No author for welcome mail', error
  assert_equal [], delivery.messages
ensure
  database&.close
end
