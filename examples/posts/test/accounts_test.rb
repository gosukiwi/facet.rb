require "minitest/autorun"
require "sqlite3"
require_relative "../application"

class AccountsTest < Minitest::Test
  def setup
    @database = SQLite3::Database.new(":memory:")
    @database.execute_batch(File.read(File.expand_path("../migrations/002_accounts.sql", __dir__)))
    @accounts = AccountOperations.new(AccountsRepository.new(@database))
  end

  def test_signup_validation_and_password_storage
    assert_match(/email/i, @accounts.signup("invalid", "correct horse").error)
    assert_match(/password/i, @accounts.signup("one@example.org", "short").error)
    first = @accounts.signup(" One@example.org ", "correct horse")
    assert_empty first.error
    assert_match(/already/i, @accounts.signup("ONE@example.org", "correct horse").error)
    second = @accounts.signup("two@example.org", "correct horse")
    assert_empty second.error
    assert_operator first.author_id, :>, 0
    refute_equal first.author_id, second.author_id
    hashes = @database.execute("SELECT salt, password_hash FROM authors")
    assert_equal 2, hashes.map(&:first).uniq.size
    assert_equal 2, hashes.map(&:last).uniq.size
    assert hashes.all? { |_, hash| hash.match?(/\A[0-9a-f]{64}\z/) }
  end

  def test_login_returns_author_id
    first = @accounts.signup("one@example.org", "correct horse")
    assert_match(/invalid/i, @accounts.login("one@example.org", "wrong").error)
    login = @accounts.login("ONE@example.org", "correct horse")
    assert_empty login.error
    assert_equal first.author_id, login.author_id
  end

  def test_enabled_welcome_mail_requires_a_bare_sender_address
    config = {"POSTS_WELCOME_MAIL" => "preview", "POSTS_WELCOME_PREVIEW_DIR" => __dir__,
              "POSTS_WELCOME_FROM" => "Posts <posts@example.org>"}
    previous = config.keys.to_h { |key| [key, ENV[key]] }
    ENV.update(config)

    error = assert_raises(ArgumentError) { Application.operations_for_database(@database) }
    assert_equal "POSTS_WELCOME_FROM must be a bare ASCII email address", error.message
  ensure
    ENV.update(previous)
  end
end
