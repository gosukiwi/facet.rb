# frozen_string_literal: true

require 'fileutils'
require 'open3'

require_relative 'facet/environment'

module Facet
  # Configures a starter app's local Git hooks and runtime.
  class StarterSetup
    RUNTIME = File.realpath(__dir__)

    def initialize(directory, output, env: Environment.new)
      @directory = directory
      @output = output
      @env = env
    end

    def run(fresh: false)
      validate_app
      validate_runtime
      prepare_git(fresh: fresh)
      runtime = File.join(@directory, '.facet', 'runtime')
      FileUtils.mkdir_p(File.dirname(runtime))
      File.symlink(RUNTIME, runtime) unless File.symlink?(runtime)
      @output.puts 'Facet runtime and Git hooks are ready.'
    end

    private

    def validate_app
      return if File.file?(File.join(@directory, '.facet-starter')) && File.file?(File.join(@directory, 'spin.toml'))

      raise 'Run facet start from a starter app root.'
    end

    def validate_runtime
      parent = File.join(@directory, '.facet')
      if File.symlink?(parent) || (File.exist?(parent) && !File.directory?(parent))
        raise "Conflicting runtime path: #{parent}"
      end

      validate_runtime_link(File.join(parent, 'runtime'))
    end

    def validate_runtime_link(runtime)
      return unless File.exist?(runtime) || File.symlink?(runtime)
      return if File.symlink?(runtime) && File.exist?(runtime) && File.realpath(runtime) == RUNTIME

      raise "Conflicting runtime path: #{runtime}"
    end

    def prepare_git(fresh:)
      git_dir = File.join(@directory, '.git')
      run_git('init', '--quiet') unless File.exist?(git_dir) || File.symlink?(git_dir)
      root, status = Open3.capture2(git_environment, 'git', 'rev-parse', '--show-toplevel',
                                    chdir: @directory, err: File::NULL)
      unless status.success? && File.realpath(root.strip) == File.realpath(@directory)
        raise 'App root must be its own Git repository.'
      end

      run_git('config', '--local', 'core.hooksPath', '.githooks') if fresh
      configure_hooks
    end

    def configure_hooks
      check_hooks('--local', '--includes')
      configured = check_hooks('--includes')
      run_git('config', '--local', 'core.hooksPath', '.githooks') unless configured
    end

    def check_hooks(*scope)
      hooks, status = Open3.capture2(git_environment, 'git', 'config', *scope, '--null', '--get', 'core.hooksPath',
                                     chdir: @directory)
      raise 'Unable to read core.hooksPath.' unless status.success? || status.exitstatus == 1

      hooks = hooks.delete_suffix("\0")
      raise "Conflicting core.hooksPath: #{hooks.inspect}" if status.success? && hooks != '.githooks'

      status.success?
    end

    def git_environment
      @env.keys.grep(/\AGIT_/)
          .reject { |key| %w[GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_NOSYSTEM].include?(key) }
          .to_h { |key| [key, nil] }
    end

    def run_git(*args)
      raise "Git failed: #{args.join(' ')}" unless system(git_environment, 'git', *args, chdir: @directory)
    end
  end
end
