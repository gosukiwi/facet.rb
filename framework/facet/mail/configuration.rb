# frozen_string_literal: true

require_relative '../environment'
require_relative '../mail'
# Spinel needs SMTP definitions and aliases during startup.
require 'facet/mail/smtp' if RUBY_ENGINE == 'spinel'

module Facet
  # Builds mail delivery adapters from application settings.
  module Mail
    # Initializes the mailer when the application first sends a message.
    class ConfiguredMailer
      def initialize(mode, environment, from, preview_dir)
        @mode = mode
        @environment = environment
        @from = from
        @preview_dir = preview_dir
        @mailer = nil
      end

      def deliver(to:, subject:, text:, html: nil, message_id: nil)
        @mailer ||= Mailer.new(from: sender, delivery: delivery)
        @mailer.deliver(to: to, subject: subject, text: text, html: html, message_id: message_id)
      end

      private

      def sender
        from = @environment.fetch('FACET_MAIL_FROM', @from)
        raise ArgumentError, 'FACET_MAIL_FROM must be a bare ASCII email address' unless Message.valid_address?(from)

        from
      end

      def delivery
        if @mode == :preview
          directory = @environment.fetch('FACET_MAIL_PREVIEW_DIR', @preview_dir || 'tmp/mail')
          raise ArgumentError, 'FACET_MAIL_PREVIEW_DIR must name a directory' if directory.empty?

          FileDelivery.new(directory)
        else
          require 'facet/mail/smtp' unless RUBY_ENGINE == 'spinel'
          SMTPDelivery.from_env(env: @environment)
        end
      end
    end

    def self.configure(mode:, from: nil, preview_dir: nil, environment: Facet::Environment.new)
      case mode
      when :off then nil
      when :preview, :smtp then ConfiguredMailer.new(mode, environment, from, preview_dir)
      else raise ArgumentError, 'mail mode must be :off, :preview, or :smtp'
      end
    end
  end
end
