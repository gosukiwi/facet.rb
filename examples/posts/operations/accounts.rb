# frozen_string_literal: false

require 'openssl'
require 'securerandom'
require 'facet/mail'

# Describes the result of an authentication attempt.
class AuthenticationResult
  attr_reader :author_id, :error

  def initialize(author_id, error)
    @author_id = author_id
    @error = error
  end
end

# Registers and authenticates authors.
class AccountOperations
  def initialize(repository, jobs: nil, mailer: nil)
    @repository = repository
    @jobs = jobs
    @mailer = mailer
  end

  def signup(email, password)
    send_welcome = @jobs && @mailer
    email = email.strip.downcase
    unless email.bytesize <= 254 && email.match?(/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/) &&
           (!send_welcome || Facet::Mail::Message.valid_address?(email))
      return AuthenticationResult.new('', 'Enter a valid email address.')
    end
    unless password.length >= 8 && password.bytesize <= 1024
      return AuthenticationResult.new('', 'Use at least 8 characters and at most 1024 bytes for your password.')
    end

    salt = SecureRandom.hex(16)
    hash = password_hash(password, salt)
    id = if send_welcome
           @repository.register(email, salt, hash) do |author_id|
             @jobs.enqueue('authors.welcome', {
                             'author_id' => author_id,
                             'message_id' => "<#{SecureRandom.hex(16)}@posts.facet.invalid>"
                           })
           end
         else
           @repository.register(email, salt, hash)
         end
    return AuthenticationResult.new('', 'That email address already has an account.') if id.zero?

    AuthenticationResult.new(id, '')
  end

  def send_welcome_mail(author_id, message_id)
    raise 'Welcome mail delivery is disabled' unless @mailer

    email = @repository.email_for(author_id)
    raise KeyError, 'No author for welcome mail' unless email

    @mailer.deliver(to: email, subject: 'Welcome to Posts',
                    text: 'Welcome to Posts! Your author account is ready.',
                    html: WelcomeMail.render.markup, message_id: message_id)
  end

  def login(email, password)
    row = @repository.credentials(email.strip.downcase)
    if row.nil? || password.bytesize > 1024 || !OpenSSL.fixed_length_secure_compare(
      password_hash(password, row[1].to_s), row[2].to_s
    )
      return AuthenticationResult.new('', 'Invalid email or password.')
    end

    AuthenticationResult.new(row[0].to_i, '')
  end

  private

  def password_hash(password, salt)
    OpenSSL::KDF.pbkdf2_hmac(password, salt: salt, iterations: 600_000, length: 32, hash: 'SHA256').unpack1('H*')
  end
end
