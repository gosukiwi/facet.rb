# frozen_string_literal: true

module Facet
  class Dev
    # Records the source files that drive development rebuilds.
    class Snapshot
      def initialize(app, framework, javascript_config)
        @build = generated_directory(app)
        @javascript_config = javascript_config
        @pending = [app, framework]
      end

      def files
        @files = {}
        @visited = {}
        visit(@pending.pop) until @pending.empty?
        @files
      end

      private

      def visit(path)
        stat = File.stat(path)
        if stat.directory?
          visit_directory(path)
        elsif watched_source?(path)
          @files[path] = File.symlink?(path) ? [File.realpath(path), stat.mtime] : stat.mtime
        end
      rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES
        # The next poll picks up entries that move or become readable.
      end

      def visit_directory(path)
        directory = File.realpath(path)
        return if skip_directory?(directory)

        @files[path] = directory if path != directory
        return if @visited[directory]

        @visited[directory] = true
        @pending.concat(Dir.children(directory).map { |name| File.join(directory, name) })
      end

      def skip_directory?(path)
        path == @build || path.start_with?(@build + File::SEPARATOR) ||
          %w[.git node_modules].include?(File.basename(path))
      end

      def watched_source?(path)
        path == @javascript_config || %w[.rb .rbx .css .js .mjs .c].include?(File.extname(path)) ||
          %w[spin.toml spin.lock].include?(File.basename(path))
      end

      def generated_directory(app)
        path = File.join(app, 'build')
        File.realdirpath(path)
      rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES
        path
      end
    end
    private_constant :Snapshot
  end
end
