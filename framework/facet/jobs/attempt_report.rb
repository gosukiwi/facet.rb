# frozen_string_literal: true

module Facet
  module Jobs
    # Reports the result of one job execution or expired lease recovery.
    class AttemptReport
      OUTCOME_LEVELS = { 'succeeded' => :debug, 'retry' => :warn, 'failed' => :error }.freeze

      def initialize(id, name, attempt)
        @id = id
        @name = name
        @attempt = attempt
        @started_at = nil
      end

      def start
        @started_at = clock
      end

      def emit(outcome, error: nil, reason: nil)
        duration = (clock - @started_at) * 1000 if @started_at
        fields = { 'job_id' => @id, 'job_name' => @name, 'attempt' => @attempt,
                   'outcome' => outcome, 'duration_ms' => duration }
        fields['exception_class'] = Reporting.exception_class(error) if error
        fields['failure_reason'] = reason if reason
        reporting = Reporting.config
        reporting.emit(OUTCOME_LEVELS.fetch(outcome), 'job', fields)
        reporting.report(error, fields.merge('event' => 'job')) if outcome == 'failed'
      end

      private

      def clock
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
