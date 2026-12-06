# frozen_string_literal: true

module Facet
  module Mail
    # Encodes subject lines that cannot be sent as a plain ASCII header.
    module SubjectEncoding
      def self.encode(subject)
        plain = subject.ascii_only? && subject.bytesize <= 69 && subject.strip == subject
        return subject if plain && !subject.include?('=?')

        encoded_subject_words(subject).join("\r\n ")
      end

      def self.encoded_subject_words(subject)
        # A 42-byte chunk leaves space for the header name, encoding marker, and padding.
        words = []
        chunk = +''
        subject.each_char do |character|
          if chunk.bytesize + character.bytesize > 42
            words << encoded_word(chunk)
            chunk = +''
          end
          chunk << character
        end
        words << encoded_word(chunk)
      end

      def self.encoded_word(chunk)
        "=?UTF-8?B?#{[chunk].pack('m0')}?="
      end

      private_class_method :encoded_subject_words, :encoded_word
    end
  end
end
