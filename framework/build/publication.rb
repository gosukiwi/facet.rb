# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'

module Facet
  # Replaces the generated files as a group and restores the old build on failure.
  class BuildPublication
    ARTIFACTS = %w[views generated assets server.rb server].freeze

    def initialize(stage, output)
      @stage = stage
      @output = output
      @moves = []
    end

    def run
      File.open(@output) do |lock|
        raise "Could not lock build directory #{@output}" unless lock.flock(File::LOCK_EX)

        # Finish publishing or rolling back before acting on INT or TERM.
        Thread.handle_interrupt(SignalException => :never) { publish }
      end
    end

    private

    def publish
      previous = Dir.mktmpdir('.facet-previous-', File.dirname(@output))
      ARTIFACTS.each { |name| publish_artifact(name, previous) }
    rescue SystemCallError => e
      restore(previous, e)
      FileUtils.rm_rf(previous) if previous
      raise
    else
      FileUtils.rm_rf(previous)
    end

    def publish_artifact(name, previous)
      source = File.join(@stage, name)
      target = File.join(@output, name)
      move(target, File.join(previous, name)) if File.exist?(target) || File.symlink?(target)
      move(source, target) if File.exist?(source)
    end

    def move(source, target)
      File.rename(source, target)
      @moves << [target, source]
    end

    def restore(previous, error)
      @moves.reverse_each { |source, target| File.rename(source, target) }
    rescue SystemCallError => e
      raise "#{error.message}\nCould not restore prior build from #{previous}: #{e.message}"
    end
  end
end
