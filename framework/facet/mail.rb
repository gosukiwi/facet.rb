require 'securerandom'

module Facet
  module Mail
    class Message
      attr_reader :from, :to, :subject, :text, :html, :message_id

      DOT_ATOM = %r{\A[A-Za-z0-9!\#$%&'*+\-/=?^_`{|}~]+(?:\.[A-Za-z0-9!\#$%&'*+\-/=?^_`{|}~]+)*\z}
      DOMAIN_LABEL = '[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
      DOMAIN_NAME = /\A#{DOMAIN_LABEL}(?:\.#{DOMAIN_LABEL})*\z/

      def self.valid_address?(value)
        return false unless value.is_a?(String) && value.ascii_only? && value.bytesize <= 254

        local, _, domain = value.partition('@')
        local.bytesize <= 64 && local.match?(DOT_ATOM) && domain.match?(DOMAIN_NAME)
      end

      def initialize(from:, to:, subject:, text:, html: nil, message_id: nil)
        @from = address(from, 'from')
        recipients = to.is_a?(String) ? [to] : to
        unless recipients.is_a?(Array) && !recipients.empty?
          raise ArgumentError, 'to must contain at least one email address'
        end

        @to = recipients.map { |recipient| address(recipient, 'to') }.freeze
        @subject = utf8(subject, 'subject')
        if @subject.match?(/[[:cntrl:]\u2028\u2029]/)
          raise ArgumentError, 'subject must not contain control characters or line breaks'
        end

        @text = utf8(text, 'text')
        @html = utf8(html, 'html') unless html.nil?

        @message_id = if message_id.nil?
                        "<#{SecureRandom.hex(16)}@#{@from.split('@', 2).last}>".freeze
                      else
                        supplied_message_id(message_id)
                      end
        @date = Time.now.utc.strftime('%a, %d %b %Y %H:%M:%S +0000').freeze
        @boundary = "facet-#{SecureRandom.hex(16)}".freeze unless @html.nil?
        freeze
      end

      def to_eml
        headers = [
          "Date: #{@date}",
          "From: #{@from}",
          "To: #{@to.join(",\r\n ")}",
          "Subject: #{encoded_subject}",
          "Message-ID: #{@message_id}",
          'MIME-Version: 1.0'
        ].join("\r\n") + "\r\n"

        if @html.nil?
          headers + text_part('plain', @text)
        else
          headers + "Content-Type: multipart/alternative;\r\n boundary=\"#{@boundary}\"\r\n\r\n" +
            "--#{@boundary}\r\n" + text_part('plain', @text) +
            "--#{@boundary}\r\n" + text_part('html', @html) +
            "--#{@boundary}--\r\n"
        end
      end

      private

      def address(value, field)
        raise ArgumentError, "#{field} must be an ASCII email address" unless Message.valid_address?(value)

        value.dup.freeze
      end

      def supplied_message_id(value)
        if value.is_a?(String) && value.ascii_only? && value.start_with?('<') && value.end_with?('>')
          local, _, domain = value[1...-1].partition('@')
          return value.dup.freeze if value.bytesize <= 986 && local.match?(DOT_ATOM) && domain.match?(DOMAIN_NAME)
        end
        raise ArgumentError, 'message_id must have the form <local@domain>'
      end

      def utf8(value, field)
        raise ArgumentError, "#{field} must be a valid UTF-8 string" unless value.is_a?(String) && value.valid_encoding?

        value.encode(Encoding::UTF_8).freeze
      rescue EncodingError
        raise ArgumentError, "#{field} must be a valid UTF-8 string"
      end

      def encoded_subject
        if @subject.ascii_only? && @subject.bytesize <= 69 && @subject.strip == @subject && !@subject.include?('=?')
          return @subject
        end

        # A 42-byte chunk leaves space for the header name, encoding marker, and padding.
        words = []
        chunk = +''
        @subject.each_char do |character|
          if chunk.bytesize + character.bytesize > 42
            words << encoded_word(chunk)
            chunk = +''
          end
          chunk << character
        end
        words << encoded_word(chunk)
        words.join("\r\n ")
      end

      def encoded_word(chunk)
        "=?UTF-8?B?#{[chunk].pack('m0')}?="
      end

      def text_part(type, content)
        canonical = content.gsub(/\r\n|\r|\n/, "\r\n")
        body = [canonical].pack('m57').gsub("\n", "\r\n")
        body = "\r\n" if body.empty?
        "Content-Type: text/#{type}; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" + body
      end
    end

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

    class FileDelivery
      def initialize(directory)
        @directory = File.expand_path(directory)
      end

      def deliver(message)
        eml = message.to_eml
        begin
          path = File.join(@directory, "facet-mail-#{SecureRandom.hex(16)}.eml")
          created = false
          File.open(path, 'wbx', 0o600) do |file|
            created = true
            unless file.write(eml) == eml.bytesize && file.size == eml.bytesize
              raise IOError, 'incomplete mail preview write'
            end
          end
        rescue Errno::EEXIST
          retry
        rescue SystemCallError, IOError
          File.unlink(path) if created
          raise
        end
        path
      end
    end
  end
end
