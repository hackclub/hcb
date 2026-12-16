# frozen_string_literal: true

# HTML -> PDF via Cloudflare Browser Run (headless Chrome).
# https://developers.cloudflare.com/browser-rendering/rest-api/pdf-endpoint/
module CloudflareBrowserRun
  FIT_SCALES = [1, 0.95, 0.9, 0.8, 0.7].freeze

  # fit_to_one_page shrinks a one-page letter until it fits, like wkhtmltopdf's shrink-to-fit did.
  # The letters end with spacer <br>s above their fixed footer, so content that would run into it spills onto a second page instead.
  def self.pdf(html, fit_to_one_page: false)
    renderer = use_local_chrome? ? method(:render_with_local_chrome) : method(:render)
    return renderer.call(html) unless fit_to_one_page

    pdf = nil
    FIT_SCALES.each do |scale|
      pdf = renderer.call(html, scale:)
      break if PDF::Reader.new(StringIO.new(pdf)).page_count == 1
    end
    pdf
  end

  def self.render(html, scale: 1)
    # emails with no declared charset arrive as raw bytes, which the JSON encoder rejects
    html = html.dup.force_encoding(Encoding::UTF_8).scrub if html.encoding == Encoding::BINARY
    connection.post("/client/v4/accounts/#{Credentials.fetch(:CLOUDFLARE, :ACCOUNT_ID)}/browser-rendering/pdf", {
                      html:,
                      # emailed receipts are untrusted HTML, and none of our templates need scripts
                      setJavaScriptEnabled: false,
                      # networkidle0 lets remote images finish loading before printing
                      gotoOptions: { waitUntil: "networkidle0" },
                      # matches the old wkhtmltopdf defaults: US letter, 10mm margins, backgrounds on
                      pdfOptions: { format: "letter", printBackground: true, scale:, margin: { top: "10mm", right: "10mm", bottom: "10mm", left: "10mm" } },
                    }).body
  end
  private_class_method :render

  # In development without Cloudflare credentials, print with a local Chrome instead,
  # so PDFs can be previewed. Chrome's command line can't set the scale, so the page
  # is zoomed with CSS, which shrinks it the same way.
  def self.use_local_chrome?
    Rails.env.development? && Credentials.fetch(:CLOUDFLARE, :ACCOUNT_ID).blank?
  end
  private_class_method :use_local_chrome?

  def self.render_with_local_chrome(html, scale: 1)
    chrome = local_chrome_path
    raise "Set CLOUDFLARE__ACCOUNT_ID and CLOUDFLARE__BROWSER_RUN_API_TOKEN, or install Chrome (or set CHROME_PATH), to render PDFs in development" unless chrome

    Dir.mktmpdir do |dir|
      input = File.join(dir, "document.html")
      output = File.join(dir, "document.pdf")
      html = html.dup.force_encoding(Encoding::UTF_8).scrub
      html << "<style>html { zoom: #{scale}; }</style>" unless scale == 1
      File.write(input, html)
      system(chrome, "--headless=new", "--disable-gpu", "--no-pdf-header-footer", "--print-to-pdf=#{output}", "file://#{input}", out: File::NULL, err: File::NULL)
      raise "Chrome couldn't render the PDF" unless File.exist?(output)

      File.binread(output)
    end
  end
  private_class_method :render_with_local_chrome

  def self.local_chrome_path
    candidates = [
      ENV["CHROME_PATH"],
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      "/Applications/Chromium.app/Contents/MacOS/Chromium",
      *%w[google-chrome google-chrome-stable chromium chromium-browser].filter_map { |name| `command -v #{name} 2>/dev/null`.strip.presence },
    ]
    candidates.compact.find { |path| File.executable?(path) }
  end
  private_class_method :local_chrome_path

  def self.connection
    Faraday.new(url: "https://api.cloudflare.com") do |f|
      f.request :json
      f.request :authorization, "Bearer", -> { Credentials.fetch(:CLOUDFLARE, :BROWSER_RUN_API_TOKEN) }
      f.response :raise_error
      f.options.timeout = 60
    end
  end
end
