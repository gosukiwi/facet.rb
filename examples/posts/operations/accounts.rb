# frozen_string_literal: true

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
  def self.normalize_email(email)
    email.strip.downcase
  end

  def initialize(repository, services)
    @repository = repository
    @services = services
  end

  def signup(email, password)
    send_welcome = @services.jobs && @services.mailer
    email = self.class.normalize_email(email)
    error = signup_error(email, password, send_welcome)
    return AuthenticationResult.new('', error) if error

    salt = SecureRandom.hex(16)
    hash = password_hash(password, salt)
    id = register(email, salt, hash, send_welcome)
    return AuthenticationResult.new('', 'That email address already has an account.') if id.zero?

    AuthenticationResult.new(id, '')
  end

  def send_welcome_mail(author_id, message_id)
    raise 'Welcome mail delivery is disabled' unless @services.mailer

    email = @repository.email_for(author_id)
    raise KeyError, 'No author for welcome mail' unless email

    @services.mailer.deliver(to: email, subject: 'Welcome to Posts',
                             text: 'Welcome to Posts! Your author account is ready.',
                             html: WelcomeMail.render.markup, message_id: message_id)
  end

  def login(email, password)
    row = @repository.credentials(self.class.normalize_email(email))
    if row.nil? || password.bytesize > 1024 || !OpenSSL.fixed_length_secure_compare(
      password_hash(password, row[1].to_s), row[2].to_s
    )
      return AuthenticationResult.new('', 'Invalid email or password.')
    end

    AuthenticationResult.new(row[0].to_i, '')
  end

  private

  def signup_error(email, password, send_welcome)
    valid_email = email.bytesize <= 254 && email.match?(/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/)
    valid_email &&= Facet::Mail::Message.valid_address?(email) if send_welcome
    return 'Enter a valid email address.' unless valid_email
    return if password.length >= 8 && password.bytesize <= 1024

    'Use at least 8 characters and at most 1024 bytes for your password.'
  end

  def register(email, salt, hash, send_welcome)
    return @repository.register(email, salt, hash) unless send_welcome

    @repository.register(email, salt, hash) do |author_id|
      @services.jobs.enqueue('authors.welcome', {
                               'author_id' => author_id,
                               'message_id' => "<#{SecureRandom.hex(16)}@posts.facet.invalid>"
                             })
    end
  end

  def password_hash(password, salt)
    OpenSSL::KDF.pbkdf2_hmac(password, salt: salt, iterations: 600_000, length: 32, hash: 'SHA256').unpack1('H*')
  end
end
