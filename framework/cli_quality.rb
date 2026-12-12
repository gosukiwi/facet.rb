# frozen_string_literal: true

require_relative 'facet/environment'

module Facet
  # Runs RuboCop in Facet's read-only or layout-only modes.
  module CLIQuality
    def self.run(paths, layout:, correct:, env: Environment.new)
      if File.exist?('.rubocop') && !File.directory?('.rubocop')
        abort 'Remove .rubocop; configure rules in .rubocop.yml. Facet lint and format use fixed modes.'
      end
      abort 'Paths must not start with -; use ./ for such paths' if paths.any? { |path| path.start_with?('-') }

      env.delete('RUBOCOP_OPTS')
      require 'rubocop'
      options = ['--force-exclusion']
      options.concat(['--only', 'Layout']) if layout
      options << '--autocorrect' if correct
      exit RuboCop::CLI.new.run([*options, '--', *paths])
    end
  end
end
