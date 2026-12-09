# frozen_string_literal: true

require 'openssl'
require 'socket'
require 'tmpdir'

# Provides a local TLS relay and its trust certificate for the SMTP integration test.
module PostsSMTPRelay
  private

  def with_smtp_relay
    context = smtp_context
    Dir.mktmpdir('posts-smtp') do |directory|
      ca_file = File.join(directory, 'ca.pem')
      File.write(ca_file, context.cert.to_pem)
      TCPServer.open('127.0.0.1', 0) do |listener|
        yield OpenSSL::SSL::SSLServer.new(listener, context), listener.addr[1], ca_file
      end
    end
  end

  def smtp_context
    key = OpenSSL::PKey::EC.generate('prime256v1')
    context = OpenSSL::SSL::SSLContext.new
    context.cert = smtp_certificate(key)
    context.key = key
    context
  end

  def smtp_certificate(key)
    certificate = OpenSSL::X509::Certificate.new
    initialize_certificate(certificate, key)
    extensions = OpenSSL::X509::ExtensionFactory.new
    certificate.add_extension(extensions.create_extension('basicConstraints', 'CA:TRUE', true))
    certificate.add_extension(extensions.create_extension('subjectAltName', 'IP:127.0.0.1'))
    certificate.sign(key, OpenSSL::Digest.new('SHA256'))
    certificate
  end

  def initialize_certificate(certificate, key)
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse('/CN=Posts SMTP test')
    certificate.public_key = key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 3600
  end
end
