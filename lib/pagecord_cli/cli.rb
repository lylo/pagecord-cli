# frozen_string_literal: true

require "io/console"
require "json"
require "fileutils"
require "optparse"

module PagecordCLI
  class CLI
    class Error < StandardError; end

    APPEARANCE_FIELDS = %w[
      theme font width layout
      custom_theme_bg_light custom_theme_text_light custom_theme_accent_light
      custom_theme_bg_dark custom_theme_text_dark custom_theme_accent_dark
    ].freeze

    CUSTOM_CODE_FIELDS = {
      "css" => "custom_css",
      "footer-html" => "custom_footer_html",
      "head-html" => "custom_head_html",
      "body-html" => "custom_body_html"
    }.freeze

    SKILL_PATH = File.expand_path("SKILL.md", __dir__)

    attr_reader :argv, :config, :input, :output, :error, :options

    def initialize(argv, config: Config.new, input: $stdin, output: $stdout, error: $stderr)
      @argv = argv.map { |argument| utf8(argument) }
      @config = config
      @input = input
      @output = output
      @error = error
      @options = {}
    end

    def run
      raise Error, "Arguments must be valid UTF-8" unless argv.all?(&:valid_encoding?)
      return help if argv.empty? || %w[help -h --help].include?(argv.first)
      return version if %w[version -v --version].include?(argv.first)

      parser.order!(argv)
      command = argv.shift

      case command
      when "login" then login
      when "logout" then logout
      when "list" then list
      when "blog" then blog
      when "appearance" then appearance
      when "custom-code" then custom_code
      when "post" then records("posts")
      when "page" then records("pages")
      when "skill" then skill
      when "publish" then publish("published")
      when "draft" then publish("draft")
      else
        fail_with("Unknown command: #{command}")
      end
    rescue Client::Error => e
      fail_with(api_error_message(e))
    rescue Error, Config::Error, PostFile::Error, OptionParser::ParseError, SystemCallError => e
      fail_with(e.message)
    rescue Interrupt
      error.puts
      fail_with("Cancelled")
    end

    private

      def login
        base_url = Config::DEFAULT_BASE_URL
        parser { |opts| opts.on("--base-url URL") { |value| base_url = value } }.parse!(argv)

        subdomain = argv.shift
        return fail_with("Usage: pagecord login SUBDOMAIN") unless subdomain

        base_url = Config.normalize_base_url(base_url)
        api_key = prompt_api_key
        Client.new(api_key: api_key, base_url: base_url).verify!
        config.save_blog(subdomain, api_key: api_key, base_url: base_url)

        say "Saved #{subdomain}"
        0
      end

      def logout
        parser.parse!(argv)
        subdomain = resolve_blog(argv.shift)

        config.delete_blog(subdomain)
        say "Removed #{subdomain}"
        0
      end

      def blog
        case argv.shift
        when "list" then list
        when "use" then use
        else fail_with("Usage: pagecord blog list|use SUBDOMAIN")
        end
      end

      def list
        parser.parse!(argv)
        return fail_with("No blogs are configured") if config.blogs.empty?

        if options[:json]
          print_json(config.blogs.map { |subdomain, details|
            { subdomain: subdomain, base_url: details["base_url"], default: subdomain == config.default_blog }
          })
        else
          config.blogs.each do |subdomain, details|
            suffix = details["base_url"] == Config::DEFAULT_BASE_URL ? "" : " (#{details["base_url"]})"
            suffix += " (default)" if subdomain == config.default_blog
            output.puts "#{subdomain}#{suffix}"
          end
        end

        0
      end

      def use
        parser.parse!(argv)
        subdomain = argv.shift
        return fail_with("Usage: pagecord blog use SUBDOMAIN") unless subdomain
        return fail_with("Unknown blog: #{subdomain}") unless config.blog(subdomain)

        config.save_default_blog(subdomain)
        say "Using #{subdomain}"
        0
      end

      def appearance
        case argv.shift
        when "show" then show_appearance
        when "update" then update_appearance
        else fail_with("Usage: pagecord appearance show|update [--FIELD VALUE]")
        end
      end

      def show_appearance
        parser.parse!(argv)
        settings = client_for(resolve_blog).appearance

        if options[:json]
          print_json(settings)
        else
          settings.each { |key, value| output.puts "#{key}: #{value}" }
        end

        0
      end

      def update_appearance
        params = {}
        parser do |opts|
          APPEARANCE_FIELDS.each do |field|
            opts.on("--#{field.tr("_", "-")} VALUE") { |value| params[field] = value }
          end
          opts.on("--show-branding BOOL", TrueClass) { |value| params["show_branding"] = value }
        end.parse!(argv)

        return fail_with("Nothing to update") if params.empty?

        settings = client_for(resolve_blog).update_appearance(params)
        options[:json] ? print_json(settings) : say("Updated appearance")
        0
      end

      def custom_code
        case argv.shift
        when "show" then show_custom_code
        when "update" then update_custom_code
        else fail_with("Usage: pagecord custom-code show|update [--FIELD VALUE]")
        end
      end

      def show_custom_code
        field = nil
        parser do |opts|
          CUSTOM_CODE_FIELDS.each { |flag, name| opts.on("--#{flag}") { field = name } }
        end.parse!(argv)

        settings = client_for(resolve_blog).custom_code
        field ? output.print(settings[field].to_s) : print_json(settings)
        0
      end

      def update_custom_code
        params = {}
        parser do |opts|
          CUSTOM_CODE_FIELDS.each do |flag, name|
            opts.on("--#{flag} PATH") { |path| params[name] = read_file(flag, path) }
          end
          opts.on("--enabled BOOL", TrueClass) { |value| params["custom_code_enabled"] = value }
        end.parse!(argv)

        return fail_with("Nothing to update") if params.empty?

        settings = client_for(resolve_blog).update_custom_code(params)
        options[:json] ? print_json(settings) : say("Updated custom code")
        0
      rescue Client::Error => e
        raise unless e.status == 422 && params.key?("custom_css")

        raise Error, "#{e.message}.\nCommon causes: nested CSS, or @import from a host other than Google Fonts or Bunny Fonts.\nSee https://help.pagecord.com/custom-css"
      end

      def records(resource)
        noun = resource.chomp("s")

        case argv.shift
        when "list" then list_records(resource)
        when "show" then show_record(resource)
        when "create" then create_record(resource, noun)
        when "update" then update_record(resource, noun)
        when "delete" then delete_record(resource, noun)
        else fail_with("Usage: pagecord #{noun} list|show|create|update|delete")
        end
      rescue Client::Error => e
        raise unless e.status == 404

        raise Error, "No #{noun} with that token"
      end

      def list_records(resource)
        status = nil
        page = nil
        parser do |opts|
          opts.on("--drafts") { status = "draft" }
          opts.on("--published") { status = "published" }
          opts.on("--page N", Integer) { |value| page = value }
        end.parse!(argv)

        records = client_for(resolve_blog).list(resource, status: status, page: page)

        if options[:json]
          print_json(records)
        else
          records.each do |record|
            date = record["published_at"].to_s[0, 10]
            output.puts [ record["token"], date.empty? ? record["status"] : date, record["title"] ].join("  ")
          end
        end

        0
      end

      def show_record(resource)
        parser.parse!(argv)
        token = argv.shift
        return fail_with("Usage: pagecord #{resource.chomp("s")} show TOKEN") unless token

        record = client_for(resolve_blog).show(resource, token)

        if options[:json]
          print_json(record)
        else
          record.except("content").each { |key, value| output.puts "#{key}: #{value.is_a?(Array) ? value.join(", ") : value}" }
          output.puts
          output.puts record["content"]
        end

        0
      end

      def create_record(resource, noun)
        params = record_params
        record = client_for(resolve_blog).create(resource, params)
        options[:json] ? print_json(record) : say("Created #{noun} #{record["token"]}")
        0
      end

      def update_record(resource, noun)
        params = record_params
        token = argv.shift
        return fail_with("Usage: pagecord #{noun} update TOKEN [options]") unless token
        return fail_with("Nothing to update") if params.empty?

        record = client_for(resolve_blog).update(resource, token, params)
        options[:json] ? print_json(record) : say("Updated #{noun} #{record["token"]}")
        0
      end

      def delete_record(resource, noun)
        permanent = false
        parser { |opts| opts.on("--permanent") { permanent = true } }.parse!(argv)
        token = argv.shift
        return fail_with("Usage: pagecord #{noun} delete TOKEN [--permanent]") unless token

        client_for(resolve_blog).delete(resource, token, permanent: permanent)
        say "Deleted #{noun} #{token}"
        0
      end

      def record_params
        params = {}
        parser do |opts|
          opts.on("--title TITLE") { |value| params[:title] = value }
          opts.on("--content-file PATH") do |path|
            params[:content] = read_file("content-file", path)
            params[:content_format] = "markdown" if PostFile::MARKDOWN_EXTENSIONS.include?(File.extname(path).downcase)
          end
          opts.on("--status STATUS", %w[draft published]) { |value| params[:status] = value }
          opts.on("--slug SLUG") { |value| params[:slug] = value }
          opts.on("--published-at TIME") { |value| params[:published_at] = value }
          opts.on("--tags TAGS") { |value| params[:tags] = value }
          opts.on("--canonical-url URL") { |value| params[:canonical_url] = value }
          opts.on("--link-url URL") { |value| params[:link_url] = value }
          opts.on("--[no-]hidden") { |value| params[:hidden] = value }
          opts.on("--locale LOCALE") { |value| params[:locale] = value }
        end.parse!(argv)
        params
      end

      def skill
        case argv.shift
        when nil then output.print File.read(SKILL_PATH)
        when "install" then install_skill
        else return fail_with("Usage: pagecord skill [install]")
        end
        0
      end

      def install_skill
        dir = File.join(Dir.home, ".agents", "skills", "pagecord")
        FileUtils.mkdir_p(dir)
        FileUtils.cp(SKILL_PATH, dir)
        File.write(File.join(dir, ".installed-version"), VERSION)
        say "Installed the Pagecord skill to #{dir}"

        link = File.join(Dir.home, ".claude", "skills", "pagecord")
        return if File.symlink?(link) && File.readlink(link) == dir

        if File.exist?(link) || File.symlink?(link)
          error.puts "#{link} already exists, so Claude Code will keep using that. Remove it and run this again to use this skill."
        else
          FileUtils.mkdir_p(File.dirname(link))
          File.symlink(dir, link)
          say "Linked it into #{link}"
        end
      end

      def publish(status)
        overrides = {}
        parser do |opts|
          opts.on("--title TITLE") { |value| overrides[:title] = value }
          opts.on("--slug SLUG") { |value| overrides[:slug] = value }
          opts.on("--published-at TIME") { |value| overrides[:published_at] = value }
          opts.on("--tags TAGS") { |value| overrides[:tags] = value }
          opts.on("--canonical-url URL") { |value| overrides[:canonical_url] = value }
          opts.on("--link-url URL") { |value| overrides[:link_url] = value }
          opts.on("--[no-]hidden") { |value| overrides[:hidden] = value }
          opts.on("--locale LOCALE") { |value| overrides[:locale] = value }
        end.parse!(argv)

        file_path = argv.shift
        return fail_with("Usage: pagecord #{status == "draft" ? "draft" : "publish"} FILE [SUBDOMAIN]") unless file_path

        subdomain = resolve_blog(argv.shift)

        post_file = PostFile.new(file_path)
        return fail_with("Unsupported file type: #{file_path}") unless post_file.supported?

        api_key = config.blog(subdomain).fetch("api_key")
        return fail_with("This file is linked to another configured blog.") if post_file.wrong_blog?(subdomain, api_key)

        client = client_for(subdomain)
        params = post_file.params.merge(overrides).merge(
          content: post_file.content_for(subdomain, client: client),
          status: status
        )
        params[:content_format] = post_file.content_format if post_file.content_format

        result = if (token = post_file.token_for(subdomain))
          client.update_post(token, params)
        else
          client.create_post(params)
        end

        post_file.write_token(subdomain, result.fetch("token"), api_key: api_key, status: status)
        say "#{status == "draft" ? "Saved draft" : "Published"} #{file_path} to #{subdomain}"
        0
      end

      def parser
        OptionParser.new do |opts|
          opts.on("--blog SUBDOMAIN") { |value| options[:blog] = value }
          opts.on("--json") { options[:json] = true }
          opts.on("--quiet") { options[:quiet] = true }
          yield opts if block_given?
        end
      end

      def resolve_blog(name = nil)
        raise Error, "No blogs are configured. Run `pagecord login SUBDOMAIN` first." if config.blogs.empty?

        subdomain = name || options[:blog] || ENV["PAGECORD_BLOG"] || config.default_blog ||
          (config.blogs.keys.first if config.blogs.size == 1)

        raise Error, "Several blogs are configured. Pass `--blog SUBDOMAIN`, or run `pagecord blog use SUBDOMAIN` to set a default." unless subdomain
        raise Error, "Unknown blog: #{subdomain}" unless config.blog(subdomain)

        subdomain
      end

      def client_for(subdomain)
        blog_config = config.blog(subdomain)
        Client.new(
          api_key: blog_config.fetch("api_key"),
          base_url: blog_config.fetch("base_url", Config::DEFAULT_BASE_URL)
        )
      end

      def utf8(argument)
        no_locale = [ Encoding::US_ASCII, Encoding::BINARY ].include?(argument.encoding)
        no_locale ? argument.dup.force_encoding("UTF-8") : argument.encode("UTF-8")
      end

      def read_file(flag, path)
        content = File.read(path, encoding: "BOM|UTF-8")
        raise Error, "#{path} is not valid UTF-8" unless content.valid_encoding?

        content
      rescue SystemCallError
        raise Error, path.match?(/[{<]/) ? "--#{flag} takes a file path, not the content itself" : "Could not read #{path}"
      end

      def say(message)
        output.puts message unless options[:quiet]
      end

      def print_json(value)
        output.puts JSON.pretty_generate(value)
      end

      def prompt_api_key
        output.print "API key: "

        if input.tty?
          key = input.noecho(&:gets).to_s.strip
          output.puts
          key
        else
          input.gets.to_s.strip
        end
      end

      def api_error_message(api_error)
        if api_error.status == 404
          "#{api_error.message}. If this file should create a new post, remove its saved Pagecord token."
        else
          api_error.message
        end
      end

      def version
        options[:json] = argv.include?("--json")
        options[:json] ? print_json({ version: VERSION }) : output.puts("pagecord #{VERSION}")
        0
      end

      def help
        output.puts <<~HELP
          Usage:
            pagecord version
            pagecord skill [install]
            pagecord login SUBDOMAIN
            pagecord logout [SUBDOMAIN]
            pagecord blog list
            pagecord blog use SUBDOMAIN
            pagecord appearance show
            pagecord appearance update [options]
            pagecord custom-code show [--css|--footer-html|--head-html|--body-html]
            pagecord custom-code update [options]
            pagecord post list [--drafts|--published] [--page N]
            pagecord post show TOKEN
            pagecord post create [options]
            pagecord post update TOKEN [options]
            pagecord post delete TOKEN [--permanent]
            pagecord page list|show|create|update|delete (as for post)
            pagecord publish FILE [SUBDOMAIN] [options]
            pagecord draft FILE [SUBDOMAIN] [options]

          Global options:
            --blog SUBDOMAIN   which blog to act on
            --json             machine-readable output
            --quiet            suppress confirmation messages

          Post options (publish, draft, post and page):
            --title TITLE
            --slug SLUG
            --published-at TIME
            --tags TAGS
            --canonical-url URL
            --link-url URL              makes a post a link post: the title links here
            --locale LOCALE
            --hidden, --no-hidden
            --content-file PATH         post/page create and update; Markdown if it ends .md
            --status draft|published    post/page create and update

          Appearance options:
            --theme, --font, --width, --layout
            --custom-theme-bg-light, --custom-theme-text-light, --custom-theme-accent-light
            --custom-theme-bg-dark, --custom-theme-text-dark, --custom-theme-accent-dark
            --show-branding true|false

          Custom code options:
            --css, --footer-html, --head-html, --body-html (each takes a file path)
            --enabled true|false

          Custom CSS reference:
            https://help.pagecord.com/custom-css
        HELP
        0
      end

      def fail_with(message)
        error.puts message
        1
      end
  end
end
