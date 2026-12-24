# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminTablesHelper, type: :helper do
  describe "#admin_view_link" do
    let_it_be(:user) { create(:user, :make_admin) }

    before { allow(helper).to receive(:current_user).and_return(user) }

    it "keeps the plain View link without the admin redesign" do
      expect(helper.admin_view_link("/x")).to eq('<a href="/x">View</a>')
    end

    it "uses the pop icon with the admin redesign" do
      Flipper.enable(Admin::SidebarLayout::FLAG, user)

      link = helper.admin_view_link("/x")

      expect(link).to include('class="pop ')
      expect(link).to include('aria-label="View"')
      expect(link).to include('target="_blank"')
    end
  end

  describe "#admin_view_icon" do
    it "is the View pop icon, opening in a new tab" do
      icon = helper.admin_view_icon("/x", data: { modal: "shared_popover" })

      expect(icon).to include('href="/x"')
      expect(icon).to include('class="pop ')
      expect(icon).to include('aria-label="View"')
      expect(icon).to include('target="_blank"')
      expect(icon).to include('data-modal="shared_popover"')
    end
  end

  describe "#admin_status_badge" do
    it "humanizes a raw state and picks a colour from its wording" do
      badge = helper.admin_status_badge("in_transit")

      expect(badge).to include("In transit")
      expect(badge).to include("bg-pending")
    end

    it "reads rejected, deposited and unknown states" do
      expect(helper.admin_status_badge(:rejected)).to include("bg-error")
      expect(helper.admin_status_badge("deposited")).to include("bg-success")
      expect(helper.admin_status_badge("mystery")).to include("bg-muted")
    end

    it "doesn't mistake inactive or unverified for success" do
      expect(helper.admin_status_badge("inactive")).to include("bg-muted")
      expect(helper.admin_status_badge("unverified")).to include("bg-pending")
    end

    it "keeps human text as written and honours an explicit colour" do
      badge = helper.admin_status_badge("Ready for Deletion", "warning")

      expect(badge).to include("Ready for Deletion")
      expect(badge).to include("bg-warning")
    end

    it "lets error words win over pending words in a mixed state" do
      expect(helper.admin_status_badge("pending_void")).to include("bg-error")
      expect(helper.admin_status_badge("pending_revocation")).to include("bg-pending")
    end

    it "uses a model's own colour over the guess" do
      wire = build(:wire, :pending)

      expect(helper.admin_status_badge(wire.aasm_state, wire.state)).to include("bg-muted")
    end

    it "renders a dash for a blank state" do
      expect(helper.admin_status_badge(nil)).to include("—")
    end
  end

  describe "#admin_boolean_badge" do
    it "renders Yes in green and No in grey" do
      expect(helper.admin_boolean_badge(true)).to include("Yes").and include("bg-success")
      expect(helper.admin_boolean_badge(false)).to include("No").and include("bg-muted")
    end
  end

  describe "#admin_overdue_badge" do
    it "renders a red Overdue pill" do
      expect(helper.admin_overdue_badge).to include("Overdue").and include("bg-error")
    end
  end
end
