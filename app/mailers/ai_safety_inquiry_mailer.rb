# frozen_string_literal: true

class AiSafetyInquiryMailer < MarketingInquiryMailer
  private

  def team_email
    "aisafety@hackclub.com"
  end

  def page_url
    @source_page == "grantmakers" ? ai_safety_grantmakers_url : ai_safety_url
  end

  def inquiry_label
    "AI safety inquiry: #{@audience_label}"
  end

end
