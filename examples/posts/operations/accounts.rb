require "openssl"
require "securerandom"

class AuthenticationResult
  attr_reader :token, :error

  def initialize(token, error)
    @token = token
    @error = error
  end
end

class AccountOperations
  SESSION_LIFETIME = 60 * 60 * 24 * 14

  def initialize(repository)
    @repository = repository
  end

  def signup(email, password, previous)
    email = email.strip.downcase
    unless email.bytesize <= 254 && email.match?(/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/)
      return AuthenticationResult.new("", "Enter a valid email address.")
    end
    unless password.length >= 8 && password.bytesize <= 1024
      return AuthenticationResult.new("", "Use at least 8 characters and at most 1024 bytes for your password.")
    end
    salt = SecureRandom.hex(16)
    token = SecureRandom.hex(32)
    now = Time.now.to_i
    id = @repository.register(email, salt, password_hash(password, salt), fingerprint(token), fingerprint(previous), now + SESSION_LIFETIME, now)
    return AuthenticationResult.new("", "That email address already has an account.") if id == 0

    AuthenticationResult.new(token, "")
  end

  def login(email, password, previous)
    row = @repository.credentials(email.strip.downcase)
    if row.nil? || password.bytesize > 1024 || !OpenSSL.fixed_length_secure_compare(password_hash(password, row[1].to_s), row[2].to_s)
      return AuthenticationResult.new("", "Invalid email or password.")
    end
    token = SecureRandom.hex(32)
    now = Time.now.to_i
    @repository.rotate(row[0].to_i, fingerprint(token), fingerprint(previous), now + SESSION_LIFETIME, now)
    AuthenticationResult.new(token, "")
  end

  def author_id(token)
    return 0 unless token.match?(/\A[0-9a-f]{64}\z/)
    @repository.author_id(fingerprint(token), Time.now.to_i)
  end

  def logout(token)
    @repository.revoke(fingerprint(token))
  end

  private

  def password_hash(password, salt)
    OpenSSL::KDF.pbkdf2_hmac(password, salt: salt, iterations: 600_000, length: 32, hash: "SHA256").unpack1("H*")
  end

  def fingerprint(token)
    OpenSSL::Digest.hexdigest("SHA256", token)
  end
end
