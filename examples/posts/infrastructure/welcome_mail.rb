# Spinel needs the SMTP class definitions and aliases during startup.
require "facet/mail/smtp" if RUBY_ENGINE == "spinel"

module Infrastructure
  module WelcomeMail
    def self.mode
      value = ENV.fetch("POSTS_WELCOME_MAIL", "off")
      raise ArgumentError, "POSTS_WELCOME_MAIL must be off, preview, or smtp" unless ["off", "preview", "smtp"].include?(value)
      value
    end

    def self.operation(accounts, mode)
      return nil if mode == "off"
      delivery = if mode == "preview"
        directory = ENV.fetch("POSTS_WELCOME_PREVIEW_DIR")
        raise ArgumentError, "POSTS_WELCOME_PREVIEW_DIR must name a directory" if directory.empty?
        Facet::Mail::FileDelivery.new(directory)
      else
        require "facet/mail/smtp" unless RUBY_ENGINE == "spinel"
        Facet::Mail::SMTPDelivery.from_env(prefix: "POSTS_SMTP_")
      end
      from = ENV.fetch("POSTS_WELCOME_FROM")
      unless Facet::Mail::Message.valid_address?(from)
        raise ArgumentError, "POSTS_WELCOME_FROM must be a bare ASCII email address"
      end
      WelcomeMailOperation.new(accounts, from: from, delivery: delivery)
    end
  end
end
