require "facet/mail"

module Posts
  class Environment
    attr_reader :variables

    def initialize(variables = ENV)
      @variables = variables
    end

    def database
      value = @variables.fetch("FACET_DATABASE")
      raise "FACET_DATABASE must name a database" if value.empty?
      value
    end

    def sqlite_synchronous
      @variables.fetch("POSTS_SQLITE_SYNCHRONOUS", "FULL")
    end

    def mail_mode
      mode = @variables["POSTS_MAIL_MODE"]
      case mode
      when nil, "off" then nil
      when "preview", "smtp" then mode
      else raise ArgumentError, "POSTS_MAIL_MODE must be off, preview, or smtp"
      end
    end

    def mail_from
      from = @variables.fetch("POSTS_MAIL_FROM")
      unless Facet::Mail::Message.valid_address?(from)
        raise ArgumentError, "POSTS_MAIL_FROM must be a bare ASCII email address"
      end
      from
    end

    def mail_preview_dir
      directory = @variables.fetch("POSTS_MAIL_PREVIEW_DIR")
      raise ArgumentError, "POSTS_MAIL_PREVIEW_DIR must name a directory" if directory.empty?
      directory
    end
  end
end
