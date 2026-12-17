# frozen_string_literal: true

require 'prism'
require 'strscan'
require_relative 'browser_component'
require_relative 'html'
require_relative 'html_scope_fiber'
require_relative 'rbx_styles'
require_relative 'rbx/builtins'
require_relative 'rbx/source_edits'
require_relative 'rbx/rewrites'
require_relative 'rbx/markup_lexer'
require_relative 'rbx/markup'
require_relative 'rbx/components'
require_relative 'rbx/html_markup'
require_relative 'rbx/html_attributes'
require_relative 'rbx/expression'
require_relative 'rbx/client_entry'
require_relative 'rbx/client_js_handlers'
require_relative 'rbx/client_request_handlers'
require_relative 'rbx/client_view'

# RBX expressions begin at the start of a Ruby line, optionally after "return".
# The rest of the file is ordinary Ruby. Tags may span several lines.
class RBX
  include Builtins
  include SourceEdits
  include Rewrites
  include Markup
  include Components
  include HTMLMarkup
  include HTMLAttributes
  include Expression

  Compilation = Data.define(:server_source, :browser_component, :helpers)
  ImportResolution = Data.define(:path, :helpers)
  Options = Struct.new(:client, :browser_output, :resolve_css, :javascript_import_map, :mail, :route_paths,
                       :development, keyword_init: true)
  private_constant :Options

  def initialize(source, path)
    @source = source
    @path = path
    @input = StringScanner.new(source)
    @line_number = 1
    @line_offset = 0
    @handlers = []
    @request_start_handlers = []
    @events = []
  end

  def compile(**keywords, &resolve_import)
    options = Options.new(javascript_import_map: '', **keywords)
    configure_markup(options)
    output, roots = lower_markup
    program = parse(output)
    edits = source_edits(program, options, &resolve_import)
    client = client_view(program, options)
    component = client&.rewrite(output, roots, edits)
    Compilation.new(apply_edits(output, edits), component, @exported_helpers || empty_helper_map)
  end

  private

  def configure_markup(options)
    @client = options.client
    @javascript_import_map = options.javascript_import_map
    @mail = options.mail
    @development = options.development ? true : false
    @route_paths = options.route_paths || nil unless @client
    @builtin_links = {}
    @builtin_link_locations = {}
  end

  def parse(output)
    parsed = Prism.parse(output)
    return parsed.value if parsed.success?

    diagnostic = parsed.errors.first
    raise "#{@path}:#{diagnostic.location.start_line}: #{diagnostic.message}"
  end

  def source_edits(program, options, &resolve_import)
    @route_paths&.validate(program, @path, links: @builtin_link_locations)
    @imported_helpers = empty_helper_map
    @exported_helpers = nil
    edits = Styles.new(@path, options.resolve_css).edits(program)
    edits.concat(import_edits(program, &resolve_import)) if resolve_import
    edits = merge_scope_edits(program, edits, options)
    edits.concat(method_scope_edits(program, mail: options.mail == :template))
    edits
  end

  def merge_scope_edits(program, base_edits, options)
    helpers = local_helper_names(program)
    @exported_helpers = helpers
    scope, consumed = scope_edits(program, helpers, mail: options.mail == :template, base_edits: base_edits)
    consumed_ids = consumed.map(&:object_id)
    base_edits.reject { |edit| consumed_ids.include?(edit.object_id) } + scope
  end

  def client_view(program, options)
    return unless options.client

    events = ClientView::Events.new(@handlers, @request_start_handlers, @events)
    ClientView.new(@path, program, options, events)
  end

  def expect(pattern)
    @input.scan(pattern) || error("expected #{pattern.inspect}")
  end

  def line
    @line_number += @source.byteslice(@line_offset...@input.pos).count("\n")
    @line_offset = @input.pos
    @line_number
  end

  def error(message)
    raise "#{@path}:#{line}: #{message}"
  end
end
