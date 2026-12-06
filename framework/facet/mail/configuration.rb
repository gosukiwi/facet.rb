# frozen_string_literal: false

require_relative '../environment'
require_relative '../mail'
# Spinel needs SMTP definitions and aliases during startup.
require 'facet/mail/smtp' if RUBY_ENGINE == 'spinel'

module Facet
  # Builds mail delivery adapters from application settings.
  module Mail
    # Initializes the mailer when the application first sends a message.
    class ConfiguredMailer
      def initialize(mode, environment, prefix, smtp_prefix)
        @mode = mode
        @environment = environment
        @prefix = prefix
        @smtp_prefix = smtp_prefix
        @mailer = nil
      end

      def deliver(to:, subject:, text:, html: nil, message_id: nil)
        @mailer ||= Mailer.new(from: sender, delivery: delivery)
        @mailer.deliver(to: to, subject: subject, text: text, html: html, message_id: message_id)
      end

      private

      def sender
        key = "#{@prefix}FROM"
        from = @environment.fetch(key)
        raise ArgumentError, "#{key} must be a bare ASCII email address" unless Message.valid_address?(from)

        from
      end

      def delivery
        if @mode == 'preview'
          key = "#{@prefix}PREVIEW_DIR"
          directory = @environment.fetch(key)
          raise ArgumentError, "#{key} must name a directory" if directory.empty?

          FileDelivery.new(directory)
        else
          require 'facet/mail/smtp' unless RUBY_ENGINE == 'spinel'
          SMTPDelivery.from_env(prefix: @smtp_prefix, env: @environment)
        end
      end
    end

    def self.from_env(environment: Facet::Environment.new, prefix: 'FACET_MAIL_', smtp_prefix: 'SMTP_')
      mode = environment["#{prefix}MODE"]
      case mode
      when nil, 'off' then nil
      when 'preview', 'smtp' then ConfiguredMailer.new(mode, environment, prefix, smtp_prefix)
      else raise ArgumentError, "#{prefix}MODE must be off, preview, or smtp"
      end
    end
  end
end
