require 'nokolexbor'

module Facet
  module ComponentQueries
    FIELD = 'input:not([type=hidden]), textarea'

    def field(name)
      find_element(FIELD, 'field', name)
    end

    def output(name = nil)
      find_element('output', 'output', name)
    end

    private

    def one_element(elements, kind, name)
      description = name ? "#{kind} #{name.inspect}" : kind
      raise "Could not find #{description} within the component" if elements.empty?
      raise "Found multiple matches for #{description} within the component" if elements.length > 1

      elements.first
    end
  end

  class TestComponentView
    include ComponentQueries
    attr_reader :html

    Element = Data.define(:node) do
      def value
        node.name == 'textarea' ? node.text : node['value'].to_s
      end

      def text
        node.text.strip
      end
    end

    def initialize(html)
      @html = html
      @root = Nokolexbor::DocumentFragment.parse(html)
    end

    private

    def find_element(selector, kind, name)
      matches = @root.css(selector)
      matches = matches.select { |node| accessible_name(node) == name } if name
      Element.new(one_element(matches, kind, name))
    end

    def accessible_name(node)
      return node['aria-label'].strip if node['aria-label'] && !node['aria-label'].strip.empty?

      labels = @root.css('label').select do |label|
        if label['for']
          label['for'] == node['id']
        else
          label.at_css(FIELD) == node
        end
      end
      labels.map do |label|
        caption = label.dup
        caption.css(FIELD).each(&:remove)
        caption.text.strip
      end.join(' ').gsub(/\s+/, ' ')
    end
  end
end
