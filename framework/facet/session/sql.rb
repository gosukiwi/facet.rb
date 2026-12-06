# frozen_string_literal: true

require 'json'
require_relative '../../session'

module Facet
  class Session
    # Stores author sessions in the application database.
    class SQLStore
      def initialize(database)
        @db = database
      end

      def load(digest)
        row = @db.execute('SELECT data, expires_at FROM sessions WHERE token_hash = $1', [digest]).first
        row && { 'data' => JSON.parse(row[0]), 'expires_at' => row[1].to_i }
      end

      def replace(old_digest, new_digest, data, expires_at)
        @db.transaction do
          delete(old_digest) if old_digest
          @db.execute('DELETE FROM sessions WHERE expires_at <= $1', [Time.now.to_i])
          @db.execute('INSERT INTO sessions (token_hash, data, expires_at) VALUES ($1, $2, $3)',
                      [new_digest, JSON.generate(data), expires_at])
        end
      end

      def update_if_active(digest, changes, now)
        change_if_active(digest, now) do |data|
          changes.each { |key, (present, value)| present ? data[key] = value : data.delete(key) }
          true
        end
        nil
      end

      def delete_value_if_active(digest, key, expected, now)
        change_if_active(digest, now) do |data|
          next false unless data.key?(key) && data[key] == expected

          data.delete(key)
          true
        end
      end

      def delete(digest)
        @db.execute('DELETE FROM sessions WHERE token_hash = $1', [digest])
      end

      private

      def change_if_active(digest, now)
        loop do
          row = @db.execute('SELECT data, expires_at FROM sessions WHERE token_hash = $1 AND expires_at > $2',
                            [digest, now]).first
          return false unless row

          data = JSON.parse(row[0])
          return false unless yield(data)

          return true if replace_if_unchanged(digest, now, row, data)
        end
      end

      def replace_if_unchanged(digest, now, previous, data)
        @db.execute(
          'UPDATE sessions SET data = $1 WHERE token_hash = $2 AND data = $3 ' \
          'AND expires_at = $4 AND expires_at > $5 RETURNING token_hash', [
            JSON.generate(data), digest, previous[0], previous[1], now
          ]
        ).first
      end
    end
  end
end
