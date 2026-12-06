# frozen_string_literal: false

require 'securerandom'
require 'uri'
require 'tmpdir'

module DisposableDatabase
  def with_database(&test_case)
    admin = ENV['FACET_TEST_PG_URL']
    return Dir.mktmpdir { |directory| test_case.call(File.join(directory, 'posts.sqlite3')) } unless admin

    with_postgres_database(admin, &test_case)
  end

  private

  def with_postgres_database(admin)
    require 'pg'
    name = "facet_test_#{SecureRandom.hex(8)}"
    PG.connect(admin) do |control|
      control.exec("CREATE DATABASE #{name}")
      begin
        yield database_url(admin, name)
      ensure
        control.exec("DROP DATABASE #{name}")
      end
    end
  end

  def database_url(admin, name)
    url = URI(admin)
    url.path = "/#{name}"
    url.to_s
  end
end
