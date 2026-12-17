# frozen_string_literal: true

class FunderInquiryMailer < MarketingInquiryMailer
  TEAM_USER_IDS = [
    "usr_wVtRav", # Melanie
    "usr_notLKl", # Paul
    "usr_8YEt6d", # Gary
  ].freeze

  private

  def team_email
    TEAM_USER_IDS.filter_map { |id| User.find_by_public_id(id)&.email_address_with_name(full_name: true) }
  end

  def page_url
    funders_url
  end

  def inquiry_label
    "Funder inquiry"
  end

end
