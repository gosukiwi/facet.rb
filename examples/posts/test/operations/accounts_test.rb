# frozen_string_literal: false

require 'json'
require 'facet/sqlite'
require_relative '../../repositories/accounts'
require_relative '../../operations/accounts'
require 'facet/jobs'
require 'facet/application'

test 'signup enqueues a welcome job with the new author and a unique message id' do
  database = Facet::SQLite.open(':memory:')
  database.execute_batch(File.read(File.expand_path('../../migrations/002_accounts.sql', __dir__)))
  database.execute_batch(File.read(File.expand_path('../../migrations/005_background_jobs.sql', __dir__)))
  queue = Facet::Jobs::Queue.new(database, { 'authors.welcome' => Object.new })
  mailer = Facet::Mail::Mailer.new(from: 'posts@example.org', delivery: Facet::Mail::MemoryDelivery.new)
  services = Facet::Application::Services.new(database: database, jobs: queue, cache: nil, mailer: mailer)
  accounts = AccountOperations.new(AccountsRepository.new(database), services)

  first = accounts.signup('one@example.org', 'correct horse')
  rows = database.execute('SELECT name, arguments_json FROM facet_jobs')
  assert_equal 1, rows.length
  assert_equal 'authors.welcome', rows[0][0]
  arguments = JSON.parse(rows[0][1])
  assert_equal %w[author_id message_id], arguments.keys.sort
  assert_equal first.author_id, arguments['author_id']
  assert_equal Integer, arguments['author_id'].class
  assert_equal true, arguments['message_id'].match?(/\A<[0-9a-f]+@posts\.facet\.invalid>\z/)
  assert_equal true, accounts.signup('invalid', 'correct horse').error != ''
  assert_equal true, accounts.signup('one@example.org', 'correct horse').error != ''
  assert_equal 1, database.execute('SELECT id FROM facet_jobs').length
  second = accounts.signup('two@example.org', 'correct horse')
  second_arguments = JSON.parse(database.execute('SELECT arguments_json FROM facet_jobs ORDER BY id')[1][0])
  assert_equal second.author_id, second_arguments['author_id']
  assert_equal true, arguments['message_id'] != second_arguments['message_id']
ensure
  database&.close
end

test 'signup rolls back the author when enqueue fails' do
  database = Facet::SQLite.open(':memory:')
  database.execute_batch(File.read(File.expand_path('../../migrations/002_accounts.sql', __dir__)))
  queue = Facet::Jobs::Queue.new(database, { 'authors.welcome' => Object.new })
  mailer = Facet::Mail::Mailer.new(from: 'posts@example.org', delivery: Facet::Mail::MemoryDelivery.new)
  services = Facet::Application::Services.new(database: database, jobs: queue, cache: nil, mailer: mailer)
  accounts = AccountOperations.new(AccountsRepository.new(database), services)
  failed = false
  begin
    accounts.signup('one@example.org', 'correct horse')
  rescue SQLite3::SQLException
    failed = true
  end
  assert_equal true, failed
  assert_equal [], database.execute('SELECT id FROM authors')
ensure
  database&.close
end

test 'signup rejects addresses that cannot receive welcome mail before writing' do
  database = Facet::SQLite.open(':memory:')
  database.execute_batch(File.read(File.expand_path('../../migrations/002_accounts.sql', __dir__)))
  database.execute_batch(File.read(File.expand_path('../../migrations/005_background_jobs.sql', __dir__)))
  queue = Facet::Jobs::Queue.new(database, { 'authors.welcome' => Object.new })
  mailer = Facet::Mail::Mailer.new(from: 'posts@example.org', delivery: Facet::Mail::MemoryDelivery.new)
  services = Facet::Application::Services.new(database: database, jobs: queue, cache: nil, mailer: mailer)
  accounts = AccountOperations.new(AccountsRepository.new(database), services)

  ['a..b@example.org', 'café@example.org'].each do |email|
    assert_equal 'Enter a valid email address.', accounts.signup(email, 'correct horse').error
  end
  assert_equal [], database.execute('SELECT id FROM authors')
  assert_equal [], database.execute('SELECT id FROM facet_jobs')
ensure
  database&.close
end

test 'signup keeps its address format when welcome mail is disabled' do
  database = Facet::SQLite.open(':memory:')
  database.execute_batch(File.read(File.expand_path('../../migrations/002_accounts.sql', __dir__)))
  database.execute_batch(File.read(File.expand_path('../../migrations/005_background_jobs.sql', __dir__)))
  queue = Facet::Jobs::Queue.new(database, { 'authors.welcome' => Object.new })
  accounts = AccountOperations.new(AccountsRepository.new(database),
                                   Facet::Application::Services.new(database: database, jobs: queue, cache: nil,
                                                                    mailer: nil))
  emails = ['a..b@example.org', 'café@example.org']
  emails.each do |email|
    assert_equal '', accounts.signup(email, 'correct horse').error
  end
  assert_equal emails.map { |email| [email] }, database.execute('SELECT email FROM authors ORDER BY id')
  assert_equal [], database.execute('SELECT id FROM facet_jobs')
ensure
  database&.close
end
