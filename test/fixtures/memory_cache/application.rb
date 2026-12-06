require "facet/cache"

module CacheFixture
  CACHE = Facet::Cache::MemoryStore.new
  COUNTER = {"long" => 0, "short" => 0}
  COUNTER_LOCK = Mutex.new

  class Operations
    def initialize(cache)
      @cache = cache
    end

    def value(key)
      cached = @cache.read(key)
      return cached unless cached.nil?

      value = COUNTER_LOCK.synchronize { COUNTER[key] += 1 }
      @cache.write(key, value, expires_in: key == "short" ? 1 : 60)
      value
    end

    def invalidate(key)
      @cache.delete(key)
    end
  end

end

Application = Facet::Application.new(operations: ->(_services) { CacheFixture::Operations.new(CacheFixture::CACHE) })
