# frozen_string_literal: false

module Facet
  # Hash access keeps the last value. get_all reads the submitted pairs in order.
  class FormData < Hash
    def initialize(pairs)
      super()
      @pairs = pairs.map { |key, value| [key.dup, value.dup] }
      pairs.each { |key, value| self[key] = value }
    end

    def get_all(name)
      @pairs.select { |key, _value| key == name }.map { |_key, value| value.dup }
    end
  end
end
