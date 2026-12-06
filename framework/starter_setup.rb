# frozen_string_literal: true

module Facet
  # Configures a starter app's local Git hooks and runtime.
  class StarterSetup
    def initialize(directory, output)
      @directory = directory
      @output = output
    end

    def run
      validate_app
      validate_runtime
      prepare_git
      runtime = File.join(@directory, '.facet', 'runtime')
      FileUtils.mkdir_p(File.dirname(runtime))
      File.symlink(Starter::RUNTIME, runtime) unless File.symlink?(runtime)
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
      return if File.symlink?(runtime) && File.exist?(runtime) && File.realpath(runtime) == Starter::RUNTIME

      raise "Conflicting runtime path: #{runtime}"
    end

    def prepare_git
      git_dir = File.join(@directory, '.git')
      run_git('init', '--quiet') unless File.exist?(git_dir) || File.symlink?(git_dir)
      root, status = Open3.capture2(git_environment, 'git', 'rev-parse', '--show-toplevel',
                                    chdir: @directory, err: File::NULL)
      unless status.success? && File.realpath(root.strip) == File.realpath(@directory)
        raise 'App root must be its own Git repository.'
      end

      configure_hooks
    end

    def configure_hooks
      hooks, status = Open3.capture2(git_environment, 'git', 'config', '--local', '--get', 'core.hooksPath',
                                     chdir: @directory)
      raise 'Unable to read local core.hooksPath.' unless status.success? || status.exitstatus == 1
      raise "Conflicting core.hooksPath: #{hooks.strip}" if status.success? && hooks.strip != '.githooks'

      run_git('config', '--local', 'core.hooksPath', '.githooks') unless status.success?
    end

    def git_environment
      ENV.keys.grep(/\AGIT_/).to_h { |key| [key, nil] }
    end

    def run_git(*args)
      raise "Git failed: #{args.join(' ')}" unless system(git_environment, 'git', *args, chdir: @directory)
    end
  end
end
