# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::ExpensesHelper, type: :helper do
  describe "#move_expense_report_options" do
    let_it_be(:owner) { create(:user) }
    let_it_be(:event) { create(:event) }
    let_it_be(:report) { create(:reimbursement_report, user: owner, event:) }
    let_it_be(:same_event_draft) { create(:reimbursement_report, user: owner, event:, name: "Same event") }
    let_it_be(:other_event_draft) { create(:reimbursement_report, user: owner, name: "Other event") }

    before do
      create(:reimbursement_report, user: owner, event:, aasm_state: "submitted") # not a draft
      create(:reimbursement_report, event:) # someone else's draft

      # Helper specs don't run through a controller, so wire up
      # `allowed_to?` the way ApplicationController does.
      helper.singleton_class.define_method(:allowed_to?) do |rule, record|
        ActionPolicy.lookup(record).new(record, user: current_user).apply(rule)
      end
    end

    it "lists the owner's other draft reports for the owner" do
      allow(helper).to receive(:current_user).and_return(owner)

      expect(helper.move_expense_report_options(report)).to contain_exactly(
        ["Same event", same_event_draft.id],
        ["Other event", other_event_draft.id]
      )
    end

    it "limits an organizer to the owner's drafts in the report's event" do
      allow(helper).to receive(:current_user).and_return(create(:user))

      expect(helper.move_expense_report_options(report)).to eq([["Same event", same_event_draft.id]])
    end

    it "lists the owner's draft reports in every org for an admin" do
      allow(helper).to receive(:current_user).and_return(create(:user, :make_admin))

      expect(helper.move_expense_report_options(report)).to contain_exactly(
        ["Same event", same_event_draft.id],
        ["Other event", other_event_draft.id]
      )
    end

    it "queries once per request" do
      allow(helper).to receive(:current_user).and_return(owner)

      first = helper.move_expense_report_options(report)
      create(:reimbursement_report, user: owner, event:, name: "Created later")

      expect(helper.move_expense_report_options(report)).to eq(first)
    end
  end
end
