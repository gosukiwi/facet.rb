# frozen_string_literal: true

require 'nokolexbor'

module Facet
  # Finds fields and controls by their visible or accessible labels.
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

  # Wraps parsed component markup for assertions.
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
      aria_label = node['aria-label']&.strip
      return aria_label if aria_label && !aria_label.empty?

      labels = @root.css('label').select { |label| label_for?(label, node) }
      labels.map { |label| caption(label) }.join(' ').gsub(/\s+/, ' ')
    end

    def caption(label)
      caption = label.dup
      caption.css(FIELD).each(&:remove)
      caption.text.strip
    end

    def label_for?(label, node)
      return label['for'] == node['id'] if label['for']

      label.at_css(FIELD) == node
    end
  end
end
