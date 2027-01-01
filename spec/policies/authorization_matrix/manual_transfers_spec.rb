# frozen_string_literal: true

require "rails_helper"

# Orgs with Payments send payments instead of ACH transfers, checks, wires and
# Wise transfers, so there only admins may still create those directly.
RSpec.describe "Authorization matrix: manual transfers", type: :policy do
  on_the_org = %i[reader member manager parent_reader parent_member parent_manager]
  managers = %i[manager parent_manager]

  { AchTransferPolicy => AchTransfer, IncreaseCheckPolicy => IncreaseCheck, WirePolicy => Wire, WiseTransferPolicy => WiseTransfer }.each do |policy, model|
    describe policy do
      let(:described_class) { policy }

      describe "on an org with Transfers" do
        transfer = ->(event) { model.new(event:) }

        describe "new?" do
          rule_matrix :new?, record: transfer, web: on_the_org + %i[auditor admin], v4: on_the_org
        end

        describe "create?" do
          rule_matrix :create?, record: transfer, web: managers + %i[admin], v4: managers
        end
      end

      describe "on an org with Payments" do
        transfer = ->(event) do
          Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
          model.new(event:)
        end

        describe "new?" do
          rule_matrix :new?, record: transfer, web: %i[auditor admin], v4: []
        end

        describe "create?" do
          rule_matrix :create?, record: transfer, web: %i[admin], v4: []
        end

        describe "create? with an admin:write token" do
          rule_matrix :create?, record: transfer, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
        end
      end

      it "refuses a transfer whose org was deleted" do
        [create(:user), create(:user, :make_admin)].each do |user|
          expect(policy.new(model.new, user:).apply(:create?)).to be(false)
        end
      end
    end
  end

  describe "managers of an org with Payments" do
    let_it_be(:user) { create(:user) }
    let_it_be(:event) { create(:event, organizers: [user]) }

    before { Flipper.enable(:payments_contractors_refresh_2026_06_26, event) }

    it "can still cancel transfers they already have" do
      expect(AchTransferPolicy.new(AchTransfer.new(event:), user:).apply(:cancel?)).to be(true)
      expect(IncreaseCheckPolicy.new(IncreaseCheck.new(event:), user:).apply(:reject?)).to be(true)
      expect(WirePolicy.new(Wire.new(event:), user:).apply(:reject?)).to be(true)
    end

    it "can still send HCB transfers" do
      disbursement = Disbursement.new(source_event: event, destination_event: event)

      expect(DisbursementPolicy.new(disbursement, user:).apply(:new?)).to be(true)
      expect(DisbursementPolicy.new(disbursement, user:).apply(:create?)).to be(true)
    end
  end
end
