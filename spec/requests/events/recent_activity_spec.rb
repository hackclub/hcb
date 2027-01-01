# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Event recent activity", type: :request do
  let(:event) { create(:event, name: "Hack The Seas", is_public: true) }
  let(:private_org) { create(:event, name: "Quiet Org", slug: "hand-picked-slug", is_public: false) }

  # Specs run with PublicActivity disabled.
  def transfer(...) = PublicActivity.with_tracking { create(:disbursement, ...) }

  def rejected_transfer(**)
    transfer(:pending, :with_raw_pending_transactions, source_event: private_org, event:, **).tap do |disbursement|
      PublicActivity.with_tracking { disbursement.mark_rejected!(create(:user)) }
    end
  end

  def sign_in_as(user)
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def organizer_of(*orgs)
    create(:user).tap { |user| orgs.each { |org| create(:organizer_position, user:, event: org) } }
  end

  def feed
    get event_recent_activity_path(event)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def feed_text = feed.text.squish

  def org_links(page) = page.css("a").map { |a| a["href"] } & [event_path(event), event_path(private_org)]

  describe "a transfer from a private organization" do
    before { transfer(source_event: private_org, event:, amount: 12_34) }

    it "names the private organization to a signed-out visitor without linking it" do
      page = feed

      expect(page.text.squish).to include("transferred $12.34 from Quiet Org to Hack The Seas")
      expect(org_links(page)).to eq([event_path(event)])
      expect(response.body).not_to include("hand-picked-slug")
    end

    it "doesn't link the private organization for the other organization's team" do
      sign_in_as(organizer_of(event))

      expect(org_links(feed)).to eq([event_path(event)])
    end

    it "links both organizations for someone on both teams" do
      sign_in_as(organizer_of(event, private_org))

      expect(org_links(feed)).to contain_exactly(event_path(private_org), event_path(event))
    end

    it "links both organizations for an auditor" do
      sign_in_as(create(:user, :make_auditor))

      expect(org_links(feed)).to contain_exactly(event_path(private_org), event_path(event))
    end
  end

  describe "a rejected transfer" do
    before { rejected_transfer(amount: 56_78) }

    it "is hidden from a signed-out visitor" do
      expect(feed_text).not_to match(/rejected|\$56\.78|Quiet Org/)
    end

    it "is hidden from someone who isn't on the team" do
      sign_in_as(create(:user))

      expect(feed_text).not_to match(/rejected|\$56\.78|Quiet Org/)
    end

    it "is shown to the team without a link to the private organization" do
      sign_in_as(organizer_of(event))
      page = feed

      expect(page.text.squish).to include("rejected a $56.78 transfer from Quiet Org to Hack The Seas")
      expect(page.text.squish).to include("transferred $56.78 from Quiet Org to Hack The Seas (rejected)")
      expect(org_links(page)).to eq([event_path(event)])
    end

    it "is shown to an auditor" do
      sign_in_as(create(:user, :make_auditor))

      expect(feed_text).to include("rejected a $56.78 transfer from Quiet Org to Hack The Seas")
    end
  end

  describe "an ACH transfer" do
    let(:canceler) { create(:user, full_name: "Casey Canceler") }
    let(:ach_transfer) do
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      create(:ach_transfer, event:, recipient_name: "Origenity")
    end

    it "doesn't tell a signed-out visitor that they rejected it when nobody is credited" do
      PublicActivity.with_tracking { ach_transfer.mark_rejected! }

      expect(feed_text).to include("A user rejected a #{ach_transfer.amount_money.format} ACH transfer to Origenity")
      expect(feed_text).not_to include("You rejected")
    end

    it "names whoever canceled it to a signed-out visitor" do
      PublicActivity.with_tracking { ach_transfer.cancel!(canceler) }

      expect(feed_text).to include("Casey Canceler canceled a #{ach_transfer.amount_money.format} ACH transfer to Origenity")
    end

    it "says \"You\" to whoever canceled it" do
      create(:organizer_position, user: canceler, event:)
      PublicActivity.with_tracking { ach_transfer.cancel!(canceler) }
      sign_in_as(canceler)

      expect(feed_text).to include("You canceled a #{ach_transfer.amount_money.format} ACH transfer to Origenity")
    end
  end

  it "fills the public feed with older activity in place of rejected transfers" do
    transfer(source_event: private_org, event:, amount: 12_34)
    # Two activities each, so they'd take up all seven places.
    4.times { rejected_transfer(amount: 56_78) }

    expect(feed_text).to include("transferred $12.34 from Quiet Org to Hack The Seas")
  end
end
