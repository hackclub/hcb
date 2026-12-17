# frozen_string_literal: true

module McpService
  # Downloads the file at the link a model gives upload_receipt_from_url. A
  # model can't write a whole file out as a tool argument, and assistants
  # without a shell (claude.ai, ChatGPT) can't send one to an upload URL (see
  # ReceiptUpload), but they can all pass along a link to one.
  #
  # Whoever talks to the model picks the link, so it's fetched through
  # SsrfFilter: http(s) only, public IP addresses only (checked again on every
  # redirect, with each connection pinned to the address that was checked, so
  # a second DNS answer can't swap in an internal one), and nothing like
  # cookies sent along. The size and time limits keep a huge or slow file from
  # tying up the request.
  module ReceiptDownload
    MAX_REDIRECTS = 5
    OPEN_TIMEOUT = 5 # seconds
    READ_TIMEOUT = 10 # seconds
    # For the whole download, redirects included, so a server trickling bytes
    # in can't keep it going. Leaves room under Rack::Timeout's 30 seconds for
    # creating the receipt.
    DEADLINE = 15 # seconds

    # Downloads run on the web server's own threads. Only a third of a Puma
    # worker's threads may download at once, so links that are slow on purpose
    # can't tie up the rest.
    SLOTS = Concurrent::Semaphore.new([ENV.fetch("RAILS_MAX_THREADS", 3).to_i / 3, 1].max)

    # SsrfFilter connects to one of the host's public addresses at random.
    # Prefer IPv4 ones, since a server without an IPv6 route can't reach the rest.
    RESOLVER = lambda do |hostname|
      addresses = Resolv.getaddresses(hostname).map { |address| IPAddr.new(address) }
      addresses.select(&:ipv4?).presence || addresses
    end

    NETWORK_ERRORS = [
      SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError,
      Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError, Zlib::Error
    ].freeze

    module_function

    # Downloads `url` and yields it as { io:, filename:, content_type: }, the
    # way Receipt's `file` takes it, returning what the block returns. The
    # download is deleted afterwards. `name` (the file's own name, like
    # ChatGPT's file_name for an attachment) beats the one the download gives.
    # Raises Tools::InvalidArgument, with a message for the model, when the
    # file can't be downloaded.
    def open(url, name: nil)
      uri = parse(url)
      tempfile = Tempfile.new("mcp-receipt", binmode: true)
      response = with_slot { fetch(uri, tempfile) }

      raise Tools::InvalidArgument, "The file at file_url is empty." if tempfile.size.zero?

      tempfile.rewind
      name = ActiveStorage::Filename.new(name).sanitized.presence if name.present?
      name ||= filename(response, uri)
      content_type = Marcel::MimeType.for(tempfile, name:, declared_type: response.content_type)
      tempfile.rewind

      if content_type.in?(%w[text/html application/xhtml+xml])
        raise Tools::InvalidArgument, "file_url is a web page, not a file. Use a link that downloads the file itself, without signing in."
      end

      yield({ io: tempfile, filename: with_extension(name, content_type), content_type: })
    ensure
      tempfile&.close!
    end

    def parse(url)
      uri = URI.parse(url.to_s.strip)
      raise Tools::InvalidArgument, "file_url must be an http or https link." unless uri.is_a?(URI::HTTP) && uri.host.present?

      uri
    rescue URI::InvalidURIError
      raise Tools::InvalidArgument, "file_url isn't a valid link."
    end

    def with_slot
      raise Tools::InvalidArgument, "HCB is busy downloading other receipts. Try again in a few seconds." unless SLOTS.try_acquire

      begin
        yield
      ensure
        SLOTS.release
      end
    end

    def fetch(uri, tempfile)
      response = Timeout.timeout(DEADLINE) do
        SsrfFilter.get(
          uri.to_s,
          resolver: RESOLVER,
          max_redirects: MAX_REDIRECTS,
          headers: { "user-agent" => "HCB (+#{Serializer.url_helpers.root_url})" },
          # ignore_eof: Net::HTTP otherwise takes a connection that drops midway for the end of the file.
          http_options: { open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT, ssl_timeout: OPEN_TIMEOUT, ignore_eof: false }
        ) do |res|
          # SsrfFilter calls this for every response, redirects too. Reading
          # each body here, in chunks, keeps Net::HTTP from reading the rest of
          # one into memory after the block.
          keep = res.is_a?(Net::HTTPSuccess)
          raise too_large if keep && res.content_length.to_i > Receipt::MAX_FILE_SIZE

          bytes = 0
          res.read_body do |chunk|
            bytes += chunk.bytesize
            raise too_large if bytes > Receipt::MAX_FILE_SIZE

            tempfile.write(chunk) if keep
          end
        end
      end

      unless response.is_a?(Net::HTTPSuccess)
        raise Tools::InvalidArgument, "Downloading file_url returned HTTP #{response.code}. Use a link that downloads the file itself, without signing in."
      end

      tempfile.flush
      response
    rescue SsrfFilter::InvalidUriScheme
      raise Tools::InvalidArgument, "file_url redirected to a link that isn't http or https."
    rescue URI::InvalidURIError
      raise Tools::InvalidArgument, "file_url redirected to a link that isn't valid."
    rescue SsrfFilter::PrivateIPAddress
      raise Tools::InvalidArgument, "HCB can only download files from public addresses."
    rescue SsrfFilter::UnresolvedHostname, Resolv::ResolvError
      raise Tools::InvalidArgument, "HCB couldn't find the server in file_url."
    rescue SsrfFilter::TooManyRedirects
      raise Tools::InvalidArgument, "file_url redirected more than #{MAX_REDIRECTS} times."
    rescue Timeout::Error
      raise Tools::InvalidArgument, "Downloading file_url took too long."
    rescue SsrfFilter::Error, *NETWORK_ERRORS
      # Without the error's own message, which can quote whatever the server sent.
      raise Tools::InvalidArgument, "HCB couldn't download file_url. Check that the link works and downloads the file itself."
    end

    def too_large
      Tools::InvalidArgument.new("The file is too large (the limit is #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB).")
    end

    # The name in Content-Disposition, or else the last part of the link's
    # path. Nil if neither has one.
    def filename(response, uri)
      disposition = text(response["content-disposition"])
      from_path = File.basename(decode((response.uri || uri).path.to_s))
      name = disposition[/filename\*\s*=\s*utf-8''([^;\s]+)/i, 1]&.then { |encoded| decode(encoded) } ||
             disposition[/filename\s*=\s*"([^"]+)"/i, 1] ||
             disposition[/filename\s*=\s*([^;\s]+)/i, 1] ||
             (from_path unless from_path.in?(["/", ".", ".."]))
      return if name.blank?

      ActiveStorage::Filename.new(name).sanitized
    end

    def decode(component)
      text(URI.decode_uri_component(component))
    rescue ArgumentError
      component
    end

    # As UTF-8 that blank? and File.basename take: headers arrive as binary,
    # and a percent-encoded name can hold any bytes, a null one included.
    def text(string)
      string.to_s.dup.force_encoding(Encoding::UTF_8).scrub.delete("\0")
    end

    def with_extension(name, content_type)
      name ||= "receipt"
      return name if File.extname(name).present?

      extension = Marcel::Magic.new(content_type).extensions.first
      extension ? "#{name}.#{extension}" : name
    end

  end
end
