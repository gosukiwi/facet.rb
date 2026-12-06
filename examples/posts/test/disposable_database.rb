# frozen_string_literal: false

require 'securerandom'
require 'uri'
require 'tmpdir'

module DisposableDatabase
  def with_database
    admin = ENV['FACET_TEST_PG_URL']
    return Dir.mktmpdir { |directory| yield File.join(directory, 'posts.sqlite3') } unless admin

    require 'pg'
    name = "facet_test_#{SecureRandom.hex(8)}"
    PG.connect(admin) do |control|
      control.exec("CREATE DATABASE #{name}")
      begin
        url = URI(admin)
        url.path = "/#{name}"
        yield url.to_s
      ensure
        control.exec("DROP DATABASE #{name}")
      end
    end
  end
end
