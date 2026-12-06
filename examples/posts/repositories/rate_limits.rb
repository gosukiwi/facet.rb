# frozen_string_literal: true

# Stores fixed-window rate limits shared by all application processes.
class PostsRateLimitStore
  def initialize(database, clock: -> { (Time.now.to_f * 1000).to_i })
    @db = database
    @clock = clock
  end

  def consume(policy, key, limit, window)
    prune(@clock.call)
    @db.transaction do
      loop do
        now = @clock.call
        break nil if increment(policy, key, limit, window, now)

        row = @db.execute('SELECT expires_at FROM rate_limits WHERE policy = $1 AND key = $2', [policy, key]).first
        remaining = row[0].to_i - @clock.call
        break (remaining + 999) / 1000 if remaining.positive?
      end
    end
  end

  private

  def increment(policy, key, limit, window, now)
    @db.execute(<<~SQL, [policy, key, now + (window * 1000), now, limit]).first
      INSERT INTO rate_limits (policy, key, count, expires_at)
      VALUES ($1, $2, 1, $3)
      ON CONFLICT (policy, key) DO UPDATE SET
        count = CASE WHEN rate_limits.expires_at <= $4 THEN 1 ELSE rate_limits.count + 1 END,
        expires_at = CASE WHEN rate_limits.expires_at <= $4 THEN $3 ELSE rate_limits.expires_at END
      WHERE rate_limits.expires_at <= $4 OR rate_limits.count < $5
      RETURNING expires_at
    SQL
  end

  def prune(now)
    @db.execute(<<~SQL, [now])
      DELETE FROM rate_limits WHERE expires_at <= $1 AND (policy, key) IN (
        SELECT policy, key FROM rate_limits WHERE expires_at <= $1 ORDER BY expires_at LIMIT 100
      )
    SQL
  end
end
