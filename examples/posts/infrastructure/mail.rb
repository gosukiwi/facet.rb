# Spinel needs the SMTP class definitions and aliases during startup.
require "facet/mail/smtp" if RUBY_ENGINE == "spinel"
require_relative "../config/environment"

module Infrastructure
  module Mail
    class LazyMailer
      def initialize(mode, environment)
        @mode = mode
        @environment = environment
        @mailer = nil
      end

      def deliver(to:, subject:, text:, html: nil, message_id: nil)
        @mailer ||= Facet::Mail::Mailer.new(from: @environment.mail_from, delivery: Mail.build(@mode, @environment))
        @mailer.deliver(to: to, subject: subject, text: text, html: html, message_id: message_id)
      end
    end

    def self.mailer(environment = Posts::Environment.new)
      mode = environment.mail_mode
      LazyMailer.new(mode, environment) if mode
    end

    def self.build(mode, environment)
      if mode == "preview"
        Facet::Mail::FileDelivery.new(environment.mail_preview_dir)
      else
        require "facet/mail/smtp" unless RUBY_ENGINE == "spinel"
        Facet::Mail::SMTPDelivery.from_env(prefix: "POSTS_SMTP_", env: environment.variables)
      end
    end
  end
end
