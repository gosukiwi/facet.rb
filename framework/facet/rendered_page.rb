module Facet
  class RenderedPage
    attr_reader :content, :metadata

    def initialize(content, metadata)
      @content = content
      @metadata = metadata
    end
  end
end
