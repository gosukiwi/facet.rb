# frozen_string_literal: false

require 'minitest/autorun'
require 'sqlite3'
require 'tmpdir'
require_relative '../application'

class AccountsTest < Minitest::Test
  def setup
    @database = SQLite3::Database.new(':memory:')
    @database.execute_batch(File.read(File.expand_path('../migrations/002_accounts.sql', __dir__)))
    @accounts = AccountOperations.new(AccountsRepository.new(@database),
                                      Facet::Application::Services.new(database: @database, jobs: nil, cache: nil,
                                                                       mailer: nil))
  end

  def test_signup_validates_and_normalizes_email_and_password
    assert_match(/email/i, @accounts.signup('invalid', 'correct horse').error)
    assert_match(/password/i, @accounts.signup('one@example.org', 'short').error)
    first = @accounts.signup(' One@example.org ', 'correct horse')
    assert_empty first.error
    assert_match(/already/i, @accounts.signup('ONE@example.org', 'correct horse').error)
  end

  def test_signup_stores_distinct_salts_and_password_hashes
    first = @accounts.signup('one@example.org', 'correct horse')
    second = @accounts.signup('two@example.org', 'correct horse')
    assert_empty second.error
    assert_operator first.author_id, :>, 0
    refute_equal first.author_id, second.author_id
    assert_distinct_hashed_passwords
  end

  def test_login_returns_author_id
    first = @accounts.signup('one@example.org', 'correct horse')
    assert_match(/invalid/i, @accounts.login('one@example.org', 'wrong').error)
    login = @accounts.login('ONE@example.org', 'correct horse')
    assert_empty login.error
    assert_equal first.author_id, login.author_id
  end

  def test_builder_enables_welcome_queue_without_delivery_settings
    config = { 'FACET_DATABASE' => ':memory:', 'POSTS_MAIL_MODE' => 'preview',
               'POSTS_MAIL_FROM' => nil, 'POSTS_MAIL_PREVIEW_DIR' => nil }
    previous = config.keys.to_h { |key| [key, ENV[key]] }
    ENV.update(config)
    operations = Application.operations(__dir__, [])
    assert_instance_of AccountOperations, operations.accounts
  ensure
    ENV.update(previous)
  end

  def test_lazy_mailer_reuses_its_delivery_after_first_send
    Dir.mktmpdir do |directory|
      with_mail_preview(directory, 'posts@example.org') do
        mailer = Facet::Mail.from_env(prefix: 'POSTS_MAIL_', smtp_prefix: 'POSTS_SMTP_')
        mailer.deliver(to: 'reader@example.org', subject: 'First', text: 'Hello')
        ENV.update('POSTS_MAIL_FROM' => nil, 'POSTS_MAIL_PREVIEW_DIR' => nil)
        mailer.deliver(to: 'reader@example.org', subject: 'Second', text: 'Hello')
        assert_equal 2, Dir.children(directory).length
      end
    end
  end

  def test_disabled_mail_rejects_queued_welcome_mail
    config = { 'FACET_DATABASE' => ':memory:', 'POSTS_MAIL_MODE' => 'off' }
    previous = config.keys.to_h { |key| [key, ENV[key]] }
    ENV.update(config)
    operations = Application.operations(__dir__, [])
    error = assert_raises(RuntimeError) { operations.accounts.send_welcome_mail(1, 'id') }
    assert_equal 'Welcome mail delivery is disabled', error.message
  ensure
    ENV.update(previous)
  end

  def test_enabled_welcome_mail_requires_a_bare_sender_address
    with_mail_preview(__dir__, 'Posts <posts@example.org>') do
      mailer = Facet::Mail.from_env(prefix: 'POSTS_MAIL_', smtp_prefix: 'POSTS_SMTP_')
      services = Facet::Application::Services.new(database: @database, jobs: nil, cache: nil, mailer: mailer)
      accounts = AccountOperations.new(AccountsRepository.new(@database), services)
      author = accounts.signup('reader@example.org', 'correct horse')
      with_welcome_template do
        error = assert_raises(ArgumentError) { accounts.send_welcome_mail(author.author_id, '<id@example.org>') }
        assert_equal 'POSTS_MAIL_FROM must be a bare ASCII email address', error.message
      end
    end
  end

  private

  def assert_distinct_hashed_passwords
    hashes = @database.execute('SELECT salt, password_hash FROM authors')
    assert_equal 2, hashes.map(&:first).uniq.size
    assert_equal 2, hashes.map(&:last).uniq.size
    assert(hashes.all? { |_, hash| hash.match?(/\A[0-9a-f]{64}\z/) })
  end

  def with_mail_preview(directory, sender)
    config = { 'POSTS_MAIL_MODE' => 'preview', 'POSTS_MAIL_PREVIEW_DIR' => directory, 'POSTS_MAIL_FROM' => sender }
    previous = config.keys.to_h { |key| [key, ENV[key]] }
    ENV.update(config)
    yield
  ensure
    ENV.update(previous)
  end

  def with_welcome_template
    template = Module.new { def self.render = Struct.new(:markup).new('<p>Welcome</p>') }
    Object.const_set(:WelcomeMail, template)
    yield
  ensure
    Object.send(:remove_const, :WelcomeMail) if defined?(WelcomeMail)
  end
end
