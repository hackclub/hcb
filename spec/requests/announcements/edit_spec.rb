# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Editing an announcement", type: :request do
  let_it_be(:event) { create(:event) }
  let_it_be(:author) { create(:user) }
  let(:announcement) { Announcement.create!(event:, author:, title: "Update", content: { type: "doc", content: [] }) }

  before_all do
    create(:organizer_position, user: author, event:, role: :manager)
  end

  before do
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(create(:user_session, user: author))
  end

  # A half-typed link or date in one would fail the form's validation, and
  # silently block autosave and publishing
  it "renders the insert modals outside the announcement's form" do
    get edit_announcement_path(announcement)

    expect(response).to be_successful
    page = Nokogiri::HTML5(response.body)
    form = page.at_css("form#announcement-form")
    expect(form).to be_present
    %w[insert_hcb_code_modal insert_donation_summary_modal insert_top_merchants_modal
       insert_top_categories_modal insert_top_tags_modal insert_top_users_modal].each do |id|
      expect(page.at_css("dialog##{id}")).to be_present
      expect(form.at_css("##{id}")).to be_nil
    end
    expect(form.css("input[name='link'], input[name='start_date'], input[name='end_date']")).to be_empty
  end
end
