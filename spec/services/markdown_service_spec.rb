# frozen_string_literal: true

require "rails_helper"

RSpec.describe MarkdownService do
  describe "mentions" do
    let_it_be(:event) { create(:event) }
    let_it_be(:hcb_code) do
      ct = create(:canonical_transaction)
      create(:canonical_event_mapping, event:, canonical_transaction: ct)
      ct.reload.local_hcb_code
    end
    let(:comment) { create(:comment, commentable: hcb_code) }

    def render(email)
      described_class.instance.render("hi #{email}", record: comment, location: :email)
    end

    it "links a user who can see the comment" do
      member = create(:user)
      create(:organizer_position, user: member, event:)

      expect(render(member.email)).to include('class="mention"')
    end

    it "doesn't link a user who can't see the comment" do
      outsider = create(:user)

      html = render(outsider.email)
      expect(html).not_to include('class="mention"')
      expect(html).to include("mailto:#{outsider.email}")
    end

    it "doesn't link a member for an admin-only comment" do
      member = create(:user)
      create(:organizer_position, user: member, event:)
      comment.update!(admin_only: true)

      expect(render(member.email)).not_to include('class="mention"')
    end
  end

  describe "event links" do
    before { allow(Credentials).to receive(:fetch).and_call_original }
    before { allow(Credentials).to receive(:fetch).with(:LIVE_URL_HOST).and_return("hcb.example.com") }

    it "links an org the reader can see" do
      event = create(:event, is_public: true)

      html = described_class.instance.render("see https://hcb.example.com/#{event.slug}")
      expect(html).to include('class="autolink"')
    end

    it "doesn't link an org the reader can't see" do
      event = create(:event, is_public: false)

      html = described_class.instance.render("see https://hcb.example.com/#{event.slug}")
      expect(html).not_to include('class="autolink"')
    end

    it "links a transaction only for someone who can see it" do
      event = create(:event)
      ct = create(:canonical_transaction)
      create(:canonical_event_mapping, event:, canonical_transaction: ct)
      hcb = ct.reload.local_hcb_code
      member = create(:user)
      create(:organizer_position, user: member, event:)
      content = "see https://hcb.example.com/hcb/#{hcb.hashid}"

      expect(described_class.instance.render(content, current_user: member)).to include("HCB-#{hcb.hashid}")
      expect(described_class.instance.render(content, current_user: create(:user))).not_to include("HCB-#{hcb.hashid}")
    end

    it "links a card only for someone who can see it" do
      card = create(:stripe_card, :with_stripe_id)
      member = create(:user)
      create(:organizer_position, user: member, event: card.event)
      content = "see https://hcb.example.com/stripe_cards/#{card.id}"

      expect(described_class.instance.render(content, current_user: member)).to include("card (")
      expect(described_class.instance.render(content, current_user: create(:user))).not_to include("card (")
    end
  end
end
