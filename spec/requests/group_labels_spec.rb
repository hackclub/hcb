# frozen_string_literal: true

require "rails_helper"

# Labels on date selects, radio and checkbox groups and other widgets, which
# have no single input for a `for` to name
RSpec.describe "Group and widget labels", type: :request do
  let_it_be(:user) { create(:user, birthday: nil) }
  let_it_be(:event) { create(:event, organizers: [user]) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def page
    Nokogiri::HTML5(response.body)
  end

  # The text of the label a group or control names with aria-labelledby
  def labelled_by(node)
    page.at_css("[id='#{node["aria-labelledby"]}']")&.text&.squish
  end

  def labels_pointing_nowhere
    page.css("label[for]").reject { |label| page.at_css("[id='#{label["for"]}']") }.map { |label| label.text.squish }
  end

  it "labels the birthday selects in settings" do
    get my_settings_path

    group = page.at_css("[role=group]:has(> select[name='user[birthday(2i)]'])")
    expect(labelled_by(group)).to eq("Birthday")
    expect(group.css("> select").pluck("aria-label")).to eq(%w[Month Day Year])
    expect(labels_pointing_nowhere).to be_empty
  end

  it "labels the birthday selects on the new card form" do
    get my_cards_path

    group = page.at_css("[role=group]:has(> select[name='stripe_card[birthday(2i)]'])")
    expect(labelled_by(group)).to eq("Birthday")
    expect(page.at_css("label[for='#{group.at_css("select")["id"]}']").text.squish).to eq("Birthday")
  end

  it "labels the switch and the schedule on the ACH form" do
    user.update!(access_level: :admin)

    get new_event_ach_transfer_path(event)

    expect(page.at_css("label[for=ach_transfer_send_email_notification]").text.squish).to eq("Notify recipient?")
    expect(labelled_by(page.at_css("[role=group]:has(> select[name='ach_transfer[scheduled_on(2i)]'])"))).to eq("Schedule for")
  end

  it "names the tag colors" do
    create(:tag, event:)

    get edit_event_path(event, tab: "tags")

    groups = page.css("[role=radiogroup]")
    # The transaction tag popover's form, the new tag form and the tag's edit form
    expect(groups.size).to eq(3)
    expect(groups.map { |group| group["aria-label"] || labelled_by(group) }).to all(eq("Color"))
    expect(groups[1].css("input[type=radio]").pluck("aria-label")).to eq(Tag::COLORS.map(&:humanize))
    expect(labels_pointing_nowhere).to be_empty
  end

  it "names the receipt email address in the inbox" do
    user.mailbox_addresses.create!.mark_activated!

    get my_inbox_path

    expect(labelled_by(page.at_css("turbo-frame#mailbox_address input[readonly]"))).to eq("Send in via email")
  end

  it "names the receipt email address on its own page" do
    get mailbox_address_path(user.mailbox_addresses.create!)

    expect(labelled_by(page.at_css("turbo-frame#mailbox_address input[readonly]"))).to eq("Receipt email address")
  end

  context "as an admin" do
    before do
      user.update!(access_level: :admin)
      Flipper.enable(Admin::SidebarLayout::FLAG, user)
    end

    it "names the tag checkboxes on the new organization form" do
      get event_new_admin_index_path

      group = page.at_css("[role=group]:has(input[name='tags[]'][type=checkbox])")
      expect(labelled_by(group)).to eq("Tags")
      expect(labels_pointing_nowhere).to be_empty
    end

    it "points the Tags label at the tag search on the sub-organization form" do
      event.config.update!(subevent_plan: Event::Plan::Standard.name)

      get event_sub_organizations_path(event)

      label = page.css("#create label").find { |node| node.text.squish == "Tags" }
      expect(page.at_css("input[role=combobox][id='#{label["for"]}']")).to be_present
    end
  end
end
