# frozen_string_literal: true

module HasAttachments
  extend ActiveSupport::Concern

  included do
    private

    def set_attachments(include_body: true, convert_emls: true)
      files = mail.attachments.select { |a| valid_content_type(a.content_type) && a.content_disposition&.starts_with?("attachment") }.map do |atta|
        {
          io: StringIO.new(atta.decoded),
          content_type: atta.content_type,
          filename: atta.filename,
        }
      end

      if convert_emls
        emls = mail.parts.select { |a| a.content_type.start_with?("message/rfc822" ) || a.filename&.end_with?(".eml") }
        emls.each do |eml|
          decoded = Mail.read_from_string(eml.decoded)
          content = decoded.html_part&.decoded.presence || decoded.text_part&.decoded.presence || (decoded.decoded.presence unless decoded.multipart?)

          next unless content

          files << {
            io: StringIO.new(CloudflareBrowserRun.pdf(inline_cid_images(content, decoded))),
            content_type: "application/pdf",
            filename: "EML_#{(decoded.subject || Time.now.strftime("%Y%m%d%H%M")).gsub(/[^0-9A-Za-z]/, '').slice(0, 30)}.pdf"
          }
        end
      end

      return @attachments = files if files.any?

      if (content = html || text || body) && include_body
        @attachments = [{
          io: StringIO.new(CloudflareBrowserRun.pdf(inline_cid_images(content, mail))),
          content_type: "application/pdf",
          filename: "Email_#{(mail.subject || Time.now.strftime("%Y%m%d%H%M")).gsub(/[^0-9A-Za-z]/, '').slice(0, 30)}.pdf"
        }]
      end
    end

    # The renderer only gets the HTML, so swap `cid:` references to inline parts for embedded data URIs.
    def inline_cid_images(html, message)
      message.all_parts.each_with_object(html.dup) do |part, out|
        next unless part.content_id && part.mime_type&.start_with?("image/")

        out.gsub!("cid:#{part.content_id.delete("<>")}", "data:#{part.mime_type};base64,#{Base64.strict_encode64(part.decoded)}")
      end
    end

    # set_attachments trusts the type the email declares, but ActiveStorage
    # reads it from the file's bytes, so an "image" or "PDF" that is really
    # something else fails Receipt's content type validation. Skip those and
    # keep the rest of the email's receipts.
    def create_receipts(**)
      @attachments.filter_map do |attachment|
        ::ReceiptService::Create.new(attachments: [attachment], **).run!.sole
      rescue ActiveRecord::RecordInvalid
        nil
      end
    end

    def bounce_missing_attachments
      bounce_with HcbCodeMailer.with(mail: inbound_email, reply_to: mail.to.first).bounce_missing_attachment
    end

    def valid_content_type(content_type)
      content_type.start_with?("application/pdf") || content_type.start_with?("image")
    end

  end

end
