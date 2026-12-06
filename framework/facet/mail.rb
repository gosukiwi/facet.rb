# frozen_string_literal: false

require 'securerandom'
require_relative 'mail/subject_encoding'

module Facet
  module Mail
    # Validates email fields and serializes a message for delivery.
    class Message
      attr_reader :from, :to, :subject, :text, :html, :message_id

      DOT_ATOM = %r{\A[A-Za-z0-9!\#$%&'*+\-/=?^_`{|}~]+(?:\.[A-Za-z0-9!\#$%&'*+\-/=?^_`{|}~]+)*\z}
      DOMAIN_LABEL = '[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?'.freeze
      DOMAIN_NAME = /\A#{DOMAIN_LABEL}(?:\.#{DOMAIN_LABEL})*\z/

      def self.valid_address?(value)
        return false unless value.is_a?(String) && value.ascii_only? && value.bytesize <= 254

        local, _, domain = value.partition('@')
        local.bytesize <= 64 && local.match?(DOT_ATOM) && domain.match?(DOMAIN_NAME)
      end

      def initialize(from:, to:, subject:, text:, **options)
        @from = address(from, 'from')
        @to = recipient_list(to)
        @subject = validated_subject(subject)
        @text = utf8(text, 'text')
        assign_mime_options(options)
        @date = Time.now.utc.strftime('%a, %d %b %Y %H:%M:%S +0000').freeze
        @boundary = "facet-#{SecureRandom.hex(16)}".freeze unless @html.nil?
        freeze
      end

      def to_eml
        body = @html.nil? ? text_part('plain', @text) : multipart_body
        "#{message_headers}\r\n#{body}"
      end

      private

      def assign_mime_options(options)
        unknown = options.keys - %i[html message_id]
        raise ArgumentError, "Unknown mail option: #{unknown.first}" unless unknown.empty?

        html = options[:html]
        @html = utf8(html, 'html') unless html.nil?
        message_id = options[:message_id]
        @message_id = message_id.nil? ? generate_message_id : supplied_message_id(message_id)
      end

      def generate_message_id
        "<#{SecureRandom.hex(16)}@#{@from.split('@', 2).last}>".freeze
      end

      def recipient_list(to)
        recipients = to.is_a?(String) ? [to] : to
        unless recipients.is_a?(Array) && !recipients.empty?
          raise ArgumentError, 'to must contain at least one email address'
        end

        recipients.map { |recipient| address(recipient, 'to') }.freeze
      end

      def validated_subject(subject)
        value = utf8(subject, 'subject')
        if value.match?(/[[:cntrl:]\u2028\u2029]/)
          raise ArgumentError, 'subject must not contain control characters or line breaks'
        end

        value
      end

      def message_headers
        [
          "Date: #{@date}",
          "From: #{@from}",
          "To: #{@to.join(",\r\n ")}",
          "Subject: #{SubjectEncoding.encode(@subject)}",
          "Message-ID: #{@message_id}",
          'MIME-Version: 1.0'
        ].join("\r\n")
      end

      def multipart_body
        "Content-Type: multipart/alternative;\r\n boundary=\"#{@boundary}\"\r\n\r\n" \
          "--#{@boundary}\r\n#{text_part('plain', @text)}" \
          "--#{@boundary}\r\n#{text_part('html', @html)}" \
          "--#{@boundary}--\r\n"
      end

      def address(value, field)
        raise ArgumentError, "#{field} must be an ASCII email address" unless Message.valid_address?(value)

        value.dup.freeze
      end

      def supplied_message_id(value)
        if message_id_format?(value)
          local, _, domain = value[1...-1].partition('@')
          return value.dup.freeze if local.match?(DOT_ATOM) && domain.match?(DOMAIN_NAME)
        end
        raise ArgumentError, 'message_id must have the form <local@domain>'
      end

      def message_id_format?(value)
        value.is_a?(String) && value.ascii_only? && value.bytesize <= 986 &&
          value.start_with?('<') && value.end_with?('>')
      end

      def utf8(value, field)
        raise ArgumentError, "#{field} must be a valid UTF-8 string" unless value.is_a?(String) && value.valid_encoding?

        value.encode(Encoding::UTF_8).freeze
      rescue EncodingError
        raise ArgumentError, "#{field} must be a valid UTF-8 string"
      end

      def text_part(type, content)
        canonical = content.gsub(/\r\n|\r|\n/, "\r\n")
        body = [canonical].pack('m57').gsub("\n", "\r\n")
        body = "\r\n" if body.empty?
        "Content-Type: text/#{type}; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n#{body}"
      end
    end

    # Builds email messages and sends them through the configured delivery adapter.
    class Mailer
      def initialize(from:, delivery:)
        @from = from
        @delivery = delivery
      end

      def deliver(to:, subject:, text:, html: nil, message_id: nil)
        @delivery.deliver(Message.new(
                            from: @from, to: to, subject: subject, text: text, html: html, message_id: message_id
                          ))
      end
    end

    # Collects delivered messages in memory for inspection.
    class MemoryDelivery
      attr_reader :messages

      def initialize
        @messages = []
      end

      def deliver(message)
        @messages << message
        message
      end
    end

    # Writes delivered messages to disk.
    class FileDelivery
      def initialize(directory)
        @directory = File.expand_path(directory)
      end

      def deliver(message)
        write_preview(message.to_eml)
      end

      private

      def write_preview(eml)
        path = File.join(@directory, "facet-mail-#{SecureRandom.hex(16)}.eml")
        create_preview(path, eml)
        path
      rescue Errno::EEXIST
        retry
      end

      def create_preview(path, eml)
        created = false
        File.open(path, 'wbx', 0o600) do |file|
          created = true
          write_complete(file, eml)
        end
      rescue Errno::EEXIST
        raise
      rescue SystemCallError, IOError
        File.unlink(path) if created
        raise
      end

      def write_complete(file, eml)
        return if file.write(eml) == eml.bytesize && file.size == eml.bytesize

        raise IOError, 'incomplete mail preview write'
      end
    end
  end
end
