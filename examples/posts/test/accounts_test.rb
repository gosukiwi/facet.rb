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
    assert_match(/email/i, @accounts.signup("invalid", "correct horse", "").error)
    assert_match(/password/i, @accounts.signup("one@example.org", "short", "").error)
    first = @accounts.signup(" One@example.org ", "correct horse", "")
    assert_empty first.error
    assert_match(/already/i, @accounts.signup("ONE@example.org", "correct horse", "").error)
    second = @accounts.signup("two@example.org", "correct horse", "")
    assert_empty second.error
    assert_operator @accounts.author_id(first.token), :>, 0
    refute_equal @accounts.author_id(first.token), @accounts.author_id(second.token)
    hashes = @database.execute("SELECT salt, password_hash FROM authors")
    assert_equal 2, hashes.map(&:first).uniq.size
    assert_equal 2, hashes.map(&:last).uniq.size
    assert hashes.all? { |_, hash| hash.match?(/\A[0-9a-f]{64}\z/) }
  end

  def test_rotation_logout_and_expiry
    first = @accounts.signup("one@example.org", "correct horse", "")
    assert_match(/invalid/i, @accounts.login("one@example.org", "wrong", first.token).error)
    id = @accounts.author_id(first.token)
    login = @accounts.login("ONE@example.org", "correct horse", first.token)
    assert_empty login.error
    assert_equal id, @accounts.author_id(login.token)
    assert_equal 0, @accounts.author_id(first.token)
    refute_includes @database.execute("SELECT token_hash FROM sessions").flatten, login.token
    @database.execute("UPDATE sessions SET expires_at = 1")
    assert_equal 0, @accounts.author_id(login.token)
    fresh = @accounts.login("one@example.org", "correct horse", "")
    @accounts.logout(fresh.token)
    assert_equal 0, @accounts.author_id(fresh.token)
  end
end
