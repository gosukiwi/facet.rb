require "facet/cache"

module Application
  CACHE = Facet::Cache::MemoryStore.new
  COUNTER = {"value" => 0}
  COUNTER_LOCK = Mutex.new

  class Operations
    def initialize(cache)
      @cache = cache
    end

    def value
      cached = @cache.read("value")
      return cached unless cached.nil?

      value = COUNTER_LOCK.synchronize { COUNTER["value"] += 1 }
      @cache.write("value", value, expires_in: 1)
      value
    end

    def invalidate
      @cache.delete("value")
    end
  end

  def self.operations(_build, _args)
    Operations.new(CACHE)
  end
end
