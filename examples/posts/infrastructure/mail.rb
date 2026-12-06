# Spinel needs the SMTP class definitions and aliases during startup.
require "facet/mail/smtp" if RUBY_ENGINE == "spinel"

module Infrastructure
  module Mail
    class LazyMailer
      def initialize(mode)
        @mode = mode
        @mailer = nil
      end

      def deliver(to:, subject:, text:, html: nil, message_id: nil)
        @mailer ||= Facet::Mail::Mailer.new(from: Mail.sender, delivery: Mail.build(@mode))
        @mailer.deliver(to: to, subject: subject, text: text, html: html, message_id: message_id)
      end
    end

    def self.mailer
      mode = ENV["POSTS_MAIL_MODE"]
      case mode
      when nil, "off"
        nil
      when "preview", "smtp"
        LazyMailer.new(mode)
      else
        raise ArgumentError, "POSTS_MAIL_MODE must be off, preview, or smtp"
      end
    end

    def self.sender
      from = ENV.fetch("POSTS_MAIL_FROM")
      unless Facet::Mail::Message.valid_address?(from)
        raise ArgumentError, "POSTS_MAIL_FROM must be a bare ASCII email address"
      end
      from
    end

    def self.build(mode)
      if mode == "preview"
        directory = ENV.fetch("POSTS_MAIL_PREVIEW_DIR")
        raise ArgumentError, "POSTS_MAIL_PREVIEW_DIR must name a directory" if directory.empty?
        Facet::Mail::FileDelivery.new(directory)
      else
        require "facet/mail/smtp" unless RUBY_ENGINE == "spinel"
        Facet::Mail::SMTPDelivery.from_env(prefix: "POSTS_SMTP_")
      end
    end
  end
end
