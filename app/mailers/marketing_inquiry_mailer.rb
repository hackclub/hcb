# frozen_string_literal: true

# Public marketing inquiries get a confirmation without the visitor's message
# and a separate notification that the team can reply to directly.
class MarketingInquiryMailer < ApplicationMailer
  before_action :set_inquiry

  # The default footer prints a phone number and student-focused copy.
  def confirmation
    @first_name = @name.split.first if @name.present? && @name.split.first.length <= 40 && !@name.match?(MarketingInquiry::LINKISH)
    subject = @request_type == "diligence" ? "We received your due-diligence request" : "Thanks for reaching out to HCB"
    @delivery_reason = "you submitted an inquiry through HCB's website."

    mail(to: @email, reply_to: team_email, subject:) do |format|
      format.html { render layout: "mailer/no_footer" }
      format.text
    end
  end

  def notify_team
    @audience_label = MarketingInquiry::AUDIENCES.fetch(@audience, "No answer")
    @page_url = page_url
    @delivery_reason = "you are on the HCB team that answers inquiries from #{@page_url}."

    mail(
      to: team_email,
      template_path: "marketing_inquiry_mailer",
      reply_to: email_address_with_name(@email, @name.to_s),
      subject: "#{inquiry_label} from #{(@name.presence || @email).first(80)}"
    )
  end

  private

  def set_inquiry
    # Headers can't carry control characters, and the controller isn't the only caller.
    @name = params[:name].to_s.gsub(/[[:cntrl:]]/, " ").squish.presence
    @email = params[:email].to_s.gsub(/[[:cntrl:]]/, "").strip
    @audience = params[:audience]
    @message = params[:message].to_s.strip.presence
    @ref = params[:ref].presence
    @source_page = params[:source_page]
    @request_type = params[:request_type]
  end

end
